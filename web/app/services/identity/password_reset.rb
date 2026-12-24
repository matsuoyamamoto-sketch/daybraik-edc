# frozen_string_literal: true

module Identity
  # パスワードの再設定（DS-02 4.4、決定 2）。本人がメールのリンクから行う
  #
  #   Identity::PasswordReset.request(ctx, identifier:)          # => Result.success（該当の有無にかかわらず同じ）
  #   Identity::PasswordReset.usable?(ctx, token:)               # => true / false（リンクを開いたとき）
  #   Identity::PasswordReset.verify(ctx, token:, code:)         # => Result（value は Grant。TOTP 又は復旧コード）
  #   Identity::PasswordReset.complete(ctx, token:, grant:, password:, confirmation:)  # => Result
  #
  # - 依頼: ログイン ID 又はメール。アクセスログ password_reset_requested（該当なしも。入力値は login_attempted に）。
  #   有効なアカウントで、ロック中でなく、1 時間に 3 回以内ならリンク（1 時間有効、1 回）をメールで送る。
  #   ロックから 30 分を過ぎていれば先に自動で解除する（6.1 と同じ）。ロック中なら送らない
  # - 確認: リンクに加えて TOTP 又は復旧コード（メールの乗っ取りだけでは再設定できない）。失敗はロックの回数に数える
  # - 完了: 規則で確かめて保存（最短の使用期間は適用しない）。すべてのセッションを終了し、OAuth のトークンを失効させ、
  #   リンクを使用済みにする。監査証跡 user.password_reset。本人にメール
  module PasswordReset
    PURPOSE = "password_reset"
    # TOTP が合ってから新しいパスワードを入れるまでの印（暗号化 Cookie に入れる）
    Grant = Data.define(:token_id, :user_id, :expires_at) do
      def self.from_cookie(value)
        return nil unless value.is_a?(Hash) && %w[tid uid exp].all? { value[_1].is_a?(Integer) }

        new(token_id: value["tid"], user_id: value["uid"], expires_at: Time.zone.at(value["exp"]))
      end

      def to_cookie = { "tid" => token_id, "uid" => user_id, "exp" => expires_at.to_i }
      def valid_for?(token, now = Time.current) = token.id == token_id && token.user_id == user_id && now < expires_at
    end

    FIND_SQL = "lower(login) = lower(:id) OR (kind = 'human' AND lower(email) = lower(:id))"

    module_function

    def request(ctx, identifier:)
      id = identifier.to_s.strip[0, 254]
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        candidates = id.empty? ? [] : User.lock.where(FIND_SQL, id:).to_a
        user = candidates.find { _1.login.casecmp?(id) } || candidates.first
        AccessLog.write(ctx, event: "password_reset_requested", actor: user&.human? ? user : nil, login_attempted: id)
        send_link!(user, created_by: User::SYSTEM_ID, now:) if user&.human?
        Audit.flush!
      end
      Result.success
    end

    # リンクを送れるなら送る。送ったら true
    def send_link!(user, created_by:, now:)
      Lockout.auto_unlock_if_due!(user, now:)
      return false if !user.active? || user.locked?
      return false if OneTimeToken.where(user_id: user.id, purpose: PURPOSE).where("created_at > ?", now - 1.hour).count >=
                      Settings.password_reset_per_hour

      token = OneTimeTokens.issue!(user, purpose: PURPOSE, created_by:, valid_for: Settings.password_reset_valid_for, now:)
      Notify.mail(IdentityMailer, :password_reset, **Recipient.of(user), token:,
                                                   expires_at: now + Settings.password_reset_valid_for)
      true
    end

    def usable?(ctx, token:)
      Db::Scope.read(ctx, studies: []) { !find(token, Time.current).nil? }
    end

    def verify(ctx, token:, code:)
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        link, user = find(token, now, lock: true)
        result = if link.nil?
          invalid_link
        else
          outcome = SecondFactor.verify!(ctx, user, code, now:)
          if outcome
            user.update!(failed_attempts: 0) if user.failed_attempts.positive?
            Result.success(Grant.new(token_id: link.id, user_id: user.id,
                                     expires_at: [ now + Settings.reset_verified_for, link.expires_at ].min),
                           { recovery_remaining: outcome.recovery_remaining }.compact)
          else
            Lockout.register_failure!(ctx, user, event: "mfa_failure", filters: { purpose: "password_reset" }, now:)
            user.locked? ? invalid_link : Result.failure(:UNAUTHENTICATED, I18n.t("identity.invalid_otp"))
          end
        end
        Audit.flush!
        result
      end
    end

    def complete(ctx, token:, grant:, password:, confirmation:)
      Db::Scope.write(ctx, studies: []) do
        result = complete!(token, grant, password.to_s, confirmation.to_s, Time.current)
        Audit.flush!
        result
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    end

    def complete!(token, grant, password, confirmation, now)
      link, user = find(token, now, lock: true)
      return invalid_link if link.nil? || grant.nil? || !grant.valid_for?(link, now)
      return Result.failure(:INVALID_INPUT, I18n.t("identity.password.confirmation_mismatch")) if password != confirmation

      PasswordPolicy.check!(password, user:, now:)
      user.failed_attempts = 0
      Passwords.set!(user, password, now:)
      link.update!(used_at: now)
      Sessions.end_all!(user, "password_changed", now:)
      OauthRevocation.revoke_all!(user, reason: "password_changed", now:)
      Audit.record(action: "user.password_reset", study: :global, target: user, target_ref: user.login,
                   new_value: { password_changed: true })
      Notify.mail(IdentityMailer, :password_changed, **Recipient.of(user), at: now)
      Result.success
    end

    # [リンク, 利用者]。使えなければ nil（期限切れ・使用済み・置き換え済み・利用者が無効かロック中）
    def find(token, now, lock: false)
      link = OneTimeToken.find_usable(token, purpose: PURPOSE, now:) or return nil
      link.lock! if lock
      user = lock ? User.lock.find(link.user_id) : User.find(link.user_id)
      Lockout.auto_unlock_if_due!(user, now:) if lock
      still_locked = user.locked? && user.unlock_at > now # 読むだけのときは、30 分を過ぎたロックを解けたものとみなす
      return nil if !user.active? || still_locked || !link.usable?(now)

      [ link, user ]
    end

    def invalid_link = Result.failure(:NOT_FOUND, I18n.t("identity.reset.invalid_link"), { invalid_link: true })
  end
end
