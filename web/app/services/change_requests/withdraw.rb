# frozen_string_literal: true

module ChangeRequests
  # 申請の取り下げ（DS-04 7 章）。申請者本人だけが画面で、5 文字以上のコメントを付けて行う
  #
  #   ChangeRequests::Withdraw.call(ctx, study:, request:, comment:)
  class Withdraw < Decision
    private

    def authorize! = Access::Policy.authorize!(ctx, "study.read", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("change_requests.errors.comment_required")) if @comment.to_s.length < 5
    end

    def perform
      request = load_request!(ChangeRequest::DECIDABLE_KINDS)
      raise ServiceError.new(:PERMISSION_DENIED, I18n.t("change_requests.errors.requester_only")) if request.requested_by != ctx.actor.id

      decide!(request, "withdrawn")
    end
  end
end
