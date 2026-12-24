# frozen_string_literal: true

module Identity
  # ログインの 2 段目: TOTP 又は復旧コード（DS-02 5.2、6.1、7.1）
  #
  #   Identity::OtpStep.call(ctx, pending:, code:)
  #   # => Result（成功なら value はセッションの Cookie の値。復旧コードを使ったら details[:recovery_remaining]）
  #
  # - TOTP は前後 1 ステップまで。使ったステップ以前のコードは受け付けない（同じコードの再使用を拒否）。
  # - 復旧コードは TOTP の代わりに 1 回だけ使える（アクセスログ recovery_code_used、本人にメール）。
  # - 失敗は failed_attempts に足す（パスワードの失敗と合わせて 5 回でロック）。
  # - 成功: 前のセッションを終了（superseded）してから新しいセッションを作る（1 人 1 つ）。
  # - 仮の状態が期限切れ・利用者が無効・ロック中・登録が要る状態なら、1 段目からやり直させる（restart）。
  class OtpStep
    def self.call(ctx, pending:, code:) = new(ctx, pending:, code:).run

    def initialize(ctx, pending:, code:)
      @ctx = ctx
      @pending = pending
      @code = code.to_s
    end

    def run
      Db::Scope.write(@ctx, studies: []) do
        result = attempt(Time.current)
        Audit.flush!
        result
      end
    end

    private

    def attempt(now)
      return restart if @pending.nil? || @pending.expired?(now) || @pending.enroll

      user = User.lock.find_by(id: @pending.user_id)
      return restart if user.nil? || user.system? || !user.active? || user.locked? || user.mfa_reenroll_required

      outcome = SecondFactor.verify!(@ctx, user, @code, now:)
      if outcome.nil?
        Lockout.register_failure!(@ctx, user, event: "mfa_failure", now:)
        return user.locked? ? restart : Result.failure(:UNAUTHENTICATED, I18n.t("identity.invalid_otp"))
      end

      Result.success(Sessions.start!(@ctx, user, now:), { recovery_remaining: outcome.recovery_remaining }.compact)
    end

    def restart = Result.failure(:UNAUTHENTICATED, I18n.t("identity.login_restart"), { restart: true })
  end
end
