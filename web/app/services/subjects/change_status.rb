# frozen_string_literal: true

module Subjects
  # 症例の状態の変更（DS-05 4 章）。その症例の今の施設の data.entry、理由が必須。日付は未来にできない（施設の今日まで。DB も確かめる）
  #
  #   Subjects::ChangeStatus.call(ctx, study:, subject:, lock_version:, to:, date: nil, consent_withdrawn_on: nil, reason:)
  #   # => Result(value: Subject)
  #
  # - screening → enrolled: date は適格性の確認日（eligibility_confirmed_on）
  # - → completed / discontinued / screen_failed: date は観察終了日（ended_on）。consent_withdrawn_on は中止・脱落のときだけ（同意撤回）
  # - 訂正（終了 → 元の状態）: 日付なし。観察終了日・撤回日は DB が消す（割付日・治療終了日は消えない）
  # - 割付（enrolled → randomized）は DS-09 の割付だけが行う（ここでは受け付けない）
  # - 治療終了（観察中）は治療終了のフォームの入力完了で DB が変える。spec に observation_end のある試験では、完了・中止とその訂正も
  #   観察終了のフォームから（ここでは受け付けない。DS-05 4.2）
  class ChangeStatus < ApplicationService
    REASON_MIN = 2

    def initialize(ctx, study:, subject:, lock_version:, to:, reason:, date: nil, consent_withdrawn_on: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @subject_id = Integer(subject.respond_to?(:id) ? subject.id : subject, exception: false)
      @lock_version = Integer(lock_version.to_s, exception: false)
      @to = to.to_s
      @reason = reason.to_s.strip
      @date_raw = date
      @withdrawn_raw = consent_withdrawn_on
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil

    def validate!
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("subjects.errors.reason_required")) if @reason.length < REASON_MIN
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.status", status: @to)) unless Subject::STATUSES.include?(@to)

      @date = parse_date(@date_raw, :date)
      @withdrawn = parse_date(@withdrawn_raw, :consent_withdrawn_on)
    end

    def parse_date(raw, field)
      return nil if raw.blank?

      Date.iso8601(raw.to_s)
    rescue Date::Error
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.date", field: I18n.t("subjects.fields.#{field}")))
    end

    def perform
      subject = Subject.lock.includes(:study_site).find_by(study_id: @study_id, id: @subject_id) or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "data.entry", study: @study_id, site: subject.study_site.site_id)
      raise ActiveRecord::StaleObjectError.new(subject, "status") unless subject.lock_version == @lock_version
      defn = definition
      unless subject.transitions(by_form: defn&.observation_end_by_form? || false).include?(@to)
        if defn&.observation_end_by_form? && (Subject::BY_FORM.include?(@to) || Subject::BY_FORM.include?(subject.status))
          raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.by_form", form: defn.observation_end["date"].split(".").first))
        end
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.transition", from: label(subject.status), to: label(@to)))
      end

      before = snapshot(subject)
      attrs = attributes_for(subject)
      check_dates!(subject, attrs)
      subject.update!(attrs.merge(status: @to))
      subject.reload
      Audit.record(action: "subject.status_change", study: @study_id, target: subject, target_ref: subject.subject_no, subject_id: subject.id,
                   old_value: before, new_value: snapshot(subject), reason: @reason)
      subject
    end

    def attributes_for(subject)
      if subject.ended? # 訂正
        reject_dates!
        return {}
      end

      case @to
      when "enrolled"
        need!(@date, :eligibility_confirmed_on)
        reject_withdrawn!
        { eligibility_confirmed_on: @date }
      when "completed"
        need!(@date, :ended_on)
        reject_withdrawn!
        { ended_on: @date }
      when "discontinued", "screen_failed"
        need!(@date, :ended_on)
        { ended_on: @date, consent_withdrawn_on: @withdrawn }
      else
        reject_dates!
        {}
      end
    end

    # 日付は登録日から施設の今日まで（DB も確かめる。ここでは分かる言葉で返す）
    def check_dates!(subject, attrs)
      today = Time.current.in_time_zone(subject.study_site.timezone).to_date
      attrs.each do |field, value|
        next unless value.is_a?(Date)

        name = I18n.t("subjects.fields.#{field}")
        raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.future_date", field: name)) if value > today
        if value < subject.enrolled_on
          raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.before_enrolled", field: name, date: subject.enrolled_on.iso8601))
        end
      end
    end

    def need!(value, field)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.date_required", field: I18n.t("subjects.fields.#{field}"))) if value.nil?
    end

    def reject_withdrawn!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.withdrawn_not_allowed")) if @withdrawn
    end

    def reject_dates!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("subjects.errors.no_dates")) if @date || @withdrawn
    end

    def label(status) = I18n.t("subjects.statuses.#{status}", default: status)

    def definition
      version = DataCapture::Definition.current_version(@study_id)
      version && DataCapture::Definition.for_version(version)
    end

    def snapshot(s)
      { status: s.status, eligibility_confirmed_on: s.eligibility_confirmed_on&.iso8601, treatment_ended_on: s.treatment_ended_on&.iso8601,
        ended_on: s.ended_on&.iso8601,
        consent_withdrawn_on: s.consent_withdrawn_on&.iso8601, withdrawal_data_use: s.withdrawal_data_use }.compact
    end
  end
end
