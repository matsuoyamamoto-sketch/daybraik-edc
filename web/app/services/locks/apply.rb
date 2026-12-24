# frozen_string_literal: true

module Locks
  # フリーズ・ロックをかける（DS-10 6.2。URS-LCK-001〜003）。form.lock（試験の単位は全施設）、理由が必須、画面だけ。
  # ロックは未解決のクエリがないこと（OPEN_QUERIES）。条件・試験の排他・監査証跡 data.freeze・data.lock は DB（lock_apply）
  #
  #   Locks::Apply.call(ctx, study:, scope: "form", target_id: 12, level: "lock", reason: "DB 固定")   # => Result(value: フリーズ・ロックの ID)
  class Apply < ApplicationService
    REASON_MIN = 2

    def initialize(ctx, study:, scope:, target_id:, level:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @scope = scope.to_s
      @target_id = target_id
      @level = level.to_s
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true
    def authorize! = nil # 対象の施設で決まる（perform の中で確かめる）

    def validate!
      raise ServiceError.new(:INVALID_INPUT) unless Target::SCOPES.include?(@scope) && Target::LEVELS.include?(@level)
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("locks.errors.reason_required")) if @reason.length < REASON_MIN
    end

    def perform
      target = Target.resolve(@study_id, @scope, @target_id) or raise ServiceError.new(:NOT_FOUND)
      Target.authorize!(ctx, @study_id, target)
      ApplicationRecord.lease_connection.select_value("SELECT lock_apply($1, $2, $3, $4, $5)", "Locks",
                                                      [ @study_id, @scope, target.target_id, @level, @reason ]).to_i
    end
  end
end
