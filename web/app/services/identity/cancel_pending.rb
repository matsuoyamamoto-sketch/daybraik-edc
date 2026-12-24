# frozen_string_literal: true

module Identity
  # 本人確認待ちの招待を取り消す（理由が必須。アカウント・付与は作らない）。権限と行の範囲は InvitePending と同じ
  class CancelPending < ApplicationService
    def initialize(ctx, study:, pending:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @pending_id = Integer(pending.respond_to?(:id) ? pending.id : pending, exception: false) || 0
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "user.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.empty?
    end

    def perform
      row = PendingInvitations.find!(ctx, @study_id, @pending_id)
      row.update!(status: "cancelled", cancel_reason: @reason)
      Audit.record(action: "pending_invitation.cancel", study: @study_id, target: row, target_ref: row.label,
                   old_value: { status: "pending" }, new_value: { status: "cancelled", email: row.email }, reason: @reason)
      row
    end
  end
end
