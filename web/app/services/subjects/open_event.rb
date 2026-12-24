# frozen_string_literal: true

module Subjects
  # イベント（Visit）を開く（DS-05 5 章、7 章）。その症例の今の施設の data.entry。
  # 繰り返し・予定外のイベントは次の回（最大＋1）、それ以外は 1 回だけ。定義・上限・終了後の条件は DB のトリガも確かめる。
  # 症例の終了後は allow_after_end のイベント（既定は follow_up・log）だけ。それ以外は「終了日以前に実施した Visit」の確認
  # （confirm_after_end: true）で開ける。同意撤回の症例では follow_up は開けない
  #
  #   Subjects::OpenEvent.call(ctx, study:, subject:, event_oid:, confirm_after_end: false)   # => Result(value: EventInstance)
  #   確認が要るときは STATE_CONFLICT と details[:confirm_after_end]
  #   Subjects::OpenEvent.insert!(ctx, study_id:, subject:, event_oid:, auto: true)   # 登録の中で log の Visit を開く（Register から）
  class OpenEvent < ApplicationService
    # Visit の行を作り、監査証跡を記録する。auto: true は症例の登録で自動で開いたもの（監査証跡の値に opened_on_registration）
    def self.insert!(ctx, study_id:, subject:, event_oid:, repeat_no: 1, confirmed: false, auto: false)
      id = ApplicationRecord.lease_connection.select_value(<<~SQL.squish, "Subjects", [ study_id, subject.id, event_oid, repeat_no, confirmed, ctx.actor.id ])
        INSERT INTO event_instances (study_id, subject_id, event_oid, repeat_no, opened_after_end_confirmed, opened_by, channel)
        VALUES ($1, $2, $3, $4, $5, $6, 'web') RETURNING id
      SQL
      ei = EventInstance.find_by!(study_id:, id:)
      Audit.record(action: "event_instance.open", study: study_id, target: ei, target_ref: event_oid, subject_id: subject.id,
                   event_oid:, new_value: { repeat_no:, opened_after_end_confirmed: confirmed, opened_on_registration: (true if auto) }.compact)
      ei
    end

    def initialize(ctx, study:, subject:, event_oid:, confirm_after_end: false)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @subject_id = Integer(subject.respond_to?(:id) ? subject.id : subject, exception: false)
      @event_oid = event_oid.to_s
      @confirm = confirm_after_end == true || confirm_after_end.to_s == "true"
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil

    def perform
      subject = Subject.lock.includes(:study_site).find_by(study_id: @study_id, id: @subject_id) or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "data.entry", study: @study_id, site: subject.study_site.site_id)
      version = DataCapture::Definition.current_version(@study_id) or raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.no_version"))
      defn = DataCapture::Definition.for_version(version)
      event = defn.event(@event_oid)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.unknown_event", event: @event_oid)) if event.nil? || event.key?("retired")

      repeat_no = next_repeat(subject, event)
      confirmed = after_end_check!(subject, defn, event)
      self.class.insert!(ctx, study_id: @study_id, subject:, event_oid: @event_oid, repeat_no:, confirmed:)
    end

    def next_repeat(subject, event)
      last = EventInstance.where(study_id: @study_id, subject_id: subject.id, event_oid: @event_oid).maximum(:repeat_no)
      return 1 if last.nil?
      unless event["repeating"] == true || event["type"] == "unscheduled"
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.event_open", event: @event_oid))
      end
      if event["max_repeats"] && last >= event["max_repeats"]
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.max_repeats", max: event["max_repeats"]))
      end

      last + 1
    end

    def after_end_check!(subject, defn, event)
      return false unless subject.ended?
      if subject.withdrawn? && event["type"] == "follow_up"
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.withdrawn_follow_up"))
      end
      return false if defn.allow_after_end?(@event_oid)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.confirm_after_end"), { confirm_after_end: true }) unless @confirm

      true
    end
  end
end
