# frozen_string_literal: true

module Access
  # テスト用の役に切り替える（DS-01 5.7。2026-12-16 のユーザーの決定）
  #
  #   Access::TestRoleStart.call(ctx, study:, site:, role:, session:)   # => Result（値は Access::TestRole::Active）
  #
  # - ctx はテスト用の役を入れない本人の文脈（切り替え中に別の役へ移るときも、ふだんの権限で確かめる）。
  # - 権限: その試験の uat.test（ふだんの付与）。本番環境では使えない（NOT_FOUND。DB のトリガも役の行を拒む）。
  # - 選べるのは UAT 用の施設（T01〜T03。中止を除く）と、施設単位の有効なロールだけ。
  # - 同じ施設・ロールの役の行があれば使い回し、なければ作る（付与した人は本人）。セッションにその行を入れる。
  # - 監査証跡 role_assignment.test_start（試験の区画。印は付けない）。
  class TestRoleStart < ApplicationService
    def initialize(ctx, study:, site:, role:, session:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @site_id = Integer(site.respond_to?(:id) ? site.id : site, exception: false)
      @role_id = Integer(role.respond_to?(:id) ? role.id : role, exception: false)
      @session = session
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize!
      raise ArgumentError, "テスト用の役はふだんの文脈で切り替えます" if ctx.test_assignment_id
      raise ServiceError.new(:NOT_FOUND) unless TestRole.enabled?

      Access::Policy.authorize!(ctx, "uat.test", study: @study_id)
    end

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.test_role.choose")) unless @site_id && @role_id
    end

    def perform
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      site = StudySite.selectable.find_by(study_id: study.id, site_id: @site_id, site_code: TestRole::SITE_CODES)
      role = Role.find_by(id: @role_id, study_id: study.id, site_scoped: true, active: true)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.test_role.invalid_choice")) unless site && role

      attrs = { user_id: ctx.actor.id, study_id: study.id, site_id: site.site_id, role_id: role.id }
      assignment = RoleAssignment.active_test.find_by(attrs)
      created = assignment.nil?
      assignment ||= RoleAssignment.create!(**attrs, test: true, granted_by: ctx.actor.id)
      UserSession.lock.find(@session.id).update!(test_assignment_id: assignment.id)
      @session.test_assignment_id = assignment.id
      Audit.record(action: "role_assignment.test_start", study:, target: assignment,
                   target_ref: "#{study.oid}/#{ctx.actor.login}/#{site.site_code}/#{role.code}",
                   new_value: { site: site.site_code, role: role.code, created: })
      TestRole::Active.new(id: assignment.id, study_id: study.id, study_oid: study.oid, site_id: site.site_id, site_code: site.site_code,
                           site_name: site.display_name, role_id: role.id, role_code: role.code,
                           role_name: Localized.pick(role.name_ja, role.name_en))
    end
  end
end
