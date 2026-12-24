# frozen_string_literal: true

module Access
  # 管理者権限の付与の取り消し（DS-01 5.6、DS-02 3.1。2026-12-14 のユーザーの決定）
  #
  #   Access::GlobalRevoke.call(ctx, assignment:, reason:, user: nil)   # user を渡せば、その人の付与であることも確かめる
  #
  # - 権限: 全体の user.admin。理由は必須。自分自身の付与も外せる。標準の一覧から外したロールの付与も外せる。
  # - 利用者の管理者（user.admin を持つ有効なアカウント）が 0 人になる取り消しはできない（導入の手順に戻らないように）。
  #   同時に 2 人の付与を外しても 0 人にならないよう、user.admin を持つ管理者権限の行をロックしてから数える。
  # - 行は消さず revoked_at・revoked_by・revoke_reason を入れる。監査証跡 role_assignment.revoke（全体の区画）と
  #   アクセスログ permission_change（全体）。コミットの後に、本人とほかの利用者の管理者にメールで知らせる。
  class GlobalRevoke < ApplicationService
    ADMIN_ROLES_SQL = "study_id IS NULL AND 'user.admin' = ANY (permissions)"

    def initialize(ctx, assignment:, reason:, user: nil)
      super(ctx)
      @user_id = user.nil? ? nil : Integer(user.respond_to?(:id) ? user.id : user)
      @assignment_id = Integer(assignment.respond_to?(:id) ? assignment.id : assignment)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = []

    def authorize! = Access::Policy.authorize!(ctx, "user.admin")

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.empty?
    end

    def perform
      admin_roles = Role.where(ADMIN_ROLES_SQL).lock.to_a
      assignment = RoleAssignment.lock.find_by(id: @assignment_id, study_id: nil) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:NOT_FOUND) if @user_id && assignment.user_id != @user_id
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.revoke.already_revoked")) if assignment.revoked_at

      role = assignment.role
      user = User.find(assignment.user_id)
      check_last_admin!(assignment, admin_roles) if admin_roles.any? { _1.id == role.id && _1.active }

      assignment.update!(revoked_at: Time.current, revoked_by: ctx.actor.id, revoke_reason: @reason)
      value = { user: user.login, role: role.code }
      Audit.record(action: "role_assignment.revoke", study: :global, target: assignment, target_ref: "#{user.login}/#{role.code}",
                   old_value: value.merge(revoked: false), new_value: value.merge(revoked: true), reason: @reason)
      AccessLog.write(ctx, event: "permission_change", filters: value.merge(op: "revoke"))
      GlobalNotice.notify!(ctx, user:, roles: [ role ], op: "revoke", reason: @reason)
      assignment
    end

    # 外した後に、user.admin を持つ有効な（招待中・無効でない）アカウントが残るか
    def check_last_admin!(assignment, admin_roles)
      remaining = RoleAssignment.active.joins(:user)
                                .where(study_id: nil, role_id: admin_roles.select(&:active).map(&:id), users: { status: "active" })
                                .where.not(id: assignment.id).distinct.count(:user_id)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.global.last_admin")) if remaining.zero?
    end
  end
end
