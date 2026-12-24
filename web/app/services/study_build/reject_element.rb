# frozen_string_literal: true

require "yaml"

module StudyBuild
  # レビューの差し戻し（DS-03 決定 13。2026-12-12 のユーザーの決定）: AI 支援要素の未レビューの内容を差し戻し、同じトランザクションで、
  # その要素を「前」の内容（前にレビューで承認した内容か、AI が変える前の内容）に戻した下書きの新しい改訂を作る。
  # 差し戻した内容はレビューが済み（差し戻し）、次の改訂ではなくなるので、UAT への展開を止めない
  #
  #   StudyBuild::RejectElement.call(ctx, study:, revision:, key: "check:EC.VS.004", reason: "不要（体重は別の検査で見る）")
  #   # => Result(value: StudyVersion（戻した新しい改訂）)
  #
  # - 権限: 試験の spec.review（戻すだけで新しい内容を作らないため spec.define は求めない）。画面・人だけ。最新の下書きの改訂だけ
  # - 理由は 5〜1000 文字。Claude Code が MCP の spec_review_list で読む（日付・番号は伏せる）
  # - フォームを差し戻すと、そのフォームで AI が足した・消した未レビューの項目もいっしょに戻す（RevertSpec）
  # - 戻した spec が検査（スキーマ・参照）に通らないとき（例: 戻す項目を未レビューのチェックが使っている）は、何も記録せずに
  #   INVALID_INPUT（問題の一覧。いっしょに戻す要素を先に差し戻すか、Claude Code に直してもらう）
  # - 戻した改訂の spec YAML は、戻した spec（正規化した形）から書き出す（元の YAML の書き方・コメントは残らない）
  class RejectElement < ApplicationService
    REASON = (5..1000)

    def initialize(ctx, study:, revision:, key:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @revision = Integer(revision, exception: false)
      @key = key.to_s
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "spec.review", study: @study_id)

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.review.web_only")) unless ctx.channel == "web" && ctx.origin == "human"
      raise ServiceError.new(:NOT_FOUND) unless @revision && EdcSpec::Elements::KEY_FORMAT.match?(@key)
      return if REASON.cover?(@reason.length)

      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.reject.reason_length", min: REASON.min, max: REASON.max))
    end

    def perform
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      latest = ReviewTarget.latest!(@study_id, @revision)
      pending = SpecElementReviewStatus.where(study_id: @study_id, version_id: latest.id, needs_review: true).pluck(:element_key).to_set
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("study_build.reject.not_pending")) unless pending.include?(@key)

      view = SpecView.new(latest.spec_json)
      reverted = revert(latest, pending, view)
      review = SpecReview.create!(study_id: @study_id, version_id: latest.id, result: "rejected", comment: @reason)
      ReviewTarget.insert_items!(review, latest, reverted.keys, check: false)
      plan = plan_for(latest, reverted, view)
      version = VersionWriter.write!(plan)
      ReviewTarget.check_now!
      record_audit(study, latest, version, review, reverted.keys, plan)
      version.reload
    end

    def revert(latest, pending, view)
      baseline = lambda do |keys|
        found = ReviewHistory.baseline_versions(@study_id, latest.based_on_id, keys)
        specs = StudyVersion.where(study_id: @study_id, id: found.values.uniq).to_h { [ _1.id, _1.spec_json ] }
        contents = found.to_h do |key, vid|
          [ key, [ EdcSpec::Elements.split(specs[vid]).find { _1.key == key }&.content, specs[vid] ] ]
        end
        keys.to_h { [ _1, contents[_1] || [ nil, nil ] ] }
      end
      RevertSpec.new(latest.spec_json, unreviewed: pending, baseline:).call(@key)
    rescue RevertSpec::Error => e
      names = e.params.transform_values(&:to_s)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.reject.errors.#{e.code}", name: view.place(@key)[:name], **names))
    end

    # 戻した spec の plan。エラーがあれば INVALID_INPUT。差し戻す要素の内容が変わらないもの（戻しても同じ）があれば INVALID_INPUT
    def plan_for(latest, reverted, view)
      yaml = YAML.dump(JSON.parse(JSON.generate(reverted.spec)))
      plan = PlanSpec.build(ctx, study: @study_id, spec_yaml: yaml, base_revision: latest.seq,
                                 change_reason: change_reason(view), source_documents: [])
      raise ServiceError.new(:STALE_OBJECT) if plan.stale?
      unless plan.applicable?
        problems = plan.errors.first(5).map { "#{_1.path}: #{_1.message}" }.join(" / ")
        raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.reject.errors.plan", name: view.place(@key)[:name], problems:),
                               { errors: plan.errors.map(&:to_h) })
      end
      now = SpecElement.where(study_id: @study_id, version_id: latest.id, element_key: reverted.keys).pluck(:element_key, :content_sha256).to_h
      after = plan.elements.to_h { [ _1.key, _1.sha256 ] }
      return plan if reverted.keys.none? { after[_1] == now[_1] }

      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.reject.errors.no_change", name: view.place(@key)[:name]))
    end

    def change_reason(view)
      text = I18n.t("study_build.reject.change_reason", name: view.place(@key)[:name], key: @key, reason: @reason)
      text.length > 1000 ? "#{text[0, 999]}…" : text
    end

    def record_audit(study, latest, version, review, keys, plan)
      Audit.record(action: "spec_review.record", study:, target: latest, target_ref: "#{study.oid}/r#{latest.seq}",
                   new_value: { review_id: review.id, result: "rejected", elements: keys, comment: @reason, reverted_revision: version.seq })
      Audit.record(action: "spec_version.create", study:, target: version, target_ref: "#{study.oid}/r#{version.seq}",
                   new_value: { revision: version.seq, json_sha256: plan.json_sha256.unpack1("H*"), changes: plan.summary,
                                unreviewed: plan.unreviewed, rejected_review_id: review.id },
                   reason: plan.change_reason)
    end
  end
end
