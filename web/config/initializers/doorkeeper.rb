# frozen_string_literal: true

# OAuth 2.1 の認可サーバ（DS-02 11 章）。Claude Code 用の事前登録の公開クライアントだけ（DCR なし）。
#
# - 認可コード（PKCE S256 必須）とリフレッシュトークンだけ。トークンはハッシュで保存し、平文は発行時に 1 回だけ返す
# - resource（RFC 8707）は独自の属性として認可コード → トークン → 回転後のトークンへ引き継ぐ（Oauth::* のコントローラで照合）
# - 認可の単位（oauth_grant_families）・回転・再利用の検出・7 日と 24 時間の期限は Identity::OauthGrants と Oauth::TokensController
# - 同意は毎回求める（公開クライアントは Doorkeeper の既定でも記憶しない）
policy = JSON.parse(Rails.root.join("config/mcp/policy.json").read(encoding: "UTF-8"))
scopes = policy.fetch("tools").values.map { _1.fetch("scope") }.uniq.sort
oauth = Rails.application.config_for(:mcp).fetch(:oauth)

Doorkeeper.configure do
  orm :active_record

  # 画面（同意）は EDC の ApplicationController の上に作る（ログイン・パスワードの期限・CSRF）。トークンは API の基底
  base_controller "ApplicationController"
  base_metal_controller "ActionController::API"

  application_class "OauthApplication"
  access_grant_class "OauthAccessGrant"
  access_token_class "OauthAccessToken"

  # ログイン中の利用者（Oauth::AuthorizationsController が先にセッションを確かめて Current.actor に入れる）
  resource_owner_authenticator { Current.actor }
  # クライアントの管理の画面は使わない（登録は edc:oauth:register_client）
  admin_authenticator { head :forbidden }

  grant_flows %w[authorization_code]
  use_refresh_token
  force_pkce
  pkce_code_challenge_methods %w[S256]
  hash_token_secrets
  authorization_code_expires_in oauth.fetch(:code_seconds).seconds
  access_token_expires_in oauth.fetch(:access_token_minutes).minutes

  default_scopes(*scopes)
  enforce_configured_scopes
  custom_access_token_attributes %i[resource]

  # http はループバック（localhost・127.0.0.1）だけ（RFC 8252。DB の oa_redirect と同じ）
  force_ssl_in_redirect_uri { |uri| !%w[localhost 127.0.0.1].include?(uri.host) }

  # PKCE なし・スコープ不正などは、登録済みのリダイレクト先に error と state を付けて戻す。
  # 未登録のクライアント・リダイレクト URI の不一致は、Doorkeeper がリダイレクトせずにエラー画面を出す
  handle_auth_errors :redirect

  allow_token_introspection false
  realm "EDC"
end

# 認可の要求だけ、localhost の戻り先のポートを問わない（OauthApplication#accepts_loopback?）。
# トークンの要求の redirect_uri は、Doorkeeper のまま、認可の要求と同じもの（ポートも）だけ
Doorkeeper::OAuth::PreAuthorization.prepend(Module.new do
  private

  def validate_redirect_uri = super || (redirect_uri.present? && client.application.accepts_loopback?(redirect_uri))
end)
