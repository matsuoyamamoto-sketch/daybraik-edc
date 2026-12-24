# frozen_string_literal: true

module Queries
  # 手動クエリの発行（DS-07 4.1・5 章・8 章）。画面・人・その施設の query.raise。発行元は、その施設でのロールに sdv.record があれば
  # monitor、なければ dm（決定 12）。文面は利用者の言語で持つ（決定 10）。相対日・盲検語の警告は、確かめた（confirm_warnings）ときだけ
  # 発行し、警告の種類を監査証跡 query.confirm_warnings に残す（8 章）。対象の症例・Visit、発行者・経路と監査証跡 query.raise は
  # DB のトリガが入れる
  #
  #   Queries::Raise.call(ctx, study:, form_instance:, group:, row:, item:, text:, check: nil, confirm_warnings: false)
  #   # => Result(value: Query)。警告を確かめていなければ INVALID_INPUT（details[:warnings]）
  class Raise < ApplicationService
    include Db::Connection

    TEXT_MIN = 2
    TEXT_MAX = 2000
    INSERT_SQL = <<~SQL.squish
      INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, check_oid, text)
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9::jsonb) RETURNING id
    SQL

    def initialize(ctx, study:, form_instance:, group:, row:, item:, text:, check: nil, confirm_warnings: false)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @form_instance_id = Integer((form_instance.respond_to?(:id) ? form_instance.id : form_instance).to_s, exception: false)
      @group = group.to_s
      @row = Integer(row.to_s, exception: false)
      @item = item.to_s
      @text = text.to_s.strip
      @check = check.presence
      @confirm = ActiveModel::Type::Boolean.new.cast(confirm_warnings) == true
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = ::Access::Policy.authorize!(ctx, "query.raise", study: @study_id)
    def audited_by_db? = true

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.text_length", min: TEXT_MIN, max: TEXT_MAX)) unless
        @text.length.between?(TEXT_MIN, TEXT_MAX)
      raise ServiceError.new(:NOT_FOUND) if @form_instance_id.nil? || @row.nil? || @row < 1
    end

    def perform
      fi = FormInstance.find_by(study_id: @study_id, id: @form_instance_id) or raise ServiceError.new(:NOT_FOUND)
      subject = Subject.includes(:study_site).find_by!(study_id: @study_id, id: fi.event_instance.subject_id)
      site = subject.study_site
      ::Access::Policy.authorize!(ctx, "query.raise", study: @study_id, site: site.site_id)
      unless Permissions::ENTRY_SITE_STATUSES.include?(site.status)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("queries.errors.site_closed"))
      end

      study = Study.find(@study_id)
      defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(@study_id))
      check_target!(defn, fi)
      warnings = TextCheck.warnings(study, defn, @text)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.confirm_warnings"), { warnings: }) if warnings.any? && !@confirm

      origin = ::Access::Policy.allowed?(ctx, "sdv.record", study: @study_id, site: site.site_id) ? "monitor" : "dm"
      text = JSON.generate({ I18n.locale.to_s => @text })
      id = conn.select_value(INSERT_SQL, "Queries", [ @study_id, "qry_#{ULID.generate}", origin, fi.id, @group, @row, @item, @check, text ]).to_i
      query = Query.find_by!(study_id: @study_id, id:)
      if warnings.any?
        Audit.record(action: "query.confirm_warnings", study: @study_id, target: query, target_ref: query.number, subject_id: subject.id,
                     form_oid: fi.form_oid, item_oid: @item, row_no: @row, new_value: { warnings: })
      end
      query
    end

    # 対象（最新の版のフォームにある項目、削除していない行）。DB のトリガ（edc_query_target）も確かめる（ここは分かりやすいお知らせのため）
    def check_target!(defn, fi)
      item = defn.item(fi.form_oid, @item)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.target_not_found")) unless item && item.group_oid == @group

      row = conn.select_rows("SELECT removed_at FROM item_group_rows WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4",
                             "Queries", [ @study_id, fi.id, @group, @row ]).first
      # 行は値を保存したときに作られる。その行の値のない項目には出せる（2 章）が、行のないグループ・削除した行には出せない
      raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.target_not_found")) if row.nil? || row.first
    end
  end
end
