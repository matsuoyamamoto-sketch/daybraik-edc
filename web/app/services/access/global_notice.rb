# frozen_string_literal: true

module Access
  # 管理者権限の付け外しのメール（本人と、本人と操作した人のほかの利用者の管理者。コミットの後に送る）。
  # いっぺんに付けたロールは 1 通に並べる（2026-12-14 のユーザーの決定）
  module GlobalNotice
    module_function

    def notify!(ctx, user:, roles:, op:, reason:)
      values = { roles: roles.map { { code: _1.code, name_ja: _1.name_ja, name_en: _1.name_en } }, actor: ctx.actor.display_name, reason: }
      Notify.mail(IdentityMailer, :"global_role_#{op}", **Identity::Recipient.of(user), **values) if user.email
      Notify.admins(IdentityMailer, :global_role_admin, except: [ user.email, ctx.actor.email ].compact,
                                                         op:, login: user.login, user_name: user.display_name, **values)
    end
  end
end
