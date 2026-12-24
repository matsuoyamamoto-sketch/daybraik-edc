# frozen_string_literal: true

module Mcp
  module Tools
    # 利用者の一括の招待・付与・取り消しの計画（DS-02 9 章、DS-08 6.3）。Users::BulkPlan で差分・件数を計算し、mcp_plans に残す
    # （業務データは変えない）。新しい人は、適用（UAT）か申請の承認（本番）の後に本人確認待ちに入り、人が画面で本人確認を記録して
    # 招待する（2026-12-19 のユーザーの決定）。試験全体の利用者の管理だけ（施設を限った付与（PI）は画面で招待する）
    module UserPlan
      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        input = { "rows" => args["rows"], "change_reason" => args["change_reason"] }
        plan, row = Db::Scope.write(call.ctx, studies: [ study_id ]) do
          raise ToolError.new("PERMISSION_DENIED", I18n.t("mcp.errors.user_plan_site_limited")) unless
            Sites::Visibility.all_sites?(call.ctx, study_id, "user.manage")

          plan = Users::BulkPlan.build(call.ctx, study: study_id, rows: input["rows"])
          row = PlanStore.create!(study_id:, tool: "user_plan", input:, base: { "plan_digest" => plan.digest },
                                  changes: plan.changes, validation: SitePlan.validation(plan), applicable: plan.applicable?,
                                  client: call.client)
          [ plan, row ]
        end
        [ SitePlan.body(plan, row), summary(plan, row) ]
      end

      def summary(plan, row)
        if row.applicable
          key = row.effect == "request" ? "user_plan_ok_request" : "user_plan_ok"
          I18n.t("mcp.tools.#{key}", plan: row.number, minutes: row.expires_in_minutes, **plan.summary.symbolize_keys)
        else
          I18n.t("mcp.tools.user_plan_ng", plan: row.number, errors: plan.errors.size, changes: plan.changes.size)
        end
      end
    end
  end
end
