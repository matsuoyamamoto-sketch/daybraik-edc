# frozen_string_literal: true

module Identity
  # ログインの 1 段目: ログイン ID とパスワード（DS-02 6.1）
  #
  #   Identity::PasswordStep.call(ctx, login:, password:)  # => Result（成功なら value は PendingLogin）
  #
  # ctx は未ログインの文脈（RequestContext.system(channel: "web", …)。操作者はシステム利用者）。
  # - 該当なし・無効・ロック中・パスワード違い・システム利用者は、同じ文言で失敗にする（アカウントの存在を推測させない）。
  #   該当がなくても bcrypt を 1 回計算して、時間もそろえる。
  # - 失敗は failed_attempts に足し、5 回目でロックする。ロックから 30 分を過ぎていれば先に解除する。
  # - 成功してもセッションは作らない（TOTP の入力まで仮の状態。5 分）。failed_attempts は TOTP まで済んだときに 0 に戻す。
  #   多要素認証のリセットの後（mfa_reenroll_required）は、TOTP の確認の代わりに登録へ進む（enroll。DS-02 5.3）。
  # - 成功・失敗のすべてをアクセスログに記録する。
  class PasswordStep
    DUMMY_DIGEST = BCrypt::Password.create("edc-dummy-password", cost: BCrypt::Engine::MIN_COST).to_s.freeze

    def self.call(ctx, login:, password:) = new(ctx, login:, password:).run

    def initialize(ctx, login:, password:)
      @ctx = ctx
      @login = login.to_s.strip
      @password = password.to_s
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
      user = @login.empty? ? nil : User.lock.find_by("lower(login) = lower(?)", @login)
      if user.nil? || user.system?
        BCrypt::Password.new(DUMMY_DIGEST).is_password?(@password)
        AccessLog.write(@ctx, event: "login_failure", actor: nil, login_attempted: @login)
        return failure
      end

      Lockout.auto_unlock_if_due!(user, now:)
      if !user.active? || user.locked?
        BCrypt::Password.new(DUMMY_DIGEST).is_password?(@password)
        AccessLog.write(@ctx, event: "login_failure", actor: user, login_attempted: @login)
        return failure
      end

      if user.authenticate(@password)
        Result.success(PendingLogin.new(user_id: user.id, expires_at: now + Settings.pending_login_for,
                                        enroll: user.mfa_reenroll_required))
      else
        Lockout.register_failure!(@ctx, user, event: "login_failure", login_attempted: @login, now:)
        failure
      end
    end

    def failure = Result.failure(:UNAUTHENTICATED, I18n.t("identity.invalid_credentials"))
  end
end
