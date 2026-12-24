# frozen_string_literal: true

# 要求の文脈（DS-01 2 章）。要求ごとにリセットされる。
# 業務の処理には、ここから作る不変の RequestContext を渡す（Current を直接読まない）。
class Current < ActiveSupport::CurrentAttributes
  attribute :request_id, :actor, :user_session, :client_ip, :user_agent
  # テスト用の役（Access::TestRole::State。DS-01 5.7）。ログインの確認のあとに Authentication が入れる
  attribute :test_role
  # 権限の判定の結果（要求の中でだけ覚える。DS-01 5.3）
  attribute :policy_cache
  # OAuth のトークンの発行（Oauth::TokensController → Identity::OauthGrants）。
  # oauth_family: リフレッシュなら元の family、認可コードの交換なら :new。oauth_new_family: 交換で作った family
  attribute :oauth_family, :oauth_new_family
  # MCP の呼び出し（Mcp::Endpoint）: 試験ごとの権限（tools/list と tools/call で 1 回だけ引く）
  attribute :mcp_permissions
end
