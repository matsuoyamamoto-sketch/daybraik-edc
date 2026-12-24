# frozen_string_literal: true

module Mcp
  module Tools
    # release_plan の plan を適用する（DS-11 4 章・5 章、DS-08 6.3）。1 つのトランザクションで mcp_plan_apply（DB が順に確かめて
    # 適用の印）→ 画面と同じサービス。どちらも plan を計算し直し、違えば PLAN_STALE。記録には経路 mcp・plan の ID が残る
    #   target: uat        … Release::DeployUat（UAT 版を作り、UAT のフォームを付け替える。effect: direct、ref は UAT 版）
    #   target: production … Release::BuildPackage（公開の申請のパッケージを作り、コミットの後に本番に送る。effect: request、
    #                        ref はパッケージ ID）。公開は本番の画面で、申請者・作成者でない承認者が電子署名したときに行われる
    module ReleaseApply
      module_function

      def call(call)
        study_id = call.study.id
        plan = Tools.read(call) { PlanStore.find(study_id, call.args["plan_id"], tool: "release_plan") }
        plan.input["target"] == "production" ? production(call, plan) : uat(call, plan)
      end

      def uat(call, plan)
        study_id = call.study.id
        result = Release::DeployUat.call(call.ctx, study: study_id, draft: plan.base["draft_id"], note: plan.input["note"],
                                                   plan_digest: plan.base["plan_digest"]) do
          PlanStore.apply!(study_id, plan.number, call.args["plan_digest"])
        end
        raise error(result) if result.failure?

        label = result.value.label
        message = I18n.t("mcp.tools.release_apply", ref: label)
        [ { "effect" => "direct", "ref" => label, "message" => message }, message ]
      end

      def production(call, plan)
        study_id = call.study.id
        result = Release::BuildPackage.call(call.ctx, study: study_id, note: plan.input["note"], plan_digest: plan.base["plan_digest"]) do
          PlanStore.apply!(study_id, plan.number, call.args["plan_digest"])
        end
        raise error(result) if result.failure?

        v = result.value
        key = v[:sent] ? "mcp.tools.release_apply_production" : "mcp.tools.release_apply_production_unsent"
        message = I18n.t(key, ref: v[:package_no], label: v[:expected_label])
        [ { "effect" => "request", "ref" => v[:package_no], "message" => message }, message ]
      end

      # DB の確認（PLAN_*）はそのコード。計算し直した plan が違う・下書きがないものは PLAN_STALE
      def error(result)
        return ToolError.from_result(result) if result.details[:reason_code]
        return ToolError.new("PLAN_STALE") if %i[STALE_OBJECT NOT_FOUND].include?(result.code)

        ToolError.from_result(result)
      end
    end
  end
end
