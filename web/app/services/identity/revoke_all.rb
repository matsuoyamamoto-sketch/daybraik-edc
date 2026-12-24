# frozen_string_literal: true

module Identity
  # 全員のセッション・AI の接続（OAuth の認可とトークン）・未使用のパスワードの再設定のリンクを終わらせる（OI-B27）。
  # DB を前の時刻に戻した後（運用の手順書 OP-02）、戻した時刻より後に切ったものが生き返るため、利用者に開く前に流す。漏えいの疑いでも使う。
  #
  # - システムの処理だけ（bin/rails edc:access:revoke_all）。アカウントの状態・付与・パスワード・多要素認証は変えない。招待のリンクも
  #   残す（招待中の人が有効にできなくなるため）。利用者はログインし直し、AI の接続は同意し直す
  # - 監査証跡は人ごとに user.sessions_end（全体の区画。操作者はシステム、理由あり）。終わらせるものがなかった人には書かない
  #
  #   Identity::RevokeAll.call(RequestContext.system(global_read: true), reason:)   # => { users:, sessions:, grants:, links: }
  module RevokeAll
    TARGETS_SQL = <<~SQL.squish
      SELECT user_id FROM user_sessions WHERE ended_at IS NULL
      UNION SELECT user_id FROM oauth_grant_families WHERE revoked_at IS NULL
      UNION SELECT resource_owner_id FROM oauth_access_tokens WHERE revoked_at IS NULL
      UNION SELECT resource_owner_id FROM oauth_access_grants WHERE revoked_at IS NULL
      UNION SELECT user_id FROM one_time_tokens
             WHERE purpose = 'password_reset' AND used_at IS NULL AND superseded_at IS NULL AND expires_at > $1
    SQL

    module_function

    def call(ctx, reason:, now: Time.current)
      raise ServiceError.new(:PERMISSION_DENIED) unless ctx.actor.system?
      raise ServiceError.new(:REASON_REQUIRED) if reason.to_s.strip.empty?

      Db::Scope.write(ctx, studies: []) do |st|
        ids = st.connection.select_values(TARGETS_SQL, "Identity", [ now ]).map(&:to_i)
        done = User.lock.where(id: ids).order(:id).map { end_user!(_1, reason.strip, now) }
        Audit.flush!
        { users: done.size, sessions: done.sum { _1[:sessions_ended] }, grants: done.sum { _1[:grants_revoked] },
          links: done.sum { _1[:links_ended] } }
      end
    end

    def end_user!(user, reason, now)
      grants = OauthGrantFamily.active.where(user_id: user.id).count
      result = { sessions_ended: Sessions.end_all!(user, "admin", now:), grants_revoked: grants,
                 links_ended: OneTimeTokens.supersede!(user, purpose: "password_reset", now:) }
      OauthRevocation.revoke_all!(user, reason: "admin_revoked", now:)
      Audit.record(action: "user.sessions_end", study: :global, target: user, target_ref: user.login, new_value: result, reason:)
      result
    end
  end
end
