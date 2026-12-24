# frozen_string_literal: true

module Identity
  # Identity の日次ジョブ（DS-02 10 章）。システムの処理（channel = system）として実行する
  #
  #   Identity::DailyJob.call(now: Time.current)  # => { disabled: n, expiry_notices: n, oauth_expired: n }
  #
  # - 長期未使用の無効化: active で、最後の利用（ログイン又はトークンの使用。なければ有効化の日時）が 90 日より前の人を
  #   disabled（理由 inactivity）にし、セッション・トークン・リンクを無効にする。監査証跡 user.disable。本人にメール
  # - パスワードの期限の予告: 期限の 14 日前・3 日前（日付で判定。1 日 1 回の実行で 1 通ずつ）に本人へメール
  # - 招待のリンクの期限切れ: 行を変えない（使うときに期限で判定する）
  # - OAuth の期限切れ（DS-02 11.4）: 最初の認可から 7 日・最後の発行から 24 時間を過ぎた認可を expired / idle で失効させる
  #   （照合のときにも失効させる。アクセスログには残さない。13.2 の token_revoked は期限切れを除く）
  module DailyJob
    module_function

    def call(now: Time.current)
      ctx = RequestContext.system(channel: "system")
      Db::Scope.write(ctx, studies: []) do
        disabled = disable_inactive!(now)
        notices = notify_expiring!(now)
        expired = OauthGrants.expire_all!(now:)
        Audit.flush!
        { disabled:, expiry_notices: notices, oauth_expired: expired }
      end
    end

    def disable_inactive!(now)
      cutoff = now - Settings.inactivity_after
      users = User.lock.where(kind: "human", status: "active").where("coalesce(last_used_at, activated_at) < ?", cutoff)
      users.to_a.each do |user|
        user.update!(status: "disabled", disabled_at: now, disabled_reason: "inactivity")
        Disabling.after_disable!(user, now:)
        Audit.record(action: "user.disable", study: :global, target: user, target_ref: user.login,
                     old_value: { status: "active" }, new_value: { status: "disabled", disabled_reason: "inactivity" },
                     reason: I18n.t("identity.inactivity_reason", days: Settings.inactivity_after.in_days.to_i))
        Notify.mail(IdentityMailer, :account_disabled, **Recipient.of(user), reason: "inactivity")
      end.size
    end

    def notify_expiring!(now)
      sent = 0
      User.where(kind: "human", status: "active").where.not(password_changed_at: nil).find_each do |user|
        days = (user.password_expires_at.in_time_zone(user.time_zone).to_date - now.in_time_zone(user.time_zone).to_date).to_i
        next unless Settings.password_expiry_notice_days.include?(days)

        Notify.mail(IdentityMailer, :password_expiring, **Recipient.of(user), expires_at: user.password_expires_at)
        sent += 1
      end
      sent
    end
  end
end
