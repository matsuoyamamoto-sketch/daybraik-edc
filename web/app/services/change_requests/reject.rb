# frozen_string_literal: true

module ChangeRequests
  # 申請の却下（DS-04 7 章）。種類ごとの権限（施設の一括は site.manage、ユーザーの一括は user.manage。どちらも申請した本人も可。
  # 2026-12-16）を持つ人が、5 文字以上のコメントを付けて行う
  #
  #   ChangeRequests::Reject.call(ctx, study:, request:, comment:)
  class Reject < Decision
    private

    def authorize! = Access::Policy.authorize!(ctx, "study.read", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("change_requests.errors.comment_required")) if @comment.to_s.length < 5
    end

    def perform
      request = load_request!(ChangeRequest::DECIDABLE_KINDS)
      authorize_decision!(request)

      decide!(request, "rejected")
    end
  end
end
