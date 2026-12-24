# frozen_string_literal: true

module Users
  # 利用者の一括の適用（UAT の MCP の user_apply。DS-02 9.2、DS-08 6.3）
  #
  #   Users::ApplyBulk.call(ctx, study:, rows:, change_reason:, plan_digest:, plan_id:) { Mcp::PlanStore.apply!(…) }
  #   # => Result(value: Users::Plan)
  #
  # 同じ行から plan を計算し直し、確かめた plan_digest と同じときだけ、1 つのトランザクションで書く（Users::Writer）。
  # 利用者を管理できる人（試験全体の user.manage）だけ。施設を限った user.manage（PI）は画面で招待する
  class ApplyBulk < ApplicationService
    def initialize(ctx, study:, rows:, change_reason:, plan_digest:, plan_id: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @rows = rows
      @reason = change_reason.to_s.strip
      @digest = plan_digest.to_s
      @plan_id = plan_id
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "user.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.length < 5
    end

    def perform
      raise ServiceError.new(:PERMISSION_DENIED) unless Sites::Visibility.all_sites?(ctx, @study_id, "user.manage")

      Writer.lock_study!(@study_id)
      plan = BulkPlan.build(ctx, study: @study_id, rows: @rows)
      plan.verify!(@digest)
      Writer.apply!(ctx, plan, reason: @reason)
      Audit.record(action: "user_bulk.apply", study: @study_id, target_ref: plan.study.oid,
                   new_value: { summary: plan.summary, kind: "mcp", plan_id: @plan_id, plan_digest: plan.digest }.compact, reason: @reason)
      plan
    end
  end
end
