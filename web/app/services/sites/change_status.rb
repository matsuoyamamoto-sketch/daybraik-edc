# frozen_string_literal: true

module Sites
  # 試験の施設の状態の個別の変更（DS-04 4 章、8 章）。条件を満たさなければ足りないものを示して STATE_CONFLICT。
  # 変更理由は登録再開・終了・中止だけ必須（StudySite::REASON_TRANSITIONS。2026-12-16 のユーザーの決定）
  #
  #   Sites::ChangeStatus.call(ctx, study:, study_site:, lock_version:, to: "enrolling", reason: nil)
  class ChangeStatus < ApplicationService
    def initialize(ctx, study:, study_site:, lock_version:, to:, reason: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @id = Integer(study_site.respond_to?(:id) ? study_site.id : study_site, exception: false)
      @lock_version = Integer(lock_version, exception: false)
      @to = to.to_s
      @reason = reason.to_s.strip.presence
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.format.status", value: @to)) unless StudySite::STATUSES.include?(@to)
    end

    def perform
      ss = StudySite.lock.find_by(study_id: @study_id, id: @id) or raise ServiceError.new(:NOT_FOUND)
      raise ActiveRecord::StaleObjectError.new(ss, "update") if ss.lock_version != @lock_version

      from = ss.status
      keys = Status.missing(study: ss.study, site_id: ss.site_id, study_site: ss, from:, to: @to, checks: Status.checks_of(ss))
      raise ServiceError.new(:STATE_CONFLICT, Status.message(keys, from:, to: @to)) if keys.any?
      raise ServiceError.new(:REASON_REQUIRED) if StudySite.reason_required?(from, @to) && @reason.to_s.length < 5

      ss.update!(status: @to)
      Audit.record(action: "study_site.status_change", study: @study_id, target: ss, target_ref: ss.site_code,
                   old_value: { status: from }, new_value: { status: @to }, reason: @reason)
      Notice.queue_status(ss.study, ss, from:, to: @to)
      ss
    end
  end
end
