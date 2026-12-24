# frozen_string_literal: true

module Release
  # UAT 展開（DS-11 4 章）: 下書きの改訂から UAT 版を作り、UAT（開発も同じ）のすべてのフォームを新しい UAT 版へ付け替える。
  # 権限 release.request、画面と MCP（release_plan の apply の中だけ。DB が確かめる）。本番では DB が拒否する（NOT_AVAILABLE_IN_ENV）。
  # 公開版がある試験では、公開版との差分の分類（DS-03 6.2。EdcSpec::Diff）を変更の一覧として渡す（移行の記録に残る）。
  # 公開前は前の UAT 版との差分を渡す（2026-12-11。不可の変更も展開できる）。UAT 版の行・移行の記録・監査証跡（release.deploy_uat・release.migrate_form）は
  # DB の関数 release_deploy_uat が書く
  #
  #   Release::DeployUat.call(ctx, study:, draft:, note:)   # => Result(value: StudyVersion（UAT 版）)
  #   Release::DeployUat.call(ctx, study:, draft:, note:, plan_digest:) { mcp_plan_apply }   # MCP の release_apply
  #
  # plan_digest を渡すと、試験の排他のロックを取ってから Release::PlanUat を計算し直し、要約が同じときだけ展開する（違えば STALE_OBJECT）
  class DeployUat < ApplicationService
    NOTE = (5..1000)
    LOCK_SQL = "SELECT count(*) FROM pg_advisory_xact_lock(hashtextextended('edc.lock.' || $1::text, 0))"
    FORMS_SQL = "SELECT DISTINCT f FROM edc_release_change_forms($1, $2::jsonb, $3::jsonb) f"

    def initialize(ctx, study:, draft:, note:, plan_digest: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @draft_id = Integer(draft.respond_to?(:id) ? draft.id : draft, exception: false)
      @note = note.to_s.strip
      @plan_digest = plan_digest
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = Access::Policy.authorize!(ctx, "release.request", study: @study_id)
    def audited_by_db? = true

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.note", min: NOTE.min, max: NOTE.max)) unless NOTE.cover?(@note.length)
    end

    def perform
      draft = StudyVersion.find_by(study_id: @study_id, id: @draft_id, kind: "draft") or raise ServiceError.new(:NOT_FOUND)
      verify_plan!(draft) if @plan_digest
      # 未レビューの AI 支援要素がある下書きは展開できない（DS-03 決定 14。DB の release_deploy_uat も拒否する。ここでは読める文にする）
      unreviewed = SpecElementReviewStatus.where(study_id: @study_id, version_id: draft.id, needs_review: true).count
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.deploy_uat.unreviewed", count: unreviewed)) if unreviewed.positive?
      changes = changes_against_published(draft)
      @recheck = recheck?(draft)
      id = ApplicationRecord.lease_connection.select_value("SELECT release_deploy_uat($1, $2, $3, $4::jsonb)", "Release",
                                                           [ @study_id, draft.id, @note, JSON.generate(changes) ])
      StudyVersion.find_by!(study_id: @study_id, id:)
    end

    # 前の UAT 版からの変更に、判定が変わり得るもの（recheck・constraint）があれば、展開の直後に全例バッチを依頼する（DS-06 7 章）。
    # recheck の変更があったフォームは、自動計算をやり直す（DS-11 8.3。フリーズ・ロック中のものは解除の後。ユーザーの決定 2026-12-11）
    def after_commit(version)
      Release::RecomputeJob.perform_later(@study_id, "deploy", version.id, @recheck_oids) if @recheck_oids.any?
      Checks::RequestJob.perform_later(@study_id, "publish_recheck") if @recheck
    end

    def recheck?(draft)
      @recheck_oids = []
      previous = StudyVersion.where(study_id: @study_id, kind: "uat").order(seq: :desc).first or return false

      changes = EdcSpec::Diff.changes(EdcSpec::Elements.split(previous.spec_json), EdcSpec::Elements.split(draft.spec_json))
      new_json, old_json = [ draft, previous ].map { JSON.generate(_1.spec_json) }
      @recheck_oids = changes.select { _1.migration == "recheck" }.flat_map do |c|
        ApplicationRecord.lease_connection.select_values(FORMS_SQL, "Release", [ c.key, new_json, old_json ])
      end.uniq
      changes.any? { %w[recheck constraint].include?(_1.migration) }
    end

    # 展開（DB の関数）と同じ試験の排他のロックを先に取り、計算し直した plan が確かめた plan と同じこと
    def verify_plan!(draft)
      ApplicationRecord.lease_connection.select_value(LOCK_SQL, "Release", [ @study_id ])
      plan = PlanUat.build(study_id: @study_id, revision: draft.seq)
      raise ServiceError.new(:STALE_OBJECT, I18n.t("release.errors.stale")) unless plan.applicable? && plan.digest == @plan_digest
    end

    # 移行の記録に残す分類の基準: 公開版があれば公開版（4 章）、公開前は前の UAT 版（2026-12-11。フリーズ・ロック中の recheck のフォームを
    # 解除の後に自動でやり直すため。DS-11 8.3）。最初の展開（フォームがない）は空
    def changes_against_published(draft)
      base = StudyVersion.latest_published(@study_id) || StudyVersion.where(study_id: @study_id, kind: "uat").order(seq: :desc).first
      return [] unless base

      EdcSpec::Diff.changes(EdcSpec::Elements.split(base.spec_json), EdcSpec::Elements.split(draft.spec_json)).map do |c|
        { "key" => c.key, "op" => c.op, "summary" => c.summary[0, 1000].presence || c.key, "migration" => c.migration }
      end
    end
  end
end
