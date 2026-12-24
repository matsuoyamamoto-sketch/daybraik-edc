# frozen_string_literal: true

module Release
  # 公開の申請（DS-11 5 章）: 最新の UAT 版から公開のパッケージを作り、本番の受け取り箱に送る。権限 release.request、
  # 画面と MCP（release_plan(target: production) の apply の中だけ。DB が確かめる）。本番では DB が拒否する。
  # 前提条件（5.1）・manifest・パッケージの行・監査証跡（release.package_build）は DB の関数 release_build_package が受け持つ。
  # コミットの後に Release::SendPackage が manifest を JCS にして署名し、.edcpkg を受け取り箱に置いて送付を記録する
  # （release.package_send）。送付に失敗しても申請は残り、画面の「送付し直す」で送り直せる
  #
  #   Release::BuildPackage.call(ctx, study:, note:)   # => Result(value: { package_no:, expected_label:, sent: true/false })
  #   Release::BuildPackage.call(ctx, study:, note:, plan_digest:) { mcp_plan_apply }   # MCP の release_apply
  #
  # plan_digest を渡すと、Release::PlanProduction を計算し直し、要約が同じときだけ申請する（違えば STALE_OBJECT）
  class BuildPackage < ApplicationService
    NOTE = (5..1000)
    BUILD_SQL = "SELECT release_build_package($1, $2, $3, $4, $5::jsonb)"

    def initialize(ctx, study:, note:, plan_digest: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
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
      plan = PlanProduction.build(study_id: @study_id)
      raise ServiceError.new(:STALE_OBJECT, I18n.t("release.errors.stale")) if @plan_digest && plan.digest != @plan_digest
      unless plan.applicable?
        names = plan.failed.map { I18n.t("release.preconditions.#{_1}.name", default: _1) }
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("release.errors.precondition", names: names.join(I18n.t("release.separator"))),
                               { reason_code: "RELEASE_PRECONDITION", failed: plan.failed })
      end
      if plan.breaking?
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("release.errors.not_migratable"), { reason_code: "RELEASE_NOT_MIGRATABLE" })
      end

      package_no = "pkg_#{ULID.generate}"
      ApplicationRecord.lease_connection.select_value(BUILD_SQL, "Release",
                                                      [ @study_id, package_no, plan.uat.id, @note, JSON.generate(plan.manifest_changes) ])
      { package_no:, expected_label: plan.expected_label, sent: false }
    end

    # 送付（受け取り箱に置く・送付の記録）。MCP の経路はコミットの後に DB の関数を呼べない（plan の apply の中だけ）ため、
    # 同じ要求 ID のシステムの処理で記録する（送付者はシステム利用者）
    def after_commit(value)
      send_ctx = ctx.channel == "web" ? ctx : RequestContext.system(request_id: ctx.request_id)
      value[:sent] = SendPackage.call(send_ctx, study: @study_id, package_no: value[:package_no]).success?
    end
  end
end
