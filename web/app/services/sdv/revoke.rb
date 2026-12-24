# frozen_string_literal: true

module Sdv
  # SDV の取り消し（誤って記録したとき。DS-10 5.2）。理由が必須。監査証跡 sdv.revoke は DB（sdv_revoke）が書く
  #
  #   Sdv::Revoke.call(ctx, study:, record:, reason:)
  class Revoke < ApplicationService
    REASON_MIN = 2

    def initialize(ctx, study:, record:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @record_id = Integer(record.to_s, exception: false)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true
    def authorize! = nil # 施設は記録のフォームの症例の施設で決まる（perform の中で確かめる）

    def validate!
      raise ServiceError.new(:NOT_FOUND) unless @record_id
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("sdv.errors.reason_required")) if @reason.length < REASON_MIN
    end

    def perform
      site_id = ApplicationRecord.lease_connection.select_value(<<~SQL.squish, "Sdv", [ @study_id, @record_id ]) or raise ServiceError.new(:NOT_FOUND)
        SELECT ss.site_id FROM sdv_records v JOIN subjects s ON s.study_id = v.study_id AND s.id = v.subject_id
          JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
         WHERE v.study_id = $1 AND v.id = $2
      SQL
      Access::Policy.authorize!(ctx, "sdv.record", study: @study_id, site: site_id)
      ApplicationRecord.lease_connection.select_value("SELECT sdv_revoke($1, $2, $3)::text", "Sdv", [ @study_id, @record_id, @reason ])
      true
    end
  end
end
