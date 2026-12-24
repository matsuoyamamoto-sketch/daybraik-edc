# frozen_string_literal: true

module Mcp
  module Tools
    # クエリの下書きの計画（DS-07 7.1、MCP 設計書 4.1 G）。Queries::Drafts::Plan で下書きごとに確かめ（業務データは変えない）、
    # 受け付けたものを mcp_plans に残す。除外したものは理由付きで返す（AI は文面を直して出し直せる）。
    # 受け付けたものが 1 件もなければ applicable: false
    module QueryDraftPlan
      module_function

      def call(call)
        study_id = call.study.id
        input = { "drafts" => call.args["drafts"] }
        plan, row = Db::Scope.write(call.ctx, studies: [ study_id ]) do
          plan = Queries::Drafts::Plan.build(study: call.study, drafts: input["drafts"])
          row = PlanStore.create!(study_id:, tool: "query_draft_plan", input:, base: { "plan_digest" => plan.digest },
                                  changes: plan.accepted, validation: { "errors" => [], "warnings" => [] },
                                  applicable: plan.accepted.any?, client: call.client)
          [ plan, row ]
        end
        body = { "plan" => { "plan_id" => row.number, "plan_digest" => row.digest, "expires_in_minutes" => row.expires_in_minutes,
                             "applicable" => row.applicable, "validation" => row.validation, "effect" => row.effect },
                 "summary" => plan.summary, "excluded" => plan.excluded }
        [ body, I18n.t("mcp.tools.query_draft_plan", plan: row.number, minutes: row.expires_in_minutes, **plan.summary.slice("accepted", "excluded").symbolize_keys) ]
      end
    end
  end
end
