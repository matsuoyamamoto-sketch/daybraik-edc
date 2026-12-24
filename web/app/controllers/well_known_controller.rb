# frozen_string_literal: true

# OAuth のメタデータ（DS-02 11.1）。Claude Code は保護リソースのメタデータ（RFC 9728）を先に見て、なければ
# 認可サーバのメタデータ（RFC 8414）を見る（MCP 設計書 10 章）。どちらもログインなしで返す
class WellKnownController < ActionController::API
  # RFC 8414。動的クライアント登録（DCR）はしないため registration_endpoint を載せない
  def authorization_server
    issuer = Mcp::Settings.issuer
    render json: {
      issuer:,
      authorization_endpoint: "#{issuer}/oauth/authorize",
      token_endpoint: "#{issuer}/oauth/token",
      revocation_endpoint: "#{issuer}/oauth/revoke",
      response_types_supported: %w[code],
      response_modes_supported: %w[query],
      grant_types_supported: %w[authorization_code refresh_token],
      code_challenge_methods_supported: %w[S256],
      token_endpoint_auth_methods_supported: %w[none],
      revocation_endpoint_auth_methods_supported: %w[none],
      scopes_supported: Mcp::Policy.scopes,
      authorization_response_iss_parameter_supported: true
    }
  end

  # RFC 9728（/.well-known/oauth-protected-resource と /mcp 付きの両方）
  def protected_resource
    response.headers["Cache-Control"] = "public, max-age=3600"
    render json: Mcp::Endpoint.metadata.to_json
  end
end
