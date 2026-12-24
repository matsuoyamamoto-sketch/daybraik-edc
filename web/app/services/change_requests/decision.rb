# frozen_string_literal: true

module ChangeRequests
  # 申請の決定（承認・却下・取り下げ）の共通（DS-04 7 章）。決定は画面で人が行う（DB も経路 web・発生源 human を求める）
  class Decision < ApplicationService
    ACTIONS = { "approved" => "approve", "rejected" => "reject", "withdrawn" => "withdraw" }.freeze

    def initialize(ctx, study:, request:, comment: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @request_id = Integer(request.respond_to?(:id) ? request.id : request, exception: false)
      @comment = comment.to_s.strip.presence
    end

    private

    def target_study_ids = [ @study_id ]

    # 行ロックを取り、承認待ちで、この画面で決定できる種類であること
    def load_request!(kinds)
      request = ChangeRequest.lock.find_by(study_id: @study_id, id: @request_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("change_requests.errors.decided")) unless request.pending?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("change_requests.errors.kind", kind: request.kind)) unless kinds.include?(request.kind)

      request
    end

    # 決める権限（種類ごと。施設を限らない付与で。施設を限った user.manage（PI）では決められない）と、申請した本人が決めてよいか
    # （施設・ユーザーの一括は本人も可。DB のトリガも同じ規則で止める）
    def authorize_decision!(request)
      Access::Policy.authorize!(ctx, request.decider_permission, study: @study_id)
      raise ServiceError.new(:PERMISSION_DENIED) unless Sites::Visibility.all_sites?(ctx, @study_id, request.decider_permission)
      return if request.self_decidable? || request.requested_by != ctx.actor.id

      raise ServiceError.new(:SOD_VIOLATION, I18n.t("change_requests.errors.sod"))
    end

    def decide!(request, status)
      old = request.status
      request.update!(status:, decision_comment: @comment)
      request.reload # 決定した人・日時は DB のトリガが入れる
      Audit.record(action: "change_request.#{ACTIONS.fetch(status)}", study: @study_id,
                   target: request, target_ref: request.label, old_value: { status: old },
                   new_value: { status:, kind: request.kind, summary: request.summary, payload_sha256: request.payload_sha256_hex },
                   reason: @comment)
      request
    end
  end
end
