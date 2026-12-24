# frozen_string_literal: true

module Mcp
  # /mcp での Bearer トークンの照合（DS-02 11.6、DS-08 3 章）。SDK の token_verifier
  #
  # 1. トークンのハッシュで oauth_access_tokens を引き、失効・期限切れでないこと、resource がこの MCP の URL であること
  # 2. 認可（family）が失効・7 日・24 時間を過ぎていないこと（過ぎていれば失効させる）
  # 3. 利用者が active でロック中でないこと（パスワードの期限切れでもアクセストークンは 15 分まで使える）
  # 4. トークンと利用者の last_used_at を更新する（1 時間に 1 回まで）
  #
  # 無効なら InvalidTokenError（SDK が 401 と WWW-Authenticate: Bearer resource_metadata=… を返す）。
  # 文面は WWW-Authenticate に出るため、理由の詳細・秘密を含めない
  class TokenVerifier
    def verify(raw)
      token = OauthAccessToken.by_token(raw.to_s)
      raise invalid if token.nil? || token.revoked? || token.expired? || token.resource != Settings.resource

      now = Time.current
      raise invalid if Identity::OauthGrants.expire_if_due!(token.family, now:)

      user = User.find_by(id: token.resource_owner_id)
      raise invalid unless user && user.status == "active" && user.locked_at.nil?

      touch!(token, user, now)
      AccessToken.new(token: raw, client_id: token.application.uid, scopes: token.scope_list,
                      expires_at: token.expires_at.to_i, subject: user.login, issuer: Settings.issuer,
                      resource: token.resource, claims: { "user_id" => user.id, "token_id" => token.id })
    end

    private

    def invalid = MCP::Server::OAuth::InvalidTokenError.new("トークンが無効です")

    def touch!(token, user, now)
      cutoff = now - Settings.last_used_interval
      OauthAccessToken.where(id: token.id).where("last_used_at IS NULL OR last_used_at < ?", cutoff).update_all(last_used_at: now)
      User.where(id: user.id).where("last_used_at IS NULL OR last_used_at < ?", cutoff).update_all(last_used_at: now)
    end
  end
end
