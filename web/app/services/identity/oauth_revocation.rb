# frozen_string_literal: true

module Identity
  # 状態の変化で OAuth の認可・トークンをすべて失効させる（DS-02 1 章の対策、11.4）。
  # 理由: password_changed（変更・再設定）/ mfa_reset / locked / disabled / admin_revoked（全員の接続を切る RevokeAll）。自動の失効のうち状態の変化によるものは
  # アクセスログ token_revoked に残さない（DS-02 13.2）。OAuth の本体（Doorkeeper）は MCP を作るときに入れる
  module OauthRevocation
    REASONS = %w[password_changed mfa_reset locked disabled admin_revoked].freeze

    FAMILIES_SQL = <<~SQL.squish
      UPDATE oauth_grant_families SET revoked_at = $2, revoke_reason = $3 WHERE user_id = $1 AND revoked_at IS NULL
    SQL
    TOKENS_SQL = "UPDATE oauth_access_tokens SET revoked_at = $2 WHERE resource_owner_id = $1 AND revoked_at IS NULL"
    GRANTS_SQL = "UPDATE oauth_access_grants SET revoked_at = $2 WHERE resource_owner_id = $1 AND revoked_at IS NULL"

    module_function

    def revoke_all!(user, reason:, now: Time.current)
      raise ArgumentError, "知らない理由です: #{reason}" unless REASONS.include?(reason)

      conn = ApplicationRecord.lease_connection
      conn.exec_update(FAMILIES_SQL, "OauthRevocation", [ user.id, now, reason ])
      conn.exec_update(TOKENS_SQL, "OauthRevocation", [ user.id, now ])
      conn.exec_update(GRANTS_SQL, "OauthRevocation", [ user.id, now ])
      nil
    end
  end
end
