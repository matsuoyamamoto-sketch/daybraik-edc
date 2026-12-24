# frozen_string_literal: true

module Sites
  # 画面の個別の施設の追加（DS-04 2 章、8 章）。一括と同じ照合（6.3）を 1 行で行い、準備中で追加する。施設番号は受け取らず、
  # 3 桁の連番を付ける（2026-12-16 のユーザーの決定）
  #
  #   Sites::AddStudySite.call(ctx, study:, row: { "institution_code" => …, "name" => { "ja" => … }, … })
  #   # => Result(value: [StudySite, 警告の一覧])
  #
  # 状態は変えない（追加の後、施設の詳細で変える）。変更理由は求めない（2026-12-16 のユーザーの決定）。
  # エラーは INVALID_INPUT（details[:errors]）
  class AddStudySite < ApplicationService
    def initialize(ctx, study:, row:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @row = row.to_h.transform_keys(&:to_s).except("site", "status")
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)

    def perform
      plan = BulkPlan.build(ctx, study: @study_id, rows: [ @row ])
      if plan.errors.any?
        raise ServiceError.new(:INVALID_INPUT, plan.errors.map(&:message).join(" "), { errors: plan.errors.map(&:to_h) })
      end

      added = Writer.apply!(plan, reason: nil).first
      [ added, plan.warnings ]
    end
  end
end
