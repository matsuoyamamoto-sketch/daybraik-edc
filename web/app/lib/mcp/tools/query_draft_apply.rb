# frozen_string_literal: true

module Mcp
  module Tools
    # query_draft_plan の plan を適用する（DS-07 7.1、DS-08 6.3）。承認待ちの下書きを登録するだけで、施設へは出さない。
    # 効果は draft（DM が画面で承認したときにクエリになる）。承認の画面の URL を返す
    module QueryDraftApply
      module_function

      def call(call)
        study_id = call.study.id
        plan = Tools.read(call) { PlanStore.find(study_id, call.args["plan_id"], tool: "query_draft_plan") }
        result = Queries::Drafts::Create.call(call.ctx, study: study_id, plan:) do
          PlanStore.apply!(study_id, plan.number, call.args["plan_digest"])
        end
        raise ToolError.from_result(result) if result.failure?

        url = "#{Settings.base_url}#{Rails.application.routes.url_helpers.query_drafts_path(study_id)}"
        message = I18n.t("mcp.tools.query_draft_apply", ref: plan.number, count: result.value.size)
        [ { "effect" => "draft", "ref" => plan.number, "approval_url" => url, "message" => message }, message ]
      end
    end
  end
end
