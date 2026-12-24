# frozen_string_literal: true

module Subjects
  # Visit を閉じて戻す（DS-05 7.1、決定 10。2026-12-14 のユーザーの決定）。開いたがフォームを 1 つも作っていない Visit の行を消し、
  # 開く前に戻す。その症例の今の施設の data.entry（開くのと同じ人）。理由は求めない（監査証跡 event_instance.close に
  # 開いたときの記録を残す）。繰り返し・予定外の Visit は最後の回だけで、log の Visit（登録で自動で開く）と、
  # 割付をした Visit（割付の記録が指す。フォームがなくても割付はできる）は閉じない。
  # ここで先に確かめて分かる文で断り、DB の関数 event_instance_close が同じ規則とフリーズ・ロック・ほかの記録の参照を確かめて消す
  #
  #   Subjects::CloseEvent.call(ctx, study:, subject:, event_instance:)   # => Result(value: { event_oid:, repeat_no:, name:, repeating: })
  class CloseEvent < ApplicationService
    def initialize(ctx, study:, subject:, event_instance:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @subject_id = Integer(subject.respond_to?(:id) ? subject.id : subject, exception: false)
      @event_instance_id = Integer(event_instance.respond_to?(:id) ? event_instance.id : event_instance, exception: false)
    end

    # フォーム又は割付の記録がある Visit の ID
    USED_SQL = <<~SQL.squish
      SELECT fi.event_instance_id FROM form_instances fi WHERE fi.study_id = $1 AND fi.event_instance_id = ANY ($2::bigint[])
      UNION SELECT a.event_instance_id FROM allocations a WHERE a.study_id = $1 AND a.event_instance_id = ANY ($2::bigint[])
    SQL

    def self.used_ids(study_id, ids)
      return Set.new if ids.empty?

      ApplicationRecord.lease_connection.select_values(USED_SQL, "Subjects", [ study_id, "{#{ids.map { Integer(_1) }.join(',')}}" ])
                       .to_set(&:to_i)
    end

    # 画面で「閉じて戻す」を出すか（Visit の型・最後の回・フォームと割付の有無。権限とロックは呼ぶ側が見る）
    def self.closable?(event_def, instance, last_repeat_no:, used:)
      event_def.present? && event_def["type"] != "log" && instance.repeat_no == last_repeat_no && !used
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil
    def audited_by_db? = true

    def perform
      subject = Subject.includes(:study_site).find_by(study_id: @study_id, id: @subject_id) or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "data.entry", study: @study_id, site: subject.study_site.site_id)
      ei = EventInstance.find_by(study_id: @study_id, subject_id: subject.id, id: @event_instance_id) or raise ServiceError.new(:NOT_FOUND)
      event = check!(subject, ei)
      ApplicationRecord.lease_connection.select_value("SELECT 1 FROM event_instance_close($1, $2)", "Subjects", [ @study_id, ei.id ])
      { event_oid: ei.event_oid, repeat_no: ei.repeat_no, name: DataCapture::Presenter.text(event&.dig("name")) || ei.event_oid,
        repeating: event.present? && (event["repeating"] == true || event["type"] == "unscheduled") }
    end

    def check!(subject, ei)
      version = DataCapture::Definition.current_version(@study_id) or raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.no_version"))
      event = DataCapture::Definition.for_version(version).event(ei.event_oid)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.close_log")) if event&.dig("type") == "log"
      if FormInstance.exists?(study_id: @study_id, event_instance_id: ei.id)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.close_forms"))
      end
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.close_allocated")) if self.class.used_ids(@study_id, [ ei.id ]).any?
      last = EventInstance.where(study_id: @study_id, subject_id: subject.id, event_oid: ei.event_oid).maximum(:repeat_no)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.close_not_last", n: last)) if ei.repeat_no != last

      event
    end
  end
end
