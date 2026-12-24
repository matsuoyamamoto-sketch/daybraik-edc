# frozen_string_literal: true

require "rails_helper"

# 管理者の操作（DS-02 3.1、4.4、5.3、7.2）とロックの通知（URS-SEC-004）
RSpec.describe Identity::Admin do
  let(:admin) { create_admin! }
  let(:user) { create_user! }
  let!(:secret) { enroll_totp!(user) }
  let(:t0) { Time.zone.parse("2026-12-04 10:00:00") }

  before { travel_to(t0) }

  def run(op, target: user, ctx: web_ctx(admin), reason: "本人から連絡", **args)
    Identity::Admin.const_get(op).call(ctx, user: target, reason:, **args)
  end

  def session_of(token) = UserSession.find_by(token_digest: UserSession.digest(token))
  def global_actions(ctx) = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)

  it "全体の user.admin が要り、理由は必須、自分自身には行えない", urs: %w[URS-USR-003 URS-SEC-004] do
    manager = create_user!
    expect(run(:Unlock, ctx: web_ctx(manager)).code).to eq(:PERMISSION_DENIED)
    expect(run(:Unlock, reason: " ").code).to eq(:REASON_REQUIRED)
    expect(run(:Disable, target: admin).code).to eq(:SOD_VIOLATION)
  end

  it "ロックの解除（30 分より前に）。監査証跡と本人へのメール", urs: "URS-SEC-004" do
    user.update!(locked_at: t0, lock_reason: "failed_attempts", failed_attempts: 5)
    ctx = web_ctx(admin)
    expect(run(:Unlock, ctx:)).to be_success
    expect(user.reload).to have_attributes(locked_at: nil, failed_attempts: 0)
    event = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole
    expect(event).to have_attributes(action: "user.unlock", reason: "本人から連絡", actor_id: admin.id)
    expect(sent_mails.map { _1[:subject] }).to eq([ "[EDC] アカウントのロックが解除されました" ])
    expect(run(:Unlock).code).to eq(:STATE_CONFLICT)
  end

  it "無効化: セッション・OAuth・未使用のリンクを終わらせる。再有効化で戻す", urs: %w[URS-USR-003 URS-USR-006] do
    session = session_of(start_session!(user))
    family, token = create_oauth_token!(user)
    Db::Scope.write(anon_ctx, studies: []) { Identity::PasswordReset.send_link!(User.lock.find(user.id), created_by: 1, now: t0) }
    ctx = web_ctx(admin)

    expect(run(:Disable, ctx:)).to be_success
    expect(user.reload).to have_attributes(status: "disabled", disabled_reason: "admin")
    expect(session.reload.end_reason).to eq("disabled")
    expect(oauth_revoked?(family, token)).to eq("disabled")
    expect(OneTimeToken.unused.where(user_id: user.id)).to be_empty
    expect(global_actions(ctx)).to eq([ "user.disable" ])
    expect(Identity::PasswordStep.call(anon_ctx, login: user.login, password: EdcFactory::PASSWORD).code).to eq(:UNAUTHENTICATED)

    expect(run(:Enable)).to be_success
    expect(user.reload).to have_attributes(status: "active", disabled_at: nil)
    expect(sent_mails.map { _1[:subject] }).to include("[EDC] アカウントが無効になりました", "[EDC] アカウントが再び有効になりました")
  end

  it "多要素認証のリセット: 次のログインはパスワードの後に登録し直す", urs: %w[URS-SEC-003 URS-SEC-004] do
    session = session_of(start_session!(user))
    codes = Db::Scope.write(anon_ctx, studies: []) do
      Identity::RecoveryCodes.generate!(user, MfaCredential.usable.find_by(user_id: user.id))
    end
    ctx = web_ctx(admin)
    expect(run(:ResetMfa, ctx:, verification_method: "photo_id")).to be_success
    expect(user.reload.mfa_reenroll_required).to be(true)
    expect(MfaCredential.where(user_id: user.id).pluck(:disable_reason)).to eq([ "admin_reset" ])
    expect(Identity::RecoveryCodes.remaining(user)).to eq(0)
    expect(session.reload.end_reason).to eq("mfa_reset")
    event = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole
    expect(event.new_value).to eq("mfa_reset" => true, "verification_method" => "photo_id")

    pending = Identity::PasswordStep.call(anon_ctx, login: user.login, password: EdcFactory::PASSWORD).value
    expect(pending.enroll).to be(true)
    expect(Identity::OtpStep.call(anon_ctx, pending:, code: codes.first).details[:restart]).to be(true)

    enrollment = Identity::EnrollStep.prepare(anon_ctx, pending:).value
    new_secret = enrollment.uri[/secret=([A-Z2-7]+)/, 1]
    expect(enrollment.uri).to start_with("otpauth://totp/EDC-TEST:")
    result = Identity::EnrollStep.call(anon_ctx, pending:, code: ROTP::TOTP.new(new_secret).now)
    expect(result).to be_success
    expect(result.details[:recovery_codes].size).to eq(10)
    expect(user.reload.mfa_reenroll_required).to be(false)
    expect(Identity::SessionAuth.call(anon_ctx, token: result.value).first).to eq(:ok)
  end

  it "多要素認証のリセットは本人確認の方法が要る" do
    expect(run(:ResetMfa, verification_method: "").code).to eq(:INVALID_INPUT)
    expect(run(:ResetMfa, verification_method: "other").code).to eq(:INVALID_INPUT)
  end

  it "セッションの強制終了は、終了した数を監査証跡に残す", urs: "URS-SEC-005" do
    session = session_of(start_session!(user))
    ctx = web_ctx(admin)
    expect(run(:EndSessions, ctx:)).to be_success
    expect(session.reload.end_reason).to eq("admin")
    expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole.new_value).to eq("sessions_ended" => 1)
  end

  it "再設定のリンクを本人に送る（管理者はパスワードを知らない）", urs: "URS-SEC-004" do
    ctx = web_ctx(admin)
    expect(run(:SendPasswordReset, ctx:)).to be_success
    expect(OneTimeToken.find_by(user_id: user.id, purpose: "password_reset").created_by).to eq(admin.id)
    expect(global_actions(ctx)).to eq([ "user.password_reset_sent" ])
    expect(sent_mails.map { _1[:to] }).to eq([ user.email ])
  end

  it "ロックしたら、本人と user.admin の保持者にメールで知らせる", urs: "URS-SEC-004" do
    admin # 管理者を先に作る
    5.times { Identity::PasswordStep.call(anon_ctx, login: user.login, password: "Wrong-Pass-123") }
    mails = sent_mails
    expect(mails.map { [ _1[:to], _1[:subject] ] }).to contain_exactly(
      [ user.email, "[EDC] アカウントがロックされました" ], [ admin.email, "[EDC] 利用者のアカウントがロックされました" ])
    expect(mails.find { _1[:to] == admin.email }[:body]).to include(user.login)
  end
end
