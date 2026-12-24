# frozen_string_literal: true

module Access
  # ロールの付与（DS-01 5.5・5.6、URS-USR-007）
  #
  #   Access::Grant.call(ctx, study:, user:, role:, site_id: nil, reason: nil)
  #   Access::Grant.apply!(ctx, study:, user:, role:, site_id: nil, reason: nil)  # 既にある Db::Scope.write の中で（招待）
  #   Access::Grant.apply!(ctx, study:, user:, role:, reason:, initial: true)       # 試験の作成の最初の付与
  #
  # - 権限: 試験の user.manage（apply! は呼ぶ側が確かめる）。施設を限って user.manage を付与された人（標準では PI）は、
  #   その施設の施設単位のロールだけを付与できる（Access::ManagedSites。2026-12-16）。試験の作成の最初の付与（initial）は、
  #   試験を作った人がまだ試験の user.manage を持たないため、この施設の確かめをしない（Studies::Create が確かめる）。
  # - 施設単位のロールは施設を指定する。使用終了のロール、終了・アーカイブの試験には付与できない。
  # - 範囲が「試験」の権限（施設を限った付与では効かない。DS-01 5.1）を持つロールは、施設を限って付与できない（2026-12-21 の
  #   ユーザーの決定。標準のロールでは MONITOR・DM など施設単位でないロールのすべて。前に付与したものはそのまま）。
  # - 職務分離: すでに持っている付与と新しい付与を合わせた権限で判定する（ロールを分けても回避できない）。
  #   施設単位のロール（PI・SUBI・CRC など）と、施設を限らない付与（見るだけのロールを除く）も同じ人に併せて持たせない
  #   （DS-01 5.5。2026-12-16 のユーザーの決定）。
  #   同じ利用者への付与が同時に走っても判定を外さないよう、利用者の行をロックしてから判定する。
  # - 監査証跡 role_assignment.grant（試験の区画）と、アクセスログ permission_change に記録する。
  #   アクセスログの対象者・ロール・施設は filters 列に入れる（DS-01 8 章）。
  class Grant < ApplicationService
    def self.apply!(ctx, study:, user:, role:, site_id: nil, reason: nil, initial: false)
      new(ctx, study:, user:, role:, site_id:, reason:, initial:).send(:perform)
    end

    # 職務分離の違反（持っている付与の権限の並びと新しいロールの権限を合わせて判定）。利用者の一括の plan（Users::BulkPlan）も使う
    def self.sod_violations(held_permissions, role) = Access::Rules.sod_violations(held_permissions.flatten | role.permissions)

    # 施設単位のロールと施設を限らない付与（ロールの権限が見るだけのものを除く）の併用か。held は [施設単位か, 施設 ID, 権限] の並び。
    # 施設を限って付与したほかのロール（権限がすべて範囲「試験・施設」の、施設のモニターなど）は数えない
    def self.site_role_conflict?(held, role, site_id)
      wide = ->(held_site_id, perms) { held_site_id.nil? && !Access::Rules.observe_only?(perms) }
      if role.site_scoped
        held.any? { |_, held_site_id, perms| wide.(held_site_id, perms) }
      else
        wide.(site_id, role.permissions) && held.any? { |site_scoped, _, _| site_scoped }
      end
    end

    def initialize(ctx, study:, user:, role:, site_id: nil, reason: nil, initial: false)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @user_id = Integer(user.respond_to?(:id) ? user.id : user)
      @role_id = Integer(role.respond_to?(:id) ? role.id : role)
      @site_id = site_id.presence && Integer(site_id)
      @reason = reason
      @initial = initial
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "user.manage", study: @study_id)

    def perform
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      role = Role.find_by(id: @role_id, study_id: study.id) or raise ServiceError.new(:INVALID_INPUT, I18n.t("access.grant.role_not_in_study"))
      check_managed_site!(study, role) unless @initial
      user = User.lock.find_by(id: @user_id) or raise ServiceError.new(:NOT_FOUND)
      check_state!(study, role, user)
      check_sod!(study, role, user)
      check_site_role_exclusive!(study, role, user)

      assignment = ApplicationRecord.transaction(requires_new: true) do
        RoleAssignment.create!(user_id: user.id, study_id: study.id, site_id: @site_id, role_id: role.id,
                               granted_by: ctx.actor.id)
      end
      value = { user: user.login, role: role.code, site_id: @site_id }
      Audit.record(action: "role_assignment.grant", study:, target: assignment,
                   target_ref: "#{study.oid}/#{user.login}/#{role.code}", new_value: value, reason: @reason)
      AccessLog.write(ctx, event: "permission_change", study_id: study.id, filters: value.merge(op: "grant"))
      assignment
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.grant.already_granted"))
    end

    # 施設に限った user.manage は、その施設の施設単位のロールだけ
    def check_managed_site!(study, role)
      return if ManagedSites.allowed?(ManagedSites.site_ids(ctx, study.id), role:, site_id: @site_id)

      raise ServiceError.new(:PERMISSION_DENIED, I18n.t("access.grant.site_manager_only"))
    end

    def check_state!(study, role, user)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.grant.study_closed")) if study.closed?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.grant.role_inactive")) unless role.active
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.grant.site_required")) if role.site_scoped && @site_id.nil?
      check_site_limit!(role) if @site_id && !role.site_scoped
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.grant.system_user")) if user.system?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.grant.user_disabled")) if user.disabled?
    end

    # 施設を限ると効かない権限があれば断る（その権限の名前を 3 つまで示す。名前は画面のロールの表と同じ）
    def check_site_limit!(role)
      wide = Access::Rules.study_wide_permissions(role.permissions)
      return if wide.empty?

      names = wide.first(3).map { I18n.t("access.grant.permission_name", name: I18n.t("access.permissions.#{_1}")) }
      names << I18n.t("access.grant.and_more", count: wide.size - 3) if wide.size > 3
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.grant.study_wide_role", role: role.code,
                                                                                   permissions: ListText.join(names, :comma)))
    end

    def check_sod!(study, role, user)
      held = RoleAssignment.active.joins(:role).where(user_id: user.id, study_id: study.id).pluck("roles.permissions")
      violations = self.class.sod_violations(held, role)
      return if violations.empty?

      raise ServiceError.new(:SOD_VIOLATION,
                             I18n.t("access.grant.sod_violation", reasons: ListText.join(violations.map { _1["reason"] }, :comma)),
                             { rules: violations })
    end

    # 施設単位のロールの付与と、施設を限らない付与（ロールの権限が見るだけのものを除く）を併せて持たせない（site_role_conflict?）
    def check_site_role_exclusive!(study, role, user)
      held = RoleAssignment.active.joins(:role).where(user_id: user.id, study_id: study.id)
                           .pluck("roles.site_scoped", "role_assignments.site_id", "roles.permissions")
      return unless self.class.site_role_conflict?(held, role, @site_id)

      rule = Access::Rules.site_role_exclusive
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("access.grant.site_role_exclusive"), { rules: [ { "reason" => rule["reason"] } ] })
    end
  end
end
