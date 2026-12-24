# frozen_string_literal: true

module Subjects
  # 症例の登録（DS-05 3 章）。その施設の data.entry、施設は登録中、画面で人が行う（DB も確かめる）。
  # 番号（施設番号-連番）・登録日（施設の今日）・初めの状態（spec の registration）は DB のトリガが付ける。個人情報の欄はない。
  # 種類が log の Visit（随時記録）は登録と同じトランザクションで開く（2026-12-13 のユーザーの決定。Definition#auto_open_events）
  #
  #   Subjects::Register.call(ctx, study:, study_site:)   # => Result(value: Subject)
  class Register < ApplicationService
    def initialize(ctx, study:, study_site:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @study_site_id = Integer(study_site.respond_to?(:id) ? study_site.id : study_site, exception: false)
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil # 施設を限った付与があるため、施設を読んでから確かめる

    def perform
      ss = StudySite.find_by(study_id: @study_id, id: @study_site_id) or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "data.entry", study: @study_id, site: ss.site_id)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.site_not_enrolling", site: ss.site_code)) unless ss.status == "enrolling"
      version = DataCapture::Definition.current_version(@study_id) or raise ServiceError.new(:STATE_CONFLICT, I18n.t("subjects.errors.no_version"))

      id = ApplicationRecord.lease_connection.select_value(<<~SQL.squish, "Subjects", [ @study_id, ss.id ])
        INSERT INTO subjects (study_id, study_site_id) VALUES ($1, $2) RETURNING id
      SQL
      subject = Subject.find_by!(study_id: @study_id, id:)
      Audit.record(action: "subject.register", study: @study_id, target: subject, target_ref: subject.subject_no, subject_id: subject.id,
                   new_value: { subject_no: subject.subject_no, site_code: ss.site_code, status: subject.status,
                                enrolled_on: subject.enrolled_on.iso8601,
                                eligibility_confirmed_on: subject.eligibility_confirmed_on&.iso8601 }.compact)
      DataCapture::Definition.for_version(version).auto_open_events.each do |oid|
        OpenEvent.insert!(ctx, study_id: @study_id, subject:, event_oid: oid, auto: true)
      end
      subject
    end
  end
end
