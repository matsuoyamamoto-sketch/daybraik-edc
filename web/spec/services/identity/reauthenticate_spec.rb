# frozen_string_literal: true

require "rails_helper"

# 電子署名の再認証（DS-02 8 章、Part 11 §11.200(a)(1)）
RSpec.describe Identity::Reauthenticate do
  let(:user) { create_user! }
  let(:other) { create_user! }

  def session_of(token) = UserSession.find_by(token_digest: UserSession.digest(token))
  # signature_reauths は本人の行だけが見える（RLS）
  def reauth_row(id) = Db::Scope.read(web_ctx(user), studies: []) { SignatureReauth.find(id) }
  def reauth(session, login: nil, password: EdcFactory::PASSWORD) = described_class.call(web_ctx(user), session:, login:, password:)

  it "セッションで最初はログイン ID とパスワード、2 回目以降はパスワードだけ", urs: %w[URS-ESG-003 URS-ESG-004] do
    session = session_of(start_session!(user))
    expect(reauth(session, login: nil).code).to eq(:REAUTH_REQUIRED) # 最初は ID が要る

    first = reauth(session, login: user.login.upcase)
    expect(first).to be_success
    expect(reauth_row(first.value)).to have_attributes(kind: "id_password", user_id: user.id, consumed_at: nil)
    expect(session.reload.signature_auth_at).to be_present

    second = reauth(session)
    expect(reauth_row(second.value).kind).to eq("password")
  end

  it "他人のログイン ID では署名させない（失敗に数える）", urs: "URS-ESG-004" do
    session = session_of(start_session!(user))
    result = reauth(session, login: other.login)
    expect(result.code).to eq(:REAUTH_REQUIRED)
    expect(user.reload.failed_attempts).to eq(1)
    expect(access_logs.find { _1.event == "reauth_failure" }.filters).to eq("purpose" => "signature")
  end

  it "セッションが変わったら、また ID から", urs: "URS-ESG-003" do
    reauth(session_of(start_session!(user)), login: user.login)
    fresh = session_of(start_session!(user))
    expect(reauth(fresh).code).to eq(:REAUTH_REQUIRED)
    expect(reauth(fresh, login: user.login)).to be_success
  end

  it "5 回の失敗でロックし、セッションも終わる", urs: "URS-SEC-004" do
    session = session_of(start_session!(user))
    4.times { reauth(session, login: user.login, password: "Wrong-Pass-123") }
    result = reauth(session, login: user.login, password: "Wrong-Pass-123")
    expect(result.details).to eq(locked: true)
    expect(session.reload.end_reason).to eq("locked")
    expect(reauth(session, login: user.login).code).to eq(:REAUTH_REQUIRED)
  end

  it "成功は失敗の回数を 0 に戻す" do
    session = session_of(start_session!(user))
    reauth(session, login: user.login, password: "Wrong-Pass-123")
    reauth(session, login: user.login)
    expect(user.reload.failed_attempts).to eq(0)
  end
end
