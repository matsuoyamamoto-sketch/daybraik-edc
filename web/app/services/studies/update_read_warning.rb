# frozen_string_literal: true

module Studies
  # MCP の 1 日の読み取りの警告の目安（studies.mcp_daily_read_warn）を試験ごとに変える（DS-08 7 章 6。OI-B25。2026-12-22）
  #
  #   Studies::UpdateReadWarning.call(ctx, study:, limit:, lock_version:, reason:)   # => Result(value: Study)
  #
  # - 権限は alert.receive（警告を受け取る人。標準のロールでは LEAD_DM）。データを読む DM が、自分への警告を緩められないようにする。
  # - 準備中・実施中の試験だけ。その日にすでに出た警告は変わらない（警告は利用者・試験・日ごとに 1 回）
  class UpdateReadWarning < ApplicationService
    RANGE = 1..100_000
    OPEN_STATUSES = %w[setup active].freeze
    PERMISSION = "alert.receive"

    def initialize(ctx, study:, limit:, lock_version:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @limit = Integer(limit.to_s, 10, exception: false)
      @lock_version = Integer(lock_version, exception: false)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, PERMISSION, study: @study_id)

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("studies.read_warning.range", max: RANGE.max)) unless @limit && RANGE.cover?(@limit)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("studies.read_warning.reason_length")) unless @reason.length.between?(5, 1000)
    end

    def perform
      study = Study.lock.find(@study_id)
      raise ActiveRecord::StaleObjectError.new(study, "update") if study.lock_version != @lock_version
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("studies.read_warning.closed")) unless OPEN_STATUSES.include?(study.status)

      before = study.mcp_daily_read_warn
      raise ServiceError.new(:INVALID_INPUT, I18n.t("studies.read_warning.no_change")) if before == @limit

      study.update!(mcp_daily_read_warn: @limit)
      Audit.record(action: "study.update", study:, target: study, target_ref: study.oid,
                   old_value: { mcp_daily_read_warn: before }, new_value: { mcp_daily_read_warn: @limit }, reason: @reason)
      study
    end
  end
end
