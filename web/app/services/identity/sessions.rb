# frozen_string_literal: true

require "securerandom"

module Identity
  # セッションの開始と終了（DS-02 7 章）。Db::Scope.write の中で、利用者の行をロックしてから呼ぶ
  module Sessions
    module_function

    # 前のセッションを終了（superseded）してから新しいセッションを作る（1 人 1 つ）。Cookie の値を返す。
    # Cookie の値はランダム 32 バイト、DB には SHA-256 だけを保存する。ログインの成功として失敗の回数を 0 に戻す
    def start!(ctx, user, now: Time.current)
      UserSession.active.where(user_id: user.id).find_each do |s|
        s.end!("superseded", now:)
        AccessLog.write(ctx, event: "session_superseded", actor: user)
      end
      token = SecureRandom.urlsafe_base64(32)
      UserSession.create!(user_id: user.id, token_digest: UserSession.digest(token), created_at: now, last_seen_at: now,
                          expires_at: now + Settings.absolute_timeout, mfa_verified_at: now,
                          client_ip: ctx.client_ip, user_agent: ctx.user_agent&.slice(0, AccessLog::USER_AGENT_MAX))
      user.update!(failed_attempts: 0, last_login_at: now, last_used_at: now)
      AccessLog.write(ctx, event: "login_success", actor: user)
      token
    end

    # 利用者のセッションをすべて終了する（except のセッションを除く）。終了した数を返す
    def end_all!(user, reason, now: Time.current, except: nil)
      rel = UserSession.active.where(user_id: user.id)
      rel = rel.where.not(id: except.id) if except
      rel.to_a.each { _1.end!(reason, now:) }.size
    end
  end
end
