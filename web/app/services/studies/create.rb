# frozen_string_literal: true

module Studies
  # 試験の作成（DS-01 5.2・6.1、DS-03）
  #
  #   Studies::Create.call(ctx, oid:, name_ja:, name_en: nil, regulatory_category:, blinding:, retention_years:,
  #                        dm_user:, lead_user:, reason: nil)   # => Result(value: Study)
  #
  # - 権限: 全体の study.create（UAT・開発は STUDY_ADMIN、本番環境は STUDY_CREATOR。段階 18。2026-12-19 のユーザーの決定）。
  # - 試験 ID を先に採番し、試験スコープに加えてから作る（RLS の読み取りの規則のため。DS-01 6.1）。続けて区画を作る（6.3）。
  # - 標準のロール（config/access/standard_roles.yml）を入れ、最初の担当者として DM と LEAD_DM（データマネジメント責任者）を付与する。
  #   2 つは別の人（spec.define と release.approve の職務分離。DS-01 5.5）。付与は Access::Grant と同じ検査と記録。
  # - 本番環境のほか（UAT・開発）では、UAT 用の施設 T01〜T03（テスト施設。準備中・確認の印なし・医療機関コードは DB の S＋6 桁）を
  #   同じトランザクションで作る（2026-12-16 のユーザーの決定。DS-04 3.1）。施設番号は数字だけでないので、自動の連番（001〜）に数えない。
  #   本番環境では試験の枠だけを作り（UAT 用の施設は作らない）、spec は UAT から公開のパッケージで届く（DS-01 5.2・DS-11 6 章）。
  #   本番環境の取り込みは、spec の規制の区分・盲検化がこの試験と同じかを確かめる（Release::ImportPackage）。
  # - 監査証跡: study.create、role.create（ロールごと）、role_assignment.grant（2 件）、study_site.add（UAT 用の施設ごと）。
  class Create < ApplicationService
    OID_FORMAT = /\A[A-Z][A-Z0-9_-]{1,19}\z/
    CATEGORIES = %w[gcp non_gcp].freeze
    BLINDINGS = %w[open single double].freeze
    UAT_SITES = %w[T01 T02 T03].freeze

    # UAT 用の施設を作る環境か（本番環境では作らない）
    def self.uat_sites? = Mcp::Settings.env != "production"

    def initialize(ctx, oid:, name_ja:, regulatory_category:, blinding:, retention_years:, dm_user:, lead_user:,
                   name_en: nil, reason: nil)
      super(ctx)
      @oid = oid.to_s.strip
      @name_ja = name_ja.to_s.strip
      @name_en = name_en.to_s.strip.presence
      @category = regulatory_category.to_s
      @blinding = blinding.to_s
      @retention = Integer(retention_years, exception: false)
      @dm_id = Integer(dm_user.respond_to?(:id) ? dm_user.id : dm_user, exception: false)
      @lead_id = Integer(lead_user.respond_to?(:id) ? lead_user.id : lead_user, exception: false)
      @reason = reason.to_s.strip.presence
    end

    private

    def authorize! = Access::Policy.authorize!(ctx, "study.create")

    def validate!
      errors = {}
      errors[:oid] = I18n.t("studies.create.oid_format") unless OID_FORMAT.match?(@oid)
      errors[:name_ja] = I18n.t("studies.create.name_required") if @name_ja.empty? || @name_ja.length > 200
      errors[:regulatory_category] = I18n.t("studies.create.invalid_choice") unless CATEGORIES.include?(@category)
      errors[:blinding] = I18n.t("studies.create.invalid_choice") unless BLINDINGS.include?(@blinding)
      errors[:retention_years] = I18n.t("studies.create.retention_range") unless @retention&.between?(1, 25)
      errors[:dm_user] = I18n.t("studies.create.user_required") unless @dm_id
      errors[:lead_user] = I18n.t("studies.create.user_required") unless @lead_id
      errors[:lead_user] = I18n.t("studies.create.same_person") if @dm_id && @dm_id == @lead_id
      raise ServiceError.new(:INVALID_INPUT, errors.values.uniq.join(" "), { fields: errors }) if errors.any?

      # 採番（INSERT ... RETURNING が読み取りの規則も満たすよう、先に ID を取ってスコープに入れる。同じ接続で使う）
      @study_id = ApplicationRecord.lease_connection.select_value("SELECT nextval(pg_get_serial_sequence('studies', 'id'))").to_i
    end

    def target_study_ids = []
    def scope_options = { creating_study: @study_id } # まだ付与がないため、採番した ID をスコープに入れる（Db::Scope）

    def perform
      study = ApplicationRecord.transaction(requires_new: true) do
        Study.create!(id: @study_id, oid: @oid, name_ja: @name_ja, name_en: @name_en, regulatory_category: @category,
                      blinding: @blinding, retention_years: @retention)
      end
      ApplicationRecord.lease_connection.select_value("SELECT edc_create_study_partitions($1)", "Studies::Create", [ study.id ])
      Audit.record(action: "study.create", study:, target: study, target_ref: study.oid,
                   new_value: { oid: study.oid, name_ja: study.name_ja, name_en: study.name_en,
                                regulatory_category: study.regulatory_category, blinding: study.blinding,
                                retention_years: study.retention_years },
                   reason: @reason)
      roles = create_roles(study)
      grant(study, @dm_id, roles.fetch("DM"))
      grant(study, @lead_id, roles.fetch("LEAD_DM"))
      add_uat_sites(study) if self.class.uat_sites?
      study
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("studies.create.oid_taken", oid: @oid))
    end

    def create_roles(study)
      StudyBuild::Engine.standard_roles.to_h do |r|
        role = Role.create!(study_id: study.id, code: r["code"], name_ja: r.dig("name", "ja"), name_en: r.dig("name", "en"),
                            permissions: r["permissions"], blinded: r.fetch("blinded", true),
                            site_scoped: r.fetch("site_scoped", false))
        Audit.record(action: "role.create", study:, target: role, target_ref: "#{study.oid}/#{role.code}",
                     new_value: { code: role.code, permissions: role.permissions, blinded: role.blinded,
                                  site_scoped: role.site_scoped })
        [ role.code, role ]
      end
    end

    # 施設の追加と同じ書き方と監査証跡（Sites::Writer.add!）。理由は試験の作成のもの
    def add_uat_sites(study)
      UAT_SITES.each do |code|
        Sites::Writer.add!(study, { "site" => code, "name_ja" => "テスト施設 #{code}", "name_en" => "Test Site #{code}",
                                    "timezone" => StudySite::DEFAULT_TIMEZONE }, I18n.t("studies.create.uat_sites"), nil)
      end
    end

    def grant(study, user_id, role)
      User.find_by(id: user_id) or raise ServiceError.new(:INVALID_INPUT, I18n.t("studies.create.user_not_found"))
      Access::Grant.apply!(ctx, study:, user: user_id, role:, reason: I18n.t("studies.create.initial_grant"), initial: true)
    end
  end
end
