# frozen_string_literal: true

module Mcp
  module Tools
    # UAT のテストデータの投入の計画（DS-05 11 章、DS-08 6.2）。DataCapture::TestData.plan で構成を確かめて値を正規化し
    # （業務データは変えない）、mcp_plans に残す。本番では公開しない（tools.yaml の envs。DB もテスト症例を拒む）
    module UatTestdataPlan
      module_function

      def call(call)
        input = { "mode" => call.args["mode"], "subjects" => call.args["subjects"] }
        plan, row = Db::Scope.write(call.ctx, studies: [ call.study.id ]) do
          plan = DataCapture::TestData.plan(study_id: call.study.id, input:)
          row = PlanStore.create!(study_id: call.study.id, tool: "uat_testdata_plan", input:, base: { "plan_digest" => plan.digest },
                                  changes: plan.change_rows, validation: validation(plan), applicable: plan.applicable?,
                                  client: call.client)
          [ plan, row ]
        end
        body = { "plan" => { "plan_id" => row.number, "plan_digest" => row.digest, "expires_in_minutes" => row.expires_in_minutes,
                             "applicable" => row.applicable, "validation" => row.validation, "effect" => row.effect },
                 "summary" => plan.summary, "rejected" => plan.rejected }
        [ body, summary(plan, row) ]
      end

      def validation(plan) = { "errors" => plan.errors.map(&:to_h), "warnings" => [] }

      def summary(plan, row)
        if row.applicable
          I18n.t("mcp.tools.uat_testdata_plan_ok", plan: row.number, minutes: row.expires_in_minutes, **plan.summary.symbolize_keys)
        else
          I18n.t("mcp.tools.uat_testdata_plan_ng", plan: row.number, errors: plan.errors.size)
        end
      end
    end
  end
end
