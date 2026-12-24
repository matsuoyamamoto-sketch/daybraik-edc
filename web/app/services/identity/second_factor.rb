# frozen_string_literal: true

module Identity
  # 2 つ目の要素（TOTP 又は復旧コード）の確認（DS-02 5.2）。ログイン・再設定で使う。
  # 失敗の数え方（Lockout）は呼ぶ側が行う。利用者の行をロックしてから、Db::Scope.write の中で呼ぶ
  module SecondFactor
    Outcome = Data.define(:kind, :recovery_remaining)

    module_function

    # 合えば Outcome（kind は :totp / :recovery）、合わなければ nil
    def verify!(ctx, user, code, now: Time.current)
      if code.to_s.gsub(/\s/, "").match?(/\A\d{6}\z/)
        credential = MfaCredential.usable.lock.find_by(user_id: user.id) or return nil
        step = Totp.verify(credential.secret, code, after_step: credential.last_used_step, now:) or return nil
        credential.update!(last_used_step: step)
        Outcome.new(kind: :totp, recovery_remaining: nil)
      elsif RecoveryCodes.format?(code)
        remaining = RecoveryCodes.use!(user, code, now:) or return nil
        AccessLog.write(ctx, event: "recovery_code_used", actor: user)
        Notify.mail(IdentityMailer, :recovery_code_used, **Recipient.of(user), remaining:, at: now)
        Outcome.new(kind: :recovery, recovery_remaining: remaining)
      end
    end
  end
end
