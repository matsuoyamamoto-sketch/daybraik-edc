# frozen_string_literal: true

module Mcp
  module Tools
    # spec_plan の plan を適用する（DS-08 6.3、DS-03 4.1）。1 つのトランザクションで mcp_plan_apply（DB が順に確かめて適用の印）
    # → plan の入力から計算し直し、plan の基準・内部の要約と同じであること（違えば PLAN_STALE）→ 下書きの新しい改訂
    module SpecApply
      module_function

      def call(call)
        study_id = call.study.id
        plan = Tools.read(call) { PlanStore.find(study_id, call.args["plan_id"], tool: "spec_plan") }
        input = plan.input
        result = StudyBuild::ApplySpec.call(call.ctx, study: study_id, spec_yaml: input["spec_yaml"],
                                                      base_revision: input["base_revision"], change_reason: input["change_reason"],
                                                      source_documents: input["source_documents"] || [],
                                                      plan_digest: plan.base["plan_digest"]) do
          PlanStore.apply!(study_id, plan.number, call.args["plan_digest"])
        end
        raise error(result) if result.failure?

        label = result.value.label
        # AI 支援要素をレビューする画面（版の詳細の「AI の変更とレビュー」。DS-03 8.3）
        url = "#{Settings.base_url}#{Rails.application.routes.url_helpers.study_version_path(study_id, label, anchor: 'elements')}"
        [ { "effect" => plan.effect, "ref" => label, "approval_url" => url, "message" => I18n.t("mcp.tools.spec_apply", ref: label) },
          I18n.t("mcp.tools.spec_apply", ref: label) ]
      end

      # DB の確認（PLAN_*）はそのコード。計算し直した plan が違う・エラーがある・改訂番号が衝突したものは PLAN_STALE
      def error(result)
        return ToolError.from_result(result) if result.details[:reason_code]
        return ToolError.new("PLAN_STALE") if %i[STALE_OBJECT INVALID_INPUT].include?(result.code)

        ToolError.from_result(result)
      end
    end
  end
end
