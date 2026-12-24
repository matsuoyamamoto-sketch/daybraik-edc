# frozen_string_literal: true

# OAuth・MCP（DS-02 11 章、DS-08）のテストの準備
module McpHelpers
  REGISTERED_URI = "http://localhost/callback" # config/mcp.yml と同じ（ポートは問わない）
  REDIRECT_URI = "http://localhost:53682/callback"

  # Claude Code のクライアント（公開クライアント。シークレットなし）
  def oauth_app!
    @oauth_app ||= OauthApplication.find_by(uid: "claude-code-test") ||
                   OauthApplication.create!(uid: "claude-code-test", name: "Claude Code", redirect_uri: REGISTERED_URI,
                                            scopes: Mcp::Policy.scopes.join(" "), confidential: false)
  end

  # 同意を経ずにアクセストークンを作る（新しい認可の単位を作る。平文のトークンを返す）
  def issue_mcp_token!(user, scopes: "edc.read edc.build", resource: Mcp::Settings.resource, expires_in: 900)
    Current.oauth_family = :new
    token = OauthAccessToken.create!(resource_owner_id: user.id, application_id: oauth_app!.id, scopes:, expires_in:,
                                     resource:)
    token.plaintext_token
  ensure
    Current.reset
  end

  # JSON-RPC（Streamable HTTP。ステートレスなので要求ごとに独立）。[状態, 応答の JSON]
  def mcp_rpc(token, method, params = nil, headers: {})
    body = { jsonrpc: "2.0", id: (@mcp_rpc_id = (@mcp_rpc_id || 0) + 1), method: }
    body[:params] = params if params
    auth = token ? { "Authorization" => "Bearer #{token}" } : {}
    post "/mcp", params: JSON.generate(body),
                 headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json, text/event-stream",
                            "MCP-Protocol-Version" => "2025-06-18", "User-Agent" => "claude-code/rspec", **auth, **headers }
    [ response.status, (JSON.parse(response.body) if response.body.present?) ]
  end

  # tools/call の結果（result）。JSON-RPC のエラーなら応答全体
  def mcp_call(token, name, args = {})
    _, data = mcp_rpc(token, "tools/call", { name:, arguments: args })
    data["result"] || data
  end

  def mcp_tools(token) = mcp_rpc(token, "tools/list").last.dig("result", "tools").map { _1["name"] }.sort

  def error_code(result) = result.dig("structuredContent", "error", "code")
end

RSpec.configure do |config|
  config.include McpHelpers, type: :request
end
