# frozen_string_literal: true

module Identity
  # 復旧コードの作り直し（DS-02 5.2）。前のコードはすべて無効になる。今のパスワードで本人を確かめる
  #
  #   Identity::RegenerateRecoveryCodes.call(ctx, password:)  # => Result（value は新しいコード。一度だけ表示する）
  module RegenerateRecoveryCodes
    module_function

    def call(ctx, password:)
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        user = User.lock.find(ctx.actor.id)
        credential = MfaCredential.usable.find_by(user_id: user.id)
        result = if credential.nil?
          Result.failure(:STATE_CONFLICT, I18n.t("identity.mfa.not_enrolled"))
        elsif !user.authenticate(password.to_s)
          Lockout.register_failure!(ctx, user, event: "reauth_failure", filters: { purpose: "recovery_codes" }, now:)
          Result.failure(:UNAUTHENTICATED, I18n.t("identity.password.current_invalid"), { locked: user.locked? })
        else
          user.update!(failed_attempts: 0)
          codes = RecoveryCodes.generate!(user, credential, now:)
          Audit.record(action: "user.recovery_codes_regenerate", study: :global, target: user, target_ref: user.login,
                       new_value: { recovery_codes: codes.size })
          Result.success(codes)
        end
        Audit.flush!
        result
      end
    end
  end
end
