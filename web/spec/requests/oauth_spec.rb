# frozen_string_literal: true

require "rails_helper"

# OAuth 2.1（DS-02 11 章。Doorkeeper）: Claude Code の接続。Python 試作（mcp/prototype/test_prototype.py）の確かめを移したもの
RSpec.describe "OAuth（Claude Code の接続）", type: :request do
  let!(:study) { create_study! }
  let(:user) { builder!(study) }
  let!(:secret) { enroll_totp!(user) }
  let!(:client_app) { oauth_app! }
  let(:verifier) { SecureRandom.urlsafe_base64(48) }
  let(:challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false) }

  before { https! }

  def authorize_params(**over)
    { response_type: "code", client_id: client_app.uid, redirect_uri: McpHelpers::REDIRECT_URI, scope: "edc.read edc.build edc.admin",
      state: "st-123", code_challenge: challenge, code_challenge_method: "S256", resource: Mcp::Settings.resource }.merge(over).compact
  end

  def query(location = response.location) = Rack::Utils.parse_query(URI(location).query)

  def sign_in
    post login_path, params: { login: user.login, password: EdcFactory::PASSWORD }
    post login_otp_path, params: { code: ROTP::TOTP.new(secret).now }
  end

  # 同意の画面（React）のフォーム（許可 = POST、拒否 = DELETE）の hidden の値。画面は通常のフォームでそのまま送る
  def consent_form(deny: false)
    expect(inertia.component).to eq("Oauth/Consent")
    form = inertia.props[deny ? :deny : :approve]
    expect(form).to include("action" => oauth_authorization_path, "method" => deny ? "delete" : "post")
    form[:fields].to_h.merge(deny ? { "_method" => "delete" } : {})
  end

  def approve! = post(oauth_authorization_path, params: consent_form)

  # ログイン → 同意 → コード。[コード, リダイレクトの問い合わせ]
  def obtain_code!
    get oauth_authorization_path(authorize_params)
    if response.redirect? # ログインがまだなら（2 回目からはセッションがある）
      sign_in
      follow_redirect!
    end
    approve!
    q = query
    [ q["code"], q ]
  end

  def exchange!(code, code_verifier: verifier, **over)
    post oauth_token_path, params: { grant_type: "authorization_code", code:, redirect_uri: McpHelpers::REDIRECT_URI,
                                     client_id: client_app.uid, code_verifier:, resource: Mcp::Settings.resource }.merge(over).compact
    response.parsed_body
  end

  def refresh!(refresh_token)
    post oauth_token_path, params: { grant_type: "refresh_token", refresh_token:, client_id: client_app.uid }
    response.parsed_body
  end

  it "ログイン → 同意（ロールで使える範囲だけ）→ code・state・iss → トークン → /mcp", urs: "URS-MCP-001" do
    get oauth_authorization_path(authorize_params)
    expect(response).to redirect_to(login_path) # 要求は正しいがログインしていない

    sign_in
    expect(response.location).to start_with("https://www.example.com/oauth/authorize?")
    expect(query).to eq(authorize_params.transform_keys(&:to_s)) # ログインの後に同じ要求へ戻る
    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(response.headers["X-Frame-Options"]).to eq("DENY")
    expect(response.headers["Content-Security-Policy"]).to include("frame-ancestors 'none'", "form-action 'self' http://localhost:*")
    # 画面の部品（Mantine）は style を使うため style だけ inline を許す。スクリプトは自分のオリジンだけ
    expect(response.headers["Content-Security-Policy"]).to include("default-src 'self'", "style-src 'self' 'unsafe-inline'")
    expect(response.headers["Content-Security-Policy"]).not_to match(/script-src[^;]*unsafe/)
    expect(inertia.component).to eq("Oauth/Consent")
    expect(inertia.props).to include("client" => "Claude Code", "env_label" => Identity::Settings.env_label)
    expect(inertia.props[:scopes].map { _1["scope"] }).to eq(%w[edc.read edc.build])
    expect(inertia.props[:not_granted]).to eq(%w[edc.admin]) # DM のロールでは使えない範囲

    approve!
    expect(response.location).to start_with(McpHelpers::REDIRECT_URI)
    q = query
    expect(q).to include("state" => "st-123", "iss" => "https://www.example.com")
    expect(q["code"]).to be_present
    expect(access_logs.map(&:event)).to include("oauth_authorized")

    tokens = exchange!(q["code"])
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(tokens).to include("token_type" => "Bearer", "expires_in" => 900, "scope" => "edc.read edc.build")
    expect(tokens["refresh_token"]).to be_present
    expect(sent_mails.map { _1[:subject] }).to include(I18n.t("identity_mailer.oauth_connected.subject"))

    status, data = mcp_rpc(tokens["access_token"], "tools/call", { name: "whoami", arguments: {} })
    expect(status).to eq(200)
    expect(data.dig("result", "structuredContent", "scopes")).to eq(%w[edc.build edc.read])
  end

  describe "要求の確かめ（ログインより前）" do
    it "PKCE なし・plain・不明なスコープ・resource の違いは、登録済みのリダイレクト先へ error・state・iss で戻す" do
      { { code_challenge: nil, code_challenge_method: nil } => "invalid_request",
        { code_challenge_method: "plain", code_challenge: verifier } => "invalid_code_challenge_method", # Doorkeeper の名前
        { scope: "edc.read edc.everything" } => "invalid_scope",
        { resource: "https://other.example/mcp" } => "invalid_target" }.each do |over, error|
        get oauth_authorization_path(authorize_params(**over))
        expect(response.location).to start_with(McpHelpers::REDIRECT_URI), over.inspect
        expect(query).to include("error" => error, "state" => "st-123", "iss" => "https://www.example.com")
      end
    end

    it "未登録のクライアント・違うリダイレクト URI は、リダイレクトせずエラーの画面" do
      get oauth_authorization_path(authorize_params(client_id: "no-such-client"))
      expect(response).not_to be_redirect
      expect(inertia.component).to eq("Auth/Message")
      expect(inertia.props).to include("title" => I18n.t("oauth.error.title"), "code" => "invalid_client")
      [ "http://localhost:9999/evil", "http://127.0.0.1:53682/callback", "https://localhost:53682/callback", "http://localhost:0/callback",
        "http://localhost:65536/callback", "http://localhost:53682/callback?x=1", "http://localhost:53682/callback#x",
        "http://localhost:53682/callback/", "http://a@localhost:53682/callback", "http://localhost.evil.example:53682/callback",
        "http://localhost:53682@evil.example/callback", "http://evil.example/callback", "http://localhost:53682/callback\nx" ].each do |uri|
        get oauth_authorization_path(authorize_params(redirect_uri: uri))
        expect(response).not_to be_redirect, uri
        expect(inertia.props).to include("code" => "invalid_redirect_uri"), uri
      end
    end

    it "localhost のほかの戻り先を登録したクライアントでは、ポートを問わない扱いにしない" do
      setup_scope([]) { client_app.update!(redirect_uri: "https://app.example/callback") }
      get oauth_authorization_path(authorize_params)
      expect(response).not_to be_redirect
    end

    it "localhost の戻り先は、どのポートでも受ける。トークンの要求は、認可の要求と同じポートだけ", urs: "URS-MCP-001" do
      other = "http://localhost:49731/callback"
      get oauth_authorization_path(authorize_params(redirect_uri: other))
      sign_in
      follow_redirect!
      approve!
      expect(response.location).to start_with("#{other}?")
      expect(exchange!(query["code"], redirect_uri: other)["access_token"]).to be_present

      get oauth_authorization_path(authorize_params(redirect_uri: other))
      approve!
      expect(exchange!(query["code"])["error"]).to eq("invalid_grant") # 53682 で交換しようとした
    end

    it "要求した範囲がどれもロールで使えなければ access_denied で戻す（whoami の edc.read は誰でも使える）" do
      setup_scope([ study.id ]) { RoleAssignment.where(user_id: user.id).to_a }.each { revoke!(_1) }
      get oauth_authorization_path(authorize_params(scope: "edc.build"))
      sign_in
      follow_redirect!
      expect(query).to include("error" => "access_denied", "state" => "st-123")
    end

    it "拒否は access_denied（アクセスログ oauth_denied）" do
      get oauth_authorization_path(authorize_params)
      sign_in
      follow_redirect!
      post oauth_authorization_path, params: consent_form(deny: true)
      expect(query).to include("error" => "access_denied", "state" => "st-123", "iss" => "https://www.example.com")
      expect(access_logs.map(&:event)).to include("oauth_denied")
    end

    it "戻り先の記録がなければ、ログインの後は試験の一覧" do
      sign_in
      expect(response).to redirect_to(root_path)
    end
  end

  describe "トークンの窓口" do
    it "code_verifier の誤り・なしは失敗し、失敗したコードはもう使えない" do
      code, = obtain_code!
      expect(exchange!(code, code_verifier: "x" * 43)["error"]).to eq("invalid_grant")
      expect(exchange!(code)["error"]).to eq("invalid_grant")

      code2, = obtain_code!
      expect(exchange!(code2, code_verifier: nil)["error"]).to eq("invalid_request")
    end

    it "resource が違えば invalid_target" do
      code, = obtain_code!
      expect(exchange!(code, resource: "https://other.example/mcp")["error"]).to eq("invalid_target")
    end

    it "コードの再利用: そのコードの認可を失効させ、本人と管理者に知らせる（code_reuse）", urs: "URS-MCP-001" do
      admin = create_admin!
      code, = obtain_code!
      tokens = exchange!(code)
      sent_mails
      ActionMailer::Base.deliveries.clear
      expect(exchange!(code)["error"]).to eq("invalid_grant")
      family = OauthAccessToken.by_token(tokens["access_token"]).family
      expect(family.reload.revoke_reason).to eq("code_reuse")
      expect(access_logs.map(&:event)).to include("token_reuse_detected")
      expect(sent_mails.map { _1[:to] }).to include(user.email, admin.email)
    end

    it "リフレッシュで回転する。回転の前のリフレッシュトークンの再利用は認可ごと失効（refresh_reuse）" do
      code, = obtain_code!
      first = exchange!(code)
      second = refresh!(first["refresh_token"])
      expect(response).to have_http_status(:ok)
      expect(second["refresh_token"]).not_to eq(first["refresh_token"])
      family = OauthAccessToken.by_token(second["access_token"]).family
      expect(OauthAccessToken.by_token(first["access_token"]).family_id).to eq(family.id) # 同じ認可のまま

      expect(refresh!(first["refresh_token"])["error"]).to eq("invalid_grant")
      expect(family.reload.revoke_reason).to eq("refresh_reuse")
      expect(refresh!(second["refresh_token"])["error"]).to eq("invalid_grant")
    end

    it "最初の認可から 7 日・最後の発行から 24 時間を過ぎたリフレッシュは invalid_grant（expired / idle）" do
      code, = obtain_code!
      tokens = exchange!(code)
      family = OauthAccessToken.by_token(tokens["access_token"]).family
      travel 25.hours do
        expect(refresh!(tokens["refresh_token"])["error"]).to eq("invalid_grant")
      end
      expect(family.reload.revoke_reason).to eq("idle")
    end

    it "パスワードの期限切れ・ロック中の利用者はリフレッシュできない" do
      code, = obtain_code!
      tokens = exchange!(code)
      setup_scope([]) { User.find(user.id).update!(locked_at: Time.current, lock_reason: "failed_attempts") }
      expect(refresh!(tokens["refresh_token"])).to include("error" => "invalid_grant")
    end

    it "同じクライアントで接続し直すと、前の認可は superseded で失効する" do
      first = exchange!(obtain_code!.first)
      second = exchange!(obtain_code!.first)
      expect(OauthAccessToken.by_token(first["access_token"]).family.revoke_reason).to eq("superseded")
      expect(OauthAccessToken.by_token(second["access_token"]).family.revoked_at).to be_nil
    end

    it "/oauth/revoke で認可ごと失効する（user_revoked）" do
      tokens = exchange!(obtain_code!.first)
      post oauth_revoke_path, params: { token: tokens["refresh_token"], client_id: client_app.uid }
      expect(response).to have_http_status(:ok)
      family = OauthAccessToken.by_token(tokens["access_token"]).family
      expect(family.revoke_reason).to eq("user_revoked")
      expect(mcp_rpc(tokens["access_token"], "tools/list").first).to eq(401)
    end
  end

  describe "接続中のアプリ" do
    it "本人が一覧で見て失効させる。管理者は理由を付けて失効させ、監査証跡に残る", urs: "URS-MCP-001" do
      tokens = exchange!(obtain_code!.first)
      family = OauthAccessToken.by_token(tokens["access_token"]).family
      get connections_path
      expect(inertia.props[:grants].map { [ _1["client"], _1["scopes"] ] }).to eq([ [ "Claude Code", "edc.read edc.build" ] ])
      post revoke_connection_path(family.id)
      expect(response).to redirect_to(connections_path)
      expect(family.reload.revoke_reason).to eq("user_revoked")
      expect(access_logs.map(&:event)).to include("token_revoked")

      second = issue_mcp_token!(user)
      family2 = OauthAccessToken.by_token(second).family
      admin = create_admin!
      enroll_totp!(admin)
      cookies[Identity::Settings.session_cookie] = start_session!(admin)
      post admin_user_operation_path(user, "revoke_oauth"), params: { family: family2.id, reason: "端末の紛失の連絡" }
      expect(response).to redirect_to(admin_user_path(user))
      expect(family2.reload.revoke_reason).to eq("admin_revoked")
      event = audit_events(Study::GLOBAL_ID).find { _1.action == "oauth_grant.revoke" }
      expect(event).to have_attributes(reason: "端末の紛失の連絡")
    end
  end
end
