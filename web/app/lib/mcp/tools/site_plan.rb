# frozen_string_literal: true

module Mcp
  module Tools
    # 施設の一括登録・更新の計画（DS-04 6 章、9 章）。画面の取り込みと同じ Sites::BulkPlan で差分・件数を計算し、mcp_plans に残す
    # （業務データは変えない）。応答の変更の一覧は最大 500 件（plan には全件を残す）
    module SitePlan
      module_function

      def call(call)
        args = call.args
        input = { "rows" => args["rows"], "change_reason" => args["change_reason"] }
        plan, row = Db::Scope.write(call.ctx, studies: [ call.study.id ]) do
          plan = Sites::BulkPlan.build(call.ctx, study: call.study.id, rows: input["rows"])
          row = PlanStore.create!(study_id: call.study.id, tool: "site_plan", input:, base: { "plan_digest" => plan.digest },
                                  changes: plan.changes, validation: validation(plan), applicable: plan.applicable?, client: call.client)
          [ plan, row ]
        end
        [ body(plan, row), summary(plan, row) ]
      end

      def validation(plan) = { "errors" => plan.errors.map(&:to_h), "warnings" => plan.warnings.map(&:to_h) }

      def body(plan, row)
        rows = plan.change_rows
        max = Settings.plan_changes_max
        {
          "plan" => { "plan_id" => row.number, "plan_digest" => row.digest, "expires_in_minutes" => row.expires_in_minutes,
                      "applicable" => row.applicable, "validation" => row.validation, "effect" => row.effect },
          "summary" => plan.summary, "changes" => rows.first(max), "changes_truncated" => rows.size > max
        }
      end

      def summary(plan, row)
        if row.applicable
          I18n.t("mcp.tools.site_plan_ok", plan: row.number, minutes: row.expires_in_minutes, **plan.summary.symbolize_keys)
        else
          I18n.t("mcp.tools.site_plan_ng", plan: row.number, errors: plan.errors.size, changes: plan.changes.size)
        end
      end
    end
  end
end
