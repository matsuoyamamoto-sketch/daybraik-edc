# frozen_string_literal: true

module Checks
  # 全例バッチの手動の依頼（DS-06 7 章）。画面から、権限 check.run（試験）で、施設・チェック・症例を絞って依頼する。
  # 実行中・待ちのバッチがあれば STATE_CONFLICT（1 試験 1 件。DB の一意の索引も止める）。依頼のコミットの後にジョブを積む
  #
  #   Checks::RequestRun.call(ctx, study:, sites: [], checks: [], subjects: [])   # => Result(value: check_runs の ID)
  class RequestRun < ApplicationService
    def initialize(ctx, study:, sites: [], checks: [], subjects: [])
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @scope = { "sites" => clean(sites), "checks" => clean(checks), "subjects" => clean(subjects) }.reject { _2.empty? }
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = Access::Policy.authorize!(ctx, "check.run", study: @study_id)
    def audited_by_db? = true # 依頼の監査証跡（check_run.request）は DB のトリガが書く

    def clean(list) = Array(list).map { _1.to_s.strip }.reject(&:empty?).uniq.first(500)

    def perform
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("checks.errors.running")) if Batch.active?(@study_id)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("checks.errors.no_version")) unless DataCapture::Definition.current_version(@study_id)

      unknown = (@scope["checks"] || []) - (Engine.current_index(@study_id)&.checks&.map(&:oid) || [])
      raise ServiceError.new(:INVALID_INPUT, I18n.t("checks.errors.unknown_checks", checks: unknown.join(", "))) if unknown.any?

      Batch.insert!(study_id: @study_id, kind: "manual", scope: @scope)
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("checks.errors.running"))
    end

    def after_commit(run_id) = BatchJob.perform_later(@study_id, run_id)
  end
end
