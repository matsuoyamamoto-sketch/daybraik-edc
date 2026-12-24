# frozen_string_literal: true

module Users
  # 本番の MCP の user_apply: 承認待ちの申請（change_requests の user_bulk）を作る（DS-02 9.2、DS-04 7 章、URS-USR-004）。利用者は変えない
  #
  #   Users::RequestBulk.call(ctx, study:, rows:, change_reason:, plan_digest:) { Mcp::PlanStore.apply!(…) }
  #   # => Result(value: ChangeRequest)
  #
  # 利用者を管理できる人（試験全体の user.manage。申請した本人も可）が画面で確かめて反映する。新しい人は承認の後に本人確認待ちに入る
  class RequestBulk < ApplicationService
    def initialize(ctx, study:, rows:, change_reason:, plan_digest:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @rows = rows
      @reason = change_reason.to_s.strip
      @digest = plan_digest.to_s
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "user.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.length < 5
    end

    def perform
      raise ServiceError.new(:PERMISSION_DENIED) unless Sites::Visibility.all_sites?(ctx, @study_id, "user.manage")

      plan = BulkPlan.build(ctx, study: @study_id, rows: @rows)
      plan.verify!(@digest)
      request = ChangeRequest.create!(study_id: @study_id, kind: "user_bulk", summary: plan.summary, payload: plan.payload,
                                      payload_sha256: plan.payload_sha256, change_reason: @reason)
      request.reload # 申請者・経路・plan ID は DB のトリガが入れる
      Audit.record(action: "change_request.create", study: @study_id, target: request, target_ref: request.label,
                   new_value: { kind: request.kind, summary: plan.summary, payload_sha256: request.payload_sha256_hex },
                   reason: @reason)
      request
    end
  end
end
