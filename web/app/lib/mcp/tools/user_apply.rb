# frozen_string_literal: true

module Mcp
  module Tools
    # user_plan の plan を適用する（DS-02 9.2、DS-08 6.3）。1 つのトランザクションで mcp_plan_apply（DB が順に確かめて適用の印）
    # → plan の入力から計算し直し、plan の基準（内部の要約）と同じであること（違えば PLAN_STALE）→
    #   UAT（効果 direct）: 付与・取り消しを反映し、新しい人は本人確認待ちに入れる（Users::ApplyBulk）
    #   本番（効果 request）: 反映待ちの申請を作るだけ（Users::RequestBulk。user.manage を持つ人（頼んだ本人も可）が画面で確かめて反映）
    module UserApply
      module_function

      def call(call)
        study_id = call.study.id
        plan = Tools.read(call) { PlanStore.find(study_id, call.args["plan_id"], tool: "user_plan") }
        input = plan.input
        args = { study: study_id, rows: input["rows"], change_reason: input["change_reason"], plan_digest: plan.base["plan_digest"] }
        mark = -> { PlanStore.apply!(study_id, plan.number, call.args["plan_digest"]) }
        plan.effect == "request" ? request(call, args, mark) : direct(call, plan, args, mark)
      end

      def direct(call, plan, args, mark)
        result = Users::ApplyBulk.call(call.ctx, **args, plan_id: plan.number) { mark.call }
        raise SiteApply.error(result) if result.failure?

        invite = result.value.summary["invite"]
        message = I18n.t(invite.positive? ? "mcp.tools.user_apply_pending" : "mcp.tools.user_apply", ref: plan.number, invite:)
        body = { "effect" => "direct", "ref" => plan.number, "message" => message }
        # 本人確認待ちがあれば、人が本人確認を記録する画面（試験の利用者）
        body["approval_url"] = "#{Settings.base_url}#{Rails.application.routes.url_helpers.study_members_path(call.study.id)}" if invite.positive?
        [ body, message ]
      end

      def request(call, args, mark)
        result = Users::RequestBulk.call(call.ctx, **args) { mark.call }
        raise SiteApply.error(result) if result.failure?

        cr = result.value
        url = "#{Settings.base_url}#{Rails.application.routes.url_helpers.change_request_path(call.study.id, cr.id)}"
        message = I18n.t("mcp.tools.user_apply_request", ref: cr.label)
        [ { "effect" => "request", "ref" => cr.label, "approval_url" => url, "message" => message }, message ]
      end
    end
  end
end
