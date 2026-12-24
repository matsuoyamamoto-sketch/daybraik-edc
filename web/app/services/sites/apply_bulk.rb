# frozen_string_literal: true

module Sites
  # 施設の一括登録の適用（DS-04 6.1）。画面の取り込み（CSV・Excel）と UAT の MCP の site_apply（本番の MCP は RequestBulk）
  #
  #   Sites::ApplyBulk.call(ctx, study:, rows:, change_reason:, plan_digest:,   # change_reason は登録再開・終了・中止の行があるときだけ必須
  #                         source: { "kind" => "csv" | "xlsx" | "mcp" | "list"（施設一覧の入力の形）, "file_name" => …, "file_sha256" => …, "plan_id" => … })
  #   # => Result(value: Sites::Plan)
  #
  # 同じ行から plan を計算し直し、確かめた plan_digest と同じときだけ、1 つのトランザクションで書く（画面の plan は保存しない。
  # DS-03 の取り込みと同じ）。MCP は call にブロックを渡し、同じトランザクションで mcp_plan_apply を先に呼ぶ
  class ApplyBulk < ApplicationService
    SOURCE_KEYS = %w[kind file_name file_sha256 plan_id].freeze

    def initialize(ctx, study:, rows:, change_reason:, plan_digest:, source:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @rows = rows
      @reason = change_reason.to_s.strip.presence
      @digest = plan_digest.to_s
      @source = source.to_h.transform_keys(&:to_s).slice(*SOURCE_KEYS).compact
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)

    def perform
      Writer.lock_study!(@study_id)
      plan = BulkPlan.build(ctx, study: @study_id, rows: @rows)
      plan.verify!(@digest)
      raise ServiceError.new(:REASON_REQUIRED) if plan.reason_required? && @reason.to_s.length < 5
      Writer.apply!(plan, reason: @reason)
      Audit.record(action: "site_bulk.apply", study: @study_id, target_ref: plan.study.oid,
                   new_value: { summary: plan.summary, **@source.symbolize_keys, plan_digest: plan.digest }, reason: @reason)
      plan
    end
  end
end
