# frozen_string_literal: true

module Mcp
  # 照合済みのトークン（Mcp::TokenVerifier が作る。ハンドラは server_context.auth_info で受け取る）
  class AccessToken < MCP::Server::OAuth::AccessToken
    def user_id = claims.fetch("user_id")
  end
end
