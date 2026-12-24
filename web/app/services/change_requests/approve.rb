# frozen_string_literal: true

module ChangeRequests
  # 申請の反映（DS-04 7 章）。施設の一括（site_bulk。本番の MCP が作る）は、試験の site.manage を持つ人が画面で内容を確かめて
  # 反映する（申請した本人も可。2026-12-12 のユーザーの決定。DB のトリガも同じ規則）。
  # ユーザーの一括（user_bulk。本番の MCP の user_apply）は、試験の user.manage を持つ人が同じく反映する（2026-12-16）。
  # 付与・取り消しはその場で反映し、新しい人は本人確認待ちに入れる（2026-12-19 のユーザーの決定。DB は、このトランザクションで
  # 承認した申請からだけ本人確認待ちを作らせるため、承認の記録を先にする）。
  # payload の行で現在の状態に対して plan を作り直し、変更が申請のときと同じ（payload_sha256 が一致）ときだけ、
  # 同じトランザクションで反映する。違えば STALE_OBJECT で、申請は承認待ちのまま残る（却下して申請し直す）
  #
  #   ChangeRequests::Approve.call(ctx, study:, request:, comment: nil)   # => Result(value: ChangeRequest)
  #
  # 反映の記録は決めた人・経路 web・発生源 human で、理由と new_value に申請 ID を入れる（DS-04 5 章）
  class Approve < Decision
    private

    def authorize! = Access::Policy.authorize!(ctx, "study.read", study: @study_id)

    def perform
      request = load_request!(ChangeRequest::APPROVABLE_KINDS)
      authorize_decision!(request)
      return approve_users!(request) if request.kind == "user_bulk"

      Sites::Writer.lock_study!(@study_id)
      plan = Sites::BulkPlan.build(ctx, study: @study_id, rows: request.payload["rows"])
      unless plan.errors.empty? && plan.changes.any? && plan.payload_sha256 == request.payload_sha256
        raise ServiceError.new(:STALE_OBJECT, I18n.t("change_requests.errors.stale"))
      end

      Sites::Writer.apply!(plan, reason: request.change_reason, request:)
      decide!(request, "approved")
      Audit.record(action: "site_bulk.apply", study: @study_id, target_ref: plan.study.oid,
                   new_value: { summary: plan.summary, kind: "change_request", change_request: request.id,
                                plan_id: request.mcp_plan_id, plan_digest: plan.digest }.compact,
                   reason: "#{request.label}: #{request.change_reason}")
      request
    end

    def approve_users!(request)
      Users::Writer.lock_study!(@study_id)
      plan = Users::BulkPlan.build(ctx, study: @study_id, rows: request.payload.is_a?(Hash) ? request.payload["rows"] : nil)
      unless plan.errors.empty? && plan.changes.any? && plan.payload_sha256 == request.payload_sha256
        raise ServiceError.new(:STALE_OBJECT, I18n.t("change_requests.errors.stale"))
      end

      decide!(request, "approved")
      Users::Writer.apply!(ctx, plan, reason: "#{request.label}: #{request.change_reason}", change_request: request)
      Audit.record(action: "user_bulk.apply", study: @study_id, target_ref: plan.study.oid,
                   new_value: { summary: plan.summary, kind: "change_request", change_request: request.id,
                                plan_id: request.mcp_plan_id, plan_digest: plan.digest }.compact,
                   reason: "#{request.label}: #{request.change_reason}")
      request
    end
  end
end
