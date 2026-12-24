# frozen_string_literal: true

module Subjects
  # 症例の施設の移動（転院など。DS-05 4.1）。画面・人・試験の site.manage。確認の窓で今の施設・移動先・理由を確かめた後に、
  # DB の関数 subject_transfer がすぐに施設を付け替え、監査証跡 subject.transfer を書く
  # （申請・承認は通さない。2026-12-12 のユーザーの決定）。from_study_site は確認の窓で見せた今の施設で、
  # その後に施設が変わっていれば SUBJECT_TRANSFER_STALE（STATE_CONFLICT）で止める
  #
  #   Subjects::Transfer.call(ctx, study:, subject:, from_study_site:, to_study_site:, reason:)   # => Result(value: Subject)
  class Transfer < ApplicationService
    REASON_MIN = 5

    def initialize(ctx, study:, subject:, from_study_site:, to_study_site:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @subject_id = Integer(subject.respond_to?(:id) ? subject.id : subject, exception: false)
      @from_id = Integer(from_study_site.respond_to?(:id) ? from_study_site.id : from_study_site, exception: false)
      @to_id = Integer(to_study_site.respond_to?(:id) ? to_study_site.id : to_study_site, exception: false)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)
    def audited_by_db? = true

    def validate!
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("subjects.errors.transfer_reason", min: REASON_MIN)) if @reason.length < REASON_MIN
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.transfer_target")) if @to_id.nil? || @from_id.nil?
    end

    def perform
      Subject.find_by(study_id: @study_id, id: @subject_id) or raise ServiceError.new(:NOT_FOUND)
      ApplicationRecord.lease_connection.select_value("SELECT subject_transfer($1, $2, $3, $4, $5)", "Subjects",
                                                      [ @study_id, @subject_id, @from_id, @to_id, @reason ])
      Subject.includes(:study_site).find_by!(study_id: @study_id, id: @subject_id)
    end
  end
end
