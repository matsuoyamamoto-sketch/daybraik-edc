# frozen_string_literal: true

module DataCapture
  # 入力完了の取り消し（入力中に戻す。DS-05 6.1）。その症例の今の施設の data.entry、理由が必須。監査証跡 form_instance.reopen
  # 行ごとに入力完了にするフォーム（DS-05 決定 12）は行ごと（row: { "group" =>, "row_no" => }）に取り消す。監査証跡は DB が
  # item_group_row.reopen（理由は app.reason）と、フォームが入力完了だったときの form_instance.reopen（by_rows）を書く
  #
  #   DataCapture::ReopenForm.call(ctx, study:, form_instance:, lock_version:, reason:, row: nil)   # => Result(value: FormInstance)
  class ReopenForm < ApplicationService
    include Db::Connection

    def initialize(ctx, study:, form_instance:, lock_version:, reason:, row: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @form_instance_id = Integer(form_instance.respond_to?(:id) ? form_instance.id : form_instance, exception: false)
      @lock_version = Integer(lock_version.to_s, exception: false)
      @reason = reason.to_s.strip
      @row = row.presence && (row.respond_to?(:to_unsafe_h) ? row.to_unsafe_h : row.to_h).transform_keys(&:to_s)
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil # 施設は症例の今の施設で決まる（perform の中で確かめる）
    def audited_by_db? = @row.present?

    def validate!
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("data_capture.errors.reason_required")) if @reason.length < SaveForm::REASON_MIN
    end

    def perform
      fi = FormInstance.lock.find_by(study_id: @study_id, id: @form_instance_id) or raise ServiceError.new(:NOT_FOUND)
      event = EventInstance.find_by!(study_id: @study_id, id: fi.event_instance_id)
      subject = Subject.includes(:study_site).find_by!(study_id: @study_id, id: event.subject_id)
      Access::Policy.authorize!(ctx, "data.entry", study: @study_id, site: subject.study_site.site_id)
      raise ActiveRecord::StaleObjectError.new(fi, "reopen") unless fi.lock_version == @lock_version

      row_level = Definition.for_version(StudyVersion.find(fi.study_version_id)).row_level?(event.event_oid, fi.form_oid)
      if @row || row_level
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("data_capture.errors.row_mode")) unless @row && row_level

        return reopen_row!(fi)
      end
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("data_capture.errors.not_complete")) unless fi.complete?

      n = conn.update(<<~SQL.squish, "DataCapture", [ ctx.actor.id, @study_id, fi.id, fi.lock_version ])
        UPDATE form_instances SET entry_status = 'in_progress', updated_by = $1, updated_at = now(), lock_version = lock_version + 1
         WHERE study_id = $2 AND id = $3 AND lock_version = $4
      SQL
      raise ActiveRecord::StaleObjectError.new(fi, "reopen") unless n == 1

      Audit.record(action: "form_instance.reopen", study: @study_id, target: fi, target_ref: fi.form_oid, subject_id: subject.id,
                   event_oid: event.event_oid, form_oid: fi.form_oid, old_value: { entry_status: "complete" },
                   new_value: { entry_status: "in_progress" }, reason: @reason)
      FormInstance.find_by!(study_id: @study_id, id: fi.id)
    end

    ROW_SQL = <<~SQL.squish
      SELECT entry_status, removed_at IS NOT NULL FROM item_group_rows
       WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4 FOR UPDATE
    SQL

    def reopen_row!(fi)
      g = @row["group"].to_s
      n = Integer(@row["row_no"].to_s, exception: false)
      status, removed = conn.select_rows(ROW_SQL, "DataCapture", [ @study_id, fi.id, g, n ]).first
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("data_capture.errors.row_not_complete")) unless status == "complete" && !removed

      conn.select_value("SELECT set_config('app.reason', $1, true)", "DataCapture", [ @reason ])
      conn.select_value(<<~SQL.squish, "DataCapture", [ @study_id, fi.id, g, n ])
        UPDATE item_group_rows SET entry_status = 'in_progress'
         WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4 RETURNING id
      SQL
      conn.select_value("SELECT set_config('app.reason', '', true)", "DataCapture")
      updated = conn.update(<<~SQL.squish, "DataCapture", [ ctx.actor.id, @study_id, fi.id, fi.lock_version ])
        UPDATE form_instances SET updated_by = $1, updated_at = now(), lock_version = lock_version + 1
         WHERE study_id = $2 AND id = $3 AND lock_version = $4
      SQL
      raise ActiveRecord::StaleObjectError.new(fi, "reopen") unless updated == 1

      FormInstance.find_by!(study_id: @study_id, id: fi.id)
    end
  end
end
