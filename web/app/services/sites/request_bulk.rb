# frozen_string_literal: true

module Sites
  # 本番の MCP の site_apply: 承認待ちの申請（change_requests）を作る（DS-04 6.1、7 章、URS-MCP-004）。施設は変えない
  #
  #   Sites::RequestBulk.call(ctx, study:, rows:, change_reason:, plan_digest:) { Mcp::PlanStore.apply!(…) }
  #   # => Result(value: ChangeRequest)
  #
  # plan を計算し直して確かめた plan_digest と同じことを確かめ、payload（行と変更）と payload_sha256 を残す。
  # 申請者・経路（mcp）・発生源（ai_assisted）・要求 ID・plan ID は DB が文脈から入れる（DDL 08 のガードは apply 中の site_plan を求める）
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

    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.length < 5
    end

    def perform
      plan = BulkPlan.build(ctx, study: @study_id, rows: @rows)
      plan.verify!(@digest)
      request = ChangeRequest.create!(study_id: @study_id, kind: "site_bulk", summary: plan.summary, payload: plan.payload,
                                      payload_sha256: plan.payload_sha256, change_reason: @reason)
      request.reload # 申請者・経路・plan ID は DB のトリガが入れる
      Audit.record(action: "change_request.create", study: @study_id, target: request, target_ref: request.label,
                   new_value: { kind: request.kind, summary: plan.summary, payload_sha256: request.payload_sha256_hex },
                   reason: @reason)
      request
    end
  end
end
