# frozen_string_literal: true

module Sites
  # 試験の施設の属性の個別の変更（DS-04 3.1・3.2、8 章）。施設番号は準備中のときだけ。施設名・英語名・医療機関コードは試験の中で
  # 変えられる（2026-12-16 に施設マスタをなくした。医療機関コードを空にすると DB が付けた S＋6 桁に戻す）。登録開始の条件の
  # 確認の印（審査委員会の承認・実施医療機関の長の許可・契約）は外すこともできる（登録中・登録終了の間は外せない。DB のトリガも
  # 確かめる）。終了した施設と、中止した施設（準備中に戻すまで）は変えられない。変更理由は求めない（2026-12-16 のユーザーの決定）
  #
  #   Sites::UpdateStudySite.call(ctx, study:, study_site:, lock_version:,
  #                               attrs: { site_code:, institution_code:, name_ja:, name_en:, irb_approved: true,
  #                                        head_approved: false, contract_signed: true, timezone: })
  class UpdateStudySite < ApplicationService
    TEXT_FIELDS = %w[site_code institution_code name_ja name_en timezone].freeze
    FIELDS = (TEXT_FIELDS + StudySite::CHECKS).freeze
    TRUE_VALUES = [ true, "true", "1" ].freeze
    FALSE_VALUES = [ false, "false", "0" ].freeze

    def initialize(ctx, study:, study_site:, lock_version:, attrs:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @id = Integer(study_site.respond_to?(:id) ? study_site.id : study_site, exception: false)
      @lock_version = Integer(lock_version, exception: false)
      @raw = attrs.to_h.transform_keys(&:to_s).slice(*FIELDS)
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)

    def validate!
      @attrs = @raw.slice(*TEXT_FIELDS).transform_values { _1.to_s.strip.presence }
      StudySite::CHECKS.each do |k|
        next unless @raw.key?(k)
        next @attrs[k] = true if TRUE_VALUES.include?(@raw[k])
        next @attrs[k] = false if FALSE_VALUES.include?(@raw[k])

        raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.format.#{k}", value: @raw[k]))
      end

      code = @attrs["site_code"]
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.site_required")) if @attrs.key?("site_code") && code.nil?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.format.site", value: code)) if code && !StudySite::SITE_CODE.match?(code)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.format.timezone", value: "")) if @attrs.key?("timezone") && @attrs["timezone"].nil?
      check_names!
    end

    def check_names!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.edit.name_required")) if @attrs.key?("name_ja") && @attrs["name_ja"].nil?

      StudySite::NAMES.each do |k|
        next unless @attrs[k] && @attrs[k].length > StudySite::NAME_MAX

        raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.name_too_long", max: StudySite::NAME_MAX))
      end
      code = @attrs["institution_code"]
      return if code.nil? || StudySite::INSTITUTION_CODE.match?(code)

      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.format.institution_code", value: code))
    end

    def perform
      ss = StudySite.lock.find_by(study_id: @study_id, id: @id) or raise ServiceError.new(:NOT_FOUND)
      raise ActiveRecord::StaleObjectError.new(ss, "update") if ss.lock_version != @lock_version
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("sites.plan.closed", site: ss.site_code)) if ss.closed?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("sites.plan.cancelled", site: ss.site_code)) if ss.cancelled?

      before = FIELDS.to_h { |k| [ k, ss.public_send(k) ] }
      attrs = @attrs.key?("institution_code") ? @attrs.merge("institution_code" => @attrs["institution_code"] || ss.auto_institution_code) : @attrs
      changed = attrs.reject { |k, v| before[k] == v }
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.edit.no_changes")) if changed.empty?

      check_institution!(ss, changed)
      check_state!(ss, changed)
      check_timezone!(changed)
      save!(ss, changed)
      Audit.record(action: "study_site.update", study: @study_id, target: ss, target_ref: ss.site_code,
                   old_value: before.slice(*changed.keys), new_value: changed)
      ss
    end

    # 施設番号は準備中だけ。登録中・登録終了の間は審査委員会の承認・長の許可（GCP は契約も）の確認を外せない（DS-04 4.2）
    def check_state!(ss, changed)
      if changed.key?("site_code") && !ss.pending?
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("sites.edit.site_code_pending_only"))
      end
      return unless ss.active?

      off = Status.required_checks(ss.study).select { changed[_1] == false }
      return if off.empty?

      fields = off.map { I18n.t("sites.fields.#{_1}") }.join(I18n.t("sites.list_separator"))
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("sites.plan.cannot_uncheck", site: ss.site_code, field: fields))
    end

    # 医療機関コード: S で始まる数字は DB が付ける（その施設の S＋6 桁だけ）。試験の中で一意
    def check_institution!(ss, changed)
      code = changed["institution_code"] or return
      if StudySite::AUTO_INSTITUTION_CODE.match?(code) && code != ss.auto_institution_code
        raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.institution_auto", value: code))
      end

      other = StudySite.where(study_id: @study_id, institution_code: code).where.not(id: ss.id).pick(:site_code)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.institution_taken", value: code, site: other)) if other
    end

    # 時刻帯は DB と同じ一覧（DB のトリガも拒否する。ここは分かる文言にするため）
    def check_timezone!(changed)
      return unless changed.key?("timezone")

      ok = ApplicationRecord.lease_connection.select_value("SELECT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = $1)",
                                                           "Sites::UpdateStudySite", [ changed["timezone"] ])
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.format.timezone", value: changed["timezone"])) unless ok
    end

    # 確かめた後にほかの人が同じ施設番号・医療機関コードを使ったとき
    def save!(ss, changed)
      ss.update!(changed)
    rescue ActiveRecord::RecordNotUnique => e
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.edit.site_code_taken", site: changed["site_code"])) if e.message.include?("ss_code_unique")

      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.edit.institution_taken", value: changed["institution_code"]))
    end
  end
end
