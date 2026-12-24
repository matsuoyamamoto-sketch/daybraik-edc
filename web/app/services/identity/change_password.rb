# frozen_string_literal: true

module Identity
  # 本人によるパスワードの変更（DS-02 4.2、4.3）
  #
  #   Identity::ChangePassword.call(ctx, session:, current_password:, new_password:, confirmation:)  # => Result
  #
  # 1. 今のパスワードを確かめる（違えばロックの回数に数える。アクセスログ reauth_failure）
  # 2. 新しいパスワードを規則で確かめる（最短の使用期間は、期限切れの変更では適用しない）
  # 3. 保存し、履歴に足す。今のセッション以外のセッションを終了し、OAuth のトークンをすべて失効させる
  # 4. 監査証跡 user.password_change（{"password_changed": true} だけ）。本人にメール
  # ロックされたら details[:locked]（画面はログイン画面へ戻す。ロックでセッションも終わっている）
  class ChangePassword
    def self.call(ctx, **args) = new(ctx, **args).run

    def initialize(ctx, session:, current_password:, new_password:, confirmation:)
      @ctx = ctx
      @session = session
      @current = current_password.to_s
      @new = new_password.to_s
      @confirmation = confirmation.to_s
    end

    def run
      Db::Scope.write(@ctx, studies: []) do
        result = attempt(Time.current)
        Audit.flush!
        result
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    end

    private

    def attempt(now)
      user = User.lock.find(@ctx.actor.id)
      return Result.failure(:INVALID_INPUT, I18n.t("identity.password.confirmation_mismatch")) if @new != @confirmation

      unless user.authenticate(@current)
        Lockout.register_failure!(@ctx, user, event: "reauth_failure", filters: { purpose: "password_change" }, now:)
        return Result.failure(:UNAUTHENTICATED, I18n.t("identity.password.current_invalid"), { locked: user.locked? })
      end

      PasswordPolicy.check!(@new, user:, enforce_min_age: !user.password_expired?(now), now:)
      user.failed_attempts = 0
      Passwords.set!(user, @new, now:)
      Sessions.end_all!(user, "password_changed", now:, except: @session)
      OauthRevocation.revoke_all!(user, reason: "password_changed", now:)
      Audit.record(action: "user.password_change", study: :global, target: user, target_ref: user.login,
                   new_value: { password_changed: true })
      Notify.mail(IdentityMailer, :password_changed, **Recipient.of(user), at: now)
      Result.success
    end
  end
end
