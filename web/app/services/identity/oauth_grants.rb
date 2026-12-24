# frozen_string_literal: true

module Identity
  # OAuth の認可の単位（family）の処理（DS-02 11.3〜11.5、11.7）
  #
  # - 認可コードの交換: 新しい family を作る。同じ利用者・クライアントの有効な family は superseded で失効させる
  # - リフレッシュ: 元の family のまま（7 日は延びない）。最後の発行の日時（24 時間の判定）を更新する
  # - 再利用: 失効済みのリフレッシュトークン・使用済みの認可コードが使われたら、その family を失効させる（漏えいの疑い）
  # - 期限切れ（7 日・24 時間）: 照合のとき（TokensController・TokenVerifier）と日次ジョブで失効させる
  #
  # oauth_* の表は試験に属さず（RLS なし）、トリガもないため Db::Scope の外でも書ける。アクセスログ・監査証跡・メールは
  # 呼ぶ側が Db::Scope.write の中で書く（Oauth::TokensController#record_outcome など）
  module OauthGrants
    class Error < StandardError; end

    module_function

    # Doorkeeper がトークンを作るとき（OauthAccessToken の before_validation）。
    # Current.oauth_family: リフレッシュなら元の family、認可コードの交換なら :new（TokensController が入れる）
    def family_for_new_token!(token)
      case (family = Current.oauth_family)
      when OauthGrantFamily
        unless family.user_id == token.resource_owner_id && family.application_id == token.application_id
          raise Error, "リフレッシュトークンと family の利用者・クライアントが違います"
        end

        family.update_columns(last_refreshed_at: Time.current)
        family
      when :new
        Current.oauth_new_family = start!(user_id: token.resource_owner_id, application_id: token.application_id,
                                          scopes: token.scopes.to_s)
      else
        raise Error, "OAuth のトークンは Oauth::TokensController の中でだけ作れます"
      end
    end

    # 新しい認可（同意からの最初のトークン）。前の有効な認可は superseded で失効させる（有効なものは 1 つ。DS-02 11.4）
    def start!(user_id:, application_id:, scopes:, now: Time.current)
      superseded = OauthGrantFamily.active.where(user_id:, application_id:).lock.to_a.select { revoke!(_1, "superseded", now:) }
      family = OauthGrantFamily.create!(user_id:, application_id:, scopes:, created_at: now,
                                        expires_at: now + Mcp::Settings.grant_lifetime, last_refreshed_at: now)
      family.superseded_ids = superseded.map(&:id)
      family
    end

    # family とそのトークンを失効させる。すでに失効していれば何もしない（false）
    def revoke!(family, reason, now: Time.current)
      raise ArgumentError, "知らない理由です: #{reason}" unless OauthGrantFamily::REVOKE_REASONS.include?(reason)

      updated = OauthGrantFamily.where(id: family.id, revoked_at: nil).update_all(revoked_at: now, revoke_reason: reason)
      return false if updated.zero?

      OauthAccessToken.where(family_id: family.id, revoked_at: nil).update_all(revoked_at: now)
      family.assign_attributes(revoked_at: now, revoke_reason: reason)
      true
    end

    # 使用済みの認可コードが再び使われた: そのコードから発行したトークンの family を失効させる（DS-02 11.3）。
    # コードの交換はコードの有効期間（60 秒）の中でしか起きないため、その間に同じ利用者・クライアントで作られた family を対象にする
    def revoke_from_code!(grant, now: Time.current)
      window = grant.created_at..(grant.created_at + grant.expires_in.seconds)
      OauthGrantFamily.active.where(user_id: grant.resource_owner_id, application_id: grant.application_id, created_at: window)
                      .lock.to_a.select { revoke!(_1, "code_reuse", now:) }
    end

    # 使えなくなった family（7 日・24 時間）を失効させる。使えれば nil、使えなければ理由（:revoked / expired / idle）
    def expire_if_due!(family, now: Time.current)
      reason = family.unusable_reason(now)
      revoke!(family, reason, now:) if reason.is_a?(String)
      reason
    end

    # 日次ジョブ（DS-02 10 章 OAuth の期限切れ）。失効させた数
    def expire_all!(now: Time.current)
      idle_cutoff = now - Mcp::Settings.grant_idle
      OauthGrantFamily.active.where("expires_at <= ? OR last_refreshed_at <= ?", now, idle_cutoff).lock.to_a
                      .count { revoke!(_1, now >= _1.expires_at ? "expired" : "idle", now:) }
    end

    # 本人が「接続中のアプリ」の画面で失効させる（DS-02 11.7）。アクセスログ token_revoked（user_revoked）。
    # 管理者の失効は Identity::Admin::RevokeOauthGrant（監査証跡 oauth_grant.revoke）
    def revoke_own!(ctx, family_id, now: Time.current)
      Db::Scope.write(ctx, studies: []) do
        family = OauthGrantFamily.lock.find_by(id: family_id.to_s, user_id: ctx.actor.id)
        next false unless family && revoke!(family, "user_revoked", now:)

        AccessLog.write(ctx, event: "token_revoked", filters: { reason: "user_revoked", grant: family.id })
        true
      end
    end

    # 有効な認可の一覧（「接続中のアプリ」。DS-02 11.7）
    def active_for(user, now: Time.current)
      OauthGrantFamily.active.where(user_id: user.id).includes(:application).order(:created_at).to_a
                      .reject { _1.unusable_reason(now) }
    end
  end
end
