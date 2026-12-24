# frozen_string_literal: true

require "rails_helper"

# 画面のログインの流れ（DS-02 6 章、7 章）と、試験の一覧の RLS（DS-01 4.3）
RSpec.describe "ログインの画面", type: :request do
  let(:user) { create_user! }
  let!(:secret) { enroll_totp!(user) }
  let!(:mine) { create_study! }
  let!(:others) { create_study! }

  before do
    https! # セッションの Cookie は Secure（__Host-）
    grant!(user, create_role!(mine, code: "CRC", permissions: %w[study.read]))
  end

  def session_cookie = cookies[Identity::Settings.session_cookie]

  def sign_in
    post login_path, params: { login: user.login, password: EdcFactory::PASSWORD }
    post login_otp_path, params: { code: ROTP::TOTP.new(secret).now }
  end

  it "ログインしていなければログイン画面へ" do
    get root_path
    expect(response).to redirect_to(login_path)
  end

  it "ID とパスワード → 確認コード → 試験の一覧（付与のある試験だけ）", urs: %w[URS-SEC-003 URS-SEC-006] do
    post login_path, params: { login: user.login, password: EdcFactory::PASSWORD }
    expect(response).to redirect_to(login_otp_path)
    expect(session_cookie).to be_blank

    post login_otp_path, params: { code: ROTP::TOTP.new(secret).now }
    expect(response).to redirect_to(root_path)
    set_cookie = Array(response.headers["set-cookie"]).join("\n")
    line = set_cookie.lines.find { _1.start_with?("__Host-edc_session=") }
    attrs = line.split(";").map { _1.strip.downcase }
    expect(attrs).to include("path=/", "secure", "httponly", "samesite=lax")
    expect(attrs.grep(/\Adomain=/)).to be_empty # __Host- は Domain を付けない

    get root_path
    expect(response).to have_http_status(:ok)
    expect(inertia.props[:studies].map { _1["oid"] }).to eq([ mine.oid ]) # 付与のない試験は出ない
  end

  it "要求ごとに req_ ＋ ULID を採番し、送られてきた X-Request-Id は使わない", urs: "URS-AUD-002" do
    get login_path, headers: { "X-Request-Id" => "req_FAKEFAKEFAKEFAKEFAKEFAKE00" }
    rid = response.headers["X-Request-Id"]
    expect(rid).to match(/\Areq_[0-9A-Z]{26}\z/)
    expect(rid).not_to eq("req_FAKEFAKEFAKEFAKEFAKEFAKE00")
  end

  it "パスワード違いは同じ文言で 422" do
    post login_path, params: { login: user.login, password: "wrong-password-1" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(inertia.component).to eq("Sessions/New")
    expect(inertia.flash[:alert]).to eq(I18n.t("identity.invalid_credentials"))
  end

  it "確認コードを経ずに一覧は見られない" do
    post login_path, params: { login: user.login, password: EdcFactory::PASSWORD }
    get root_path
    expect(response).to redirect_to(login_path)
  end

  it "ログアウトするとセッションが終わり、前の Cookie では入れない" do
    sign_in
    old = session_cookie
    delete logout_path
    expect(response).to redirect_to(login_path(reason: "logout"))
    cookies[Identity::Settings.session_cookie] = old
    get root_path
    expect(response).to redirect_to(login_path(reason: "logout"))
  end

  it "30 分操作がなければ、理由をログイン画面に出す", urs: "URS-SEC-005" do
    sign_in
    travel 31.minutes do
      get root_path
      expect(response).to redirect_to(login_path(reason: "idle_timeout"))
      follow_redirect!
      expect(inertia.props[:ended_message]).to eq(I18n.t("identity.ended.idle_timeout"))
      expect(response.body).to include('"clearHistory":true') # 履歴の暗号化の鍵を捨てる（戻るボタンで前の画面の値を読ませない）
      # 画面の部品（Mantine）は style を使うため style だけ inline を許す。スクリプトは自分のオリジンだけ。枠に入れさせない
      csp = response.headers["Content-Security-Policy"]
      expect(csp).to include("default-src 'self'", "style-src 'self' 'unsafe-inline'", "frame-ancestors 'none'")
      expect(csp).not_to match(/script-src[^;]*unsafe/)
    end
  end
end
