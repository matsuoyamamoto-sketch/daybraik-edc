# frozen_string_literal: true

require "rails_helper"

# 復旧コード（DS-02 5.1・5.2、決定 3）
RSpec.describe Identity::RecoveryCodes do
  let(:user) { create_user! }
  let!(:secret) { enroll_totp!(user) }
  let(:credential) { MfaCredential.usable.find_by(user_id: user.id) }

  def generate = Db::Scope.write(anon_ctx, studies: []) { described_class.generate!(user, credential) }

  def login_with(code)
    pending = Identity::PasswordStep.call(anon_ctx, login: user.login, password: EdcFactory::PASSWORD).value
    Identity::OtpStep.call(anon_ctx, pending:, code:)
  end

  it "10 個・各 10 文字（紛らわしい文字を除く）を作り、DB には HMAC-SHA256 だけを保存する", urs: "URS-SEC-003" do
    codes = generate
    expect(codes.size).to eq(10)
    expect(codes).to all(match(/\A[2-9A-HJKMNP-Z]{5}-[2-9A-HJKMNP-Z]{5}\z/))
    expect(codes.uniq.size).to eq(10)
    stored = MfaRecoveryCode.where(user_id: user.id).pluck(:code_hmac)
    expect(stored).to all(match(/\A\h{64}\z/))
    expect(stored).not_to include(*codes.map { _1.delete("-") })
  end

  it "TOTP の代わりに 1 回だけ使え、使ったらアクセスログと本人へのメール", urs: "URS-SEC-003" do
    codes = generate
    result = login_with(codes.first.downcase.delete("-")) # 小文字・区切りなしでも受け付ける
    expect(result).to be_success
    expect(result.details).to eq(recovery_remaining: 9)
    expect(access_logs.map(&:event)).to include("recovery_code_used", "login_success")
    expect(sent_mails).to contain_exactly(include(to: user.email, subject: "[EDC] 復旧コードが使われました"))

    again = login_with(codes.first)
    expect(again.code).to eq(:UNAUTHENTICATED)
    expect(user.reload.failed_attempts).to eq(1)
  end

  it "作り直すと前のコードはすべて使えない（今のパスワードで本人を確かめる）", urs: "URS-SEC-003" do
    old = generate
    ctx = web_ctx(user)
    result = Identity::RegenerateRecoveryCodes.call(ctx, password: EdcFactory::PASSWORD)
    expect(result).to be_success
    expect(described_class.remaining(user)).to eq(10)
    expect(login_with(old.first).code).to eq(:UNAUTHENTICATED)
    expect(login_with(result.value.first)).to be_success
    expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)).to eq([ "user.recovery_codes_regenerate" ])

    wrong = Identity::RegenerateRecoveryCodes.call(web_ctx(user), password: "Wrong-Pass-123")
    expect(wrong.code).to eq(:UNAUTHENTICATED)
    expect(described_class.remaining(user)).to eq(9)
  end

  it "形式が違う入力は照合しない" do
    generate
    expect(Db::Scope.write(anon_ctx, studies: []) { described_class.use!(user, "AAAAA-AAAA0") }).to be_nil
    expect(described_class.format?("abcde-fghjk")).to be(true)
    expect(described_class.format?("ABCDE-FGHI1")).to be(false)
  end
end
