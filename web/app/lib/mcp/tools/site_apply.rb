# frozen_string_literal: true

module Mcp
  module Tools
    # site_plan の plan を適用する（DS-04 6.1、9 章、DS-08 6.3）。1 つのトランザクションで mcp_plan_apply（DB が順に確かめて適用の印）
    # → plan の入力から計算し直し、plan の基準（内部の要約）と同じであること（違えば PLAN_STALE）→
    #   UAT（効果 direct）: 施設を変える（Sites::ApplyBulk）
    #   本番（効果 request）: 反映待ちの申請を作るだけ（Sites::RequestBulk。site.manage を持つ人（頼んだ本人も可）が画面で確かめて反映）
    module SiteApply
      module_function

      def call(call)
        study_id = call.study.id
        plan = Tools.read(call) { PlanStore.find(study_id, call.args["plan_id"], tool: "site_plan") }
        input = plan.input
        args = { study: study_id, rows: input["rows"], change_reason: input["change_reason"], plan_digest: plan.base["plan_digest"] }
        mark = -> { PlanStore.apply!(study_id, plan.number, call.args["plan_digest"]) }
        plan.effect == "request" ? request(call, args, mark) : direct(call, plan, args, mark)
      end

      def direct(call, plan, args, mark)
        result = Sites::ApplyBulk.call(call.ctx, **args, source: { "kind" => "mcp", "plan_id" => plan.number }) { mark.call }
        raise error(result) if result.failure?

        message = I18n.t("mcp.tools.site_apply", ref: plan.number)
        [ { "effect" => "direct", "ref" => plan.number, "message" => message }, message ]
      end

      def request(call, args, mark)
        result = Sites::RequestBulk.call(call.ctx, **args) { mark.call }
        raise error(result) if result.failure?

        cr = result.value
        url = "#{Settings.base_url}#{Rails.application.routes.url_helpers.change_request_path(call.study.id, cr.id)}"
        message = I18n.t("mcp.tools.site_apply_request", ref: cr.label)
        [ { "effect" => "request", "ref" => cr.label, "approval_url" => url, "message" => message }, message ]
      end

      # DB の確認（PLAN_*）はそのコード。計算し直した plan が違う・エラーがある・変更がない・重複したものは PLAN_STALE
      def error(result)
        return ToolError.from_result(result) if result.details[:reason_code]
        return ToolError.new("PLAN_STALE") if %i[STALE_OBJECT INVALID_INPUT].include?(result.code)

        ToolError.from_result(result)
      end
    end
  end
end
