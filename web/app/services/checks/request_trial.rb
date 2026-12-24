# frozen_string_literal: true

module Checks
  # 画面からの UAT の試行（DS-06 8 章）。MCP の uat_check_run と同じ権限（試験の uat.test）・同じ範囲（テスト症例 TEST- を番号順に 50 例まで、
  # 今の UAT 版の有効なチェックのすべて）・同じ記録（check_runs の uat_trial）。その場で評価して終わる。本番環境にはない（DB も拒む）
  #
  #   Checks::RequestTrial.call(ctx, study:)   # => Result(value: Checks::Trial::Result)
  class RequestTrial < ApplicationService
    MAX_SUBJECTS = 50

    def self.available? = Mcp::Settings.env != "production"
    def self.subjects(study_id) = Subject.where(study_id:, is_test: true).order(:subject_no).limit(MAX_SUBJECTS)

    def initialize(ctx, study:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true # 依頼と終了の監査証跡（check_run.request・finish）は DB のトリガが書く

    def authorize!
      raise ServiceError.new(:NOT_FOUND, I18n.t("checks.errors.trial_env")) unless self.class.available?

      Access::Policy.authorize!(ctx, "uat.test", study: @study_id)
    end

    def perform
      index = Engine.current_index(@study_id) or raise ServiceError.new(:STATE_CONFLICT, I18n.t("checks.errors.no_version"))
      Trial.run!(study_id: @study_id, subjects: self.class.subjects(@study_id).to_a, checks: index.checks.select(&:active), index:, scope: {})
    end
  end
end
