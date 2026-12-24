# frozen_string_literal: true

module Identity
  # 多要素認証のリセットの後のログイン（DS-02 5.3 の 3）: パスワードの確認の後に TOTP を登録し、ログインを済ませる
  #
  #   Identity::EnrollStep.prepare(ctx, pending:)        # => Result（value は TotpEnrollment。画面に QR を出す）
  #   Identity::EnrollStep.call(ctx, pending:, code:)    # => Result（value はセッションの Cookie の値、details[:recovery_codes]）
  #
  # 6 桁が合わないときは失敗の回数に数えない（秘密鍵はこの画面の本人にしか見えないため）。IP ごとの流量で抑える
  module EnrollStep
    module_function

    def prepare(ctx, pending:)
      Db::Scope.write(ctx, studies: []) do
        user = enrollable_user(pending, Time.current) or next restart
        Result.success(TotpEnrollment.new(Mfa.pending_credential!(user), login: user.login))
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message)
    end

    def call(ctx, pending:, code:)
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        user = enrollable_user(pending, now) or next restart
        credential = Mfa.pending_credential!(user, now:)
        codes = Mfa.confirm!(user, credential, code, now:)
        next Result.failure(:INVALID_INPUT, I18n.t("identity.invalid_otp")) unless codes

        token = Sessions.start!(ctx, user, now:)
        Audit.flush!
        Result.success(token, { recovery_codes: codes })
      end
    end

    def enrollable_user(pending, now)
      return nil if pending.nil? || pending.expired?(now) || !pending.enroll

      user = User.lock.find_by(id: pending.user_id)
      user if user&.human? && user.active? && !user.locked? && user.mfa_reenroll_required
    end

    def restart = Result.failure(:UNAUTHENTICATED, I18n.t("identity.login_restart"), { restart: true })
  end
end
