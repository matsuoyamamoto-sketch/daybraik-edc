# frozen_string_literal: true

module Sdv
  # SDV の記録（DS-10 5.2。URS-DAT-004）。選んだ項目（item_data_ids）か、フォーム全体（nil）。症例の施設の sdv.record、画面だけ。
  # 条件（設定・権限・施設の状態・ロック）と監査証跡 sdv.record は DB（sdv_record）が受け持つ
  #
  #   Sdv::Record.call(ctx, study:, form_instance:, item_data_ids: [1, 2])   # => Result(value: 記録した件数)
  class Record < ApplicationService
    MAX_ITEMS = 1000

    def initialize(ctx, study:, form_instance:, item_data_ids: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @form_instance_id = Integer(form_instance.to_s, exception: false)
      @item_data_ids = item_data_ids&.map { Integer(_1.to_s, exception: false) }
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true
    def authorize! = nil # 施設は症例の今の施設で決まる（perform の中で確かめる）

    def validate!
      raise ServiceError.new(:NOT_FOUND) unless @form_instance_id
      return if @item_data_ids.nil?
      return if @item_data_ids.any? && @item_data_ids.size <= MAX_ITEMS && @item_data_ids.none?(&:nil?)

      raise ServiceError.new(:INVALID_INPUT, I18n.t("sdv.errors.items"))
    end

    def perform
      site_id = FormInstance.where(study_id: @study_id, id: @form_instance_id).joins(event_instance: { subject: :study_site })
                            .pick("study_sites.site_id") or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "sdv.record", study: @study_id, site: site_id)
      ids = @item_data_ids && "{#{@item_data_ids.uniq.join(',')}}"
      ApplicationRecord.lease_connection.select_value("SELECT sdv_record($1, $2, $3::bigint[])", "Sdv", [ @study_id, @form_instance_id, ids ]).to_i
    end
  end
end
