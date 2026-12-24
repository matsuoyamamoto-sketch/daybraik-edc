# frozen_string_literal: true

module Identity
  # 最初の利用者の管理者（導入の手順。DS-01 5.6、DS-02 3.1、DS-14 IQ-08。2026-12-14 のユーザーの決定）
  #
  #   Identity::BootstrapAdmin.call(RequestContext.system(global_read: true), email:, name_ja:, verification_method:, reason:,
  #                                 name_en: nil, locale: "ja", verification_note: nil)
  #   # => Result（value は { user:, invited: true/false, resent: true/false }）
  #
  # - システムの処理だけ（bin/rails edc:admin:bootstrap）。画面・MCP からは呼べない（操作者がシステム利用者でなければ拒否）。
  # - 標準の管理者権限を DB に入れ（Access::GlobalRoles.sync!）、利用者の管理（user.admin）を持つ無効でないアカウントが
  #   1 人もいないときだけ、USER_ADMIN を付けて招待する（Identity::Invite と同じ。既存のアカウントなら付与だけ）。
  #   いれば止める（以後の付け外しは利用者の管理の画面で行う）。ただし、いるのがその人だけで招待中なら（72 時間を過ぎたときなど）、
  #   招待のリンクを送り直す。
  # - 監査証跡 role.create・role.update（入れたロール）・user.invite・user.identity_verify・role_assignment.grant（全体の区画。
  #   操作者はシステム）。
  class BootstrapAdmin < Invite
    ROLE_CODE = "USER_ADMIN"

    def initialize(ctx, email:, name_ja:, verification_method:, reason:, name_en: nil, locale: "ja", verification_note: nil)
      super(ctx, study: nil, email:, name_ja:, roles: [ 0 ], verification_method:, name_en:, locale:, verification_note:, reason:)
    end

    private

    def authorize!
      raise ServiceError.new(:PERMISSION_DENIED) unless ctx.actor.system?
    end

    def perform
      Access::GlobalRoles.sync!
      role = Role.find_by(study_id: nil, code: ROLE_CODE, active: true) or raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.bootstrap.no_role"))
      holders = admin_holders
      return resend!(holders.first) if holders.size == 1 && holders.first.invited? && holders.first.login == @login
      if holders.any?
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.bootstrap.admin_exists", logins: holders.map(&:login).join(", ")))
      end

      @roles = [ role.id ]
      super.merge(resent: false)
    end

    # user.admin を持つ管理者権限の、取り消されていない付与がある、無効でないアカウント
    def admin_holders
      ids = RoleAssignment.active.joins(:role).where(study_id: nil, roles: { active: true })
                          .where("'user.admin' = ANY (roles.permissions)").distinct.pluck(:user_id)
      User.lock.where(id: ids, kind: "human").where.not(status: "disabled").order(:login).to_a
    end

    def resend!(user)
      Invitation.send_link!(ctx, user, now: Time.current)
      Audit.record(action: "user.invite", study: :global, target: user, target_ref: user.login, new_value: { resent: true },
                   reason: @reason)
      { user:, invited: false, resent: true }
    end
  end
end
