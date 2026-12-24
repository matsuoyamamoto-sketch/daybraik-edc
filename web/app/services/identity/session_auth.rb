# frozen_string_literal: true

module Identity
  # 要求ごとのセッションの確認（DS-02 7 章）
  #
  #   Identity::SessionAuth.call(ctx, token:)
  #   # => [:ok, user, session] / [:ended, reason] / [:none]
  #
  # - 無操作 30 分（idle_timeout）・作成から 12 時間（absolute_timeout）で終了し、アクセスログ session_timeout。
  # - 利用者が無効・ロック中なら終了する（無効化・ロックの処理でも終了させるが、念のため）。
  # - last_seen_at の更新は 1 分に 1 回まで。
  # - 終了したセッションの Cookie なら、終了の理由を返す（ログイン画面で「別の場所でログインしたため終了しました」などを出す）。
  module SessionAuth
    module_function

    def call(ctx, token:, now: Time.current)
      return [ :none ] if token.blank?

      Db::Scope.write(ctx, studies: []) do
        session = UserSession.lock.find_by(token_digest: UserSession.digest(token))
        next [ :none ] if session.nil?
        next [ :ended, session.end_reason ] unless session.active?

        user = session.user
        reason = end_reason(session, user, now)
        if reason
          session.end!(reason, now:)
          AccessLog.write(ctx, event: "session_timeout", actor: user) if reason.end_with?("_timeout")
          next [ :ended, reason ]
        end

        session.update!(last_seen_at: now) if now - session.last_seen_at >= Settings.last_seen_interval
        [ :ok, user, session ]
      end
    end

    def end_reason(session, user, now)
      return "disabled" unless user.active?
      return "locked" if user.locked?
      return "absolute_timeout" if now >= session.expires_at
      return "idle_timeout" if now - session.last_seen_at >= Settings.idle_timeout

      nil
    end
  end
end
