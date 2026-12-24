# frozen_string_literal: true

require "yaml"

module StudyBuild
  # 画面編集の確かめと適用（DS-03 決定 3・10、11.1。2026-12-12 のユーザーの選択: 版の詳細の行の「編集」から右のパネルで直し、
  # 「編集中」にためて（その PC のブラウザ）、「変更を確かめる」の窓で差分・検査の結果・変更理由を見て適用する）
  #
  #   StudyBuild::EditSpec.plan(ctx, study:, revision: 3, edits:)
  #   # => Result(value: EditSpec::Preview（plan・直した spec・確かめの digest）)。何も書かない
  #   StudyBuild::EditSpec.call(ctx, study:, revision: 3, edits:, change_reason: "ラベルの誤字を直す", digest:)
  #   # => Result(value: StudyVersion（新しい改訂 r4）)
  #
  # - 権限: 試験の spec.define。画面・人だけ（MCP は spec_plan・spec_apply）。最新の下書きの改訂だけ（古ければ STATE_CONFLICT）
  # - 直した spec（StudyBuild::SpecEdits）を YAML にして、取り込みと同じ PlanSpec で検査する（エラーがあれば適用しない）。
  #   改訂の spec YAML は直した spec（正規化した形）から書き出す（元の YAML のコメントは残らない。11.1）
  # - 確かめの digest: 基準の改訂・もとにした公開版・直した内容・変更の一覧・エラー。窓で確かめた後に別の改訂や公開版ができたら
  #   STALE_OBJECT（もう一度確かめる）。変更理由は窓で確かめた後に書くため digest に入れない
  # - 変更がなければ INVALID_INPUT。AI 支援・変更者は要素のトリガが決める（未レビューの AI の要素を直しても AI 支援のまま。8.1 の ③）
  class EditSpec < ApplicationService
    Preview = Data.define(:plan, :base, :spec, :digest)
    PREVIEW_REASON = "screen edit preview"

    def self.plan(ctx, study:, revision:, edits:)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      Access::Policy.authorize!(ctx, "spec.define", study: study_id)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.edit.web_only")) unless web?(ctx)

      preview = Db::Scope.read(ctx, studies: [ study_id ]) do
        base = latest!(study_id, revision)
        build(ctx, study_id, base, edits, PREVIEW_REASON)
      end
      Result.success(preview)
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    end

    def self.web?(ctx) = ctx.channel == "web" && ctx.origin == "human"

    def self.latest!(study_id, revision)
      latest = StudyVersion.latest_draft(study_id) or raise ServiceError.new(:NOT_FOUND)
      return latest if latest.seq == Integer(revision, exception: false)

      raise ServiceError.new(:STATE_CONFLICT, I18n.t("study_build.edit.not_latest", latest: latest.label))
    end

    def self.build(ctx, study_id, base, edits, reason)
      spec = SpecEdits.new(base.spec_json).apply(edits)
      yaml = YAML.dump(JSON.parse(JSON.generate(spec)))
      plan = PlanSpec.build(ctx, study: study_id, spec_yaml: yaml, base_revision: base.seq, change_reason: reason, source_documents: [])
      Preview.new(plan:, base:, spec:, digest: digest_of(plan))
    rescue SpecEdits::Error => e
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.edit.errors.#{e.code}", **e.params.transform_values(&:to_s)))
    end

    def self.digest_of(plan)
      body = { "base" => plan.base_revision, "latest" => plan.latest_revision, "published_base" => plan.published_base&.id,
               "json" => plan.json_sha256&.unpack1("H*"), "changes" => plan.change_rows,
               "errors" => plan.errors.reject { _1.path == "change_reason" }.map(&:to_h) }
      "sha256:#{EdcSpec::Jcs.sha256_hex(body)}"
    end

    def initialize(ctx, study:, revision:, edits:, change_reason:, digest:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @revision = revision
      @edits = edits
      @reason = change_reason.to_s.gsub(/\r\n?/, "\n").strip
      @digest = digest.to_s
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "spec.define", study: @study_id)

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.edit.web_only")) unless self.class.web?(ctx)
      raise ServiceError.new(:REASON_REQUIRED) if @reason.empty?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.plan.reason_length")) unless @reason.length.between?(5, 1000)
    end

    def perform
      base = self.class.latest!(@study_id, @revision)
      preview = self.class.build(ctx, @study_id, base, @edits, @reason)
      plan = preview.plan
      raise ServiceError.new(:STALE_OBJECT) if plan.stale?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.apply.has_errors"), { errors: plan.errors.map(&:to_h) }) unless plan.applicable?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.edit.no_change")) if plan.changes.empty?
      raise ServiceError.new(:STALE_OBJECT, I18n.t("study_build.edit.digest_mismatch")) if preview.digest != @digest

      version = VersionWriter.write!(plan)
      Audit.record(action: "spec_version.create", study: plan.study, target: version, target_ref: "#{plan.study.oid}/r#{version.seq}",
                   new_value: { revision: version.seq, json_sha256: plan.json_sha256.unpack1("H*"), changes: plan.summary,
                                unreviewed: plan.unreviewed, screen_edit: @edits.keys },
                   reason: plan.change_reason)
      version.reload
    end
  end
end
