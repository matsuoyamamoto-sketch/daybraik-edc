# frozen_string_literal: true

module Identity
  # 連続失敗によるロックと自動解除（DS-02 3.1、6.1、OI-A10）。
  # 呼ぶ側が利用者の行をロック（SELECT … FOR UPDATE）し、Db::Scope.write の中で呼ぶ。
  # 監査証跡は全体の区画に、システムの処理（origin = system）として記録する
  module Lockout
    module_function

    # ロックから 30 分を過ぎていれば、先にロックを解く（解除を待つジョブは置かない）
    def auto_unlock_if_due!(user, now: Time.current)
      return false unless user.locked_at && user.locked_at <= now - Settings.auto_unlock_after

      user.update!(locked_at: nil, lock_reason: nil, failed_attempts: 0)
      Audit.record(action: "user.unlock", study: :global, target: user, target_ref: user.login,
                   old_value: { locked: true }, new_value: { locked: false }, reason: I18n.t("identity.auto_unlock_reason"))
      true
    end

    # 失敗を 1 回数え、5 回目でロックする。event: login_failure / mfa_failure / reauth_failure
    # （パスワードの変更・復旧コードの作り直しで今のパスワードが違うときも reauth_failure。filters に場面を入れる）
    def register_failure!(ctx, user, event:, login_attempted: nil, filters: nil, now: Time.current)
      user.failed_attempts += 1
      user.last_failed_at = now
      AccessLog.write(ctx, event:, actor: user, login_attempted:, filters:)
      if user.failed_attempts >= Settings.lockout_threshold && user.locked_at.nil?
        lock!(ctx, user, now:)
      else
        user.save!
      end
    end

    # ロック: セッションを終了し、OAuth のトークンを失効させ、本人と user.admin の保持者にメール（URS-SEC-004）
    def lock!(ctx, user, now:)
      user.locked_at = now
      user.lock_reason = "failed_attempts"
      user.save!
      Sessions.end_all!(user, "locked", now:)
      OauthRevocation.revoke_all!(user, reason: "locked", now:)
      Audit.record(action: "user.lock", study: :global, target: user, target_ref: user.login,
                   old_value: { locked: false }, new_value: { locked: true, lock_reason: "failed_attempts" })
      AccessLog.write(ctx, event: "account_locked", actor: user)
      Notify.mail(IdentityMailer, :account_locked, **Recipient.of(user), login: user.login, unlock_at: user.unlock_at)
      Notify.admins(IdentityMailer, :account_locked_admin, login: user.login, user_name: user.name_ja, locked_at: now)
    end
  end
end
