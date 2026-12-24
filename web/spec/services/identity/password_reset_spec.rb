# frozen_string_literal: true

require "rails_helper"

# パスワードの再設定（DS-02 4.4、決定 2）
RSpec.describe Identity::PasswordReset do
  let(:user) { create_user! }
  let!(:secret) { enroll_totp!(user) }
  let(:t0) { Time.zone.parse("2026-12-04 10:00:00") }
  let(:new_password) { "Reset-Pass-2026!" }

  before { travel_to(t0) } # 時刻を止める（テストの中でブロック付きの travel_to を使えるように、ブロックなし）

  def request_reset(identifier = user.login, ctx: anon_ctx) = described_class.request(ctx, identifier:)
  def link_tokens = OneTimeToken.where(user_id: user.id, purpose: "password_reset").order(:id).to_a
  def totp_code(at = Time.current) = ROTP::TOTP.new(secret).at(at)

  # 依頼してメールのリンクの値を返す
  def requested_token
    request_reset
    token_in(sent_mails.last)
  end

  describe "依頼" do
    it "該当がなくても同じ応答で、アクセスログに入力値を残す（メールは送らない）", urs: %w[URS-SEC-004 URS-AUD-007] do
      ctx = anon_ctx
      expect(request_reset("nobody@example.org", ctx:)).to be_success
      log = access_logs(request_id: ctx.request_id).sole
      expect(log).to have_attributes(event: "password_reset_requested", actor_id: nil, login_attempted: "nobody@example.org")
      expect(sent_mails).to be_empty
    end

    it "ログイン ID でもメールでも受け付け、1 時間有効のリンクを送る（前のリンクは無効）", urs: "URS-SEC-004" do
      request_reset(user.login)
      request_reset(user.email.upcase)
      first, second = link_tokens
      expect(first.superseded_at).to eq(t0)
      expect(second).to have_attributes(expires_at: t0 + 1.hour, created_by: User::SYSTEM_ID, used_at: nil)
      mails = sent_mails
      expect(mails.size).to eq(2)
      expect(mails.last[:subject]).to eq("[EDC] パスワードの再設定")
      expect(OneTimeToken.find_usable(token_in(mails.first), purpose: "password_reset")).to be_nil
      expect(OneTimeToken.find_usable(token_in(mails.last), purpose: "password_reset")).to eq(second)
    end

    it "1 アカウント 1 時間に 3 回まで", urs: "URS-SEC-004" do
      4.times { request_reset }
      expect(link_tokens.size).to eq(3)
      travel_to(t0 + 1.hour + 1.second) { request_reset }
      expect(link_tokens.size).to eq(4)
    end

    it "ロック中は送らない。ロックから 30 分を過ぎていれば先に解除して送る", urs: "URS-SEC-004" do
      user.update!(locked_at: t0, lock_reason: "failed_attempts", failed_attempts: 5)
      travel_to(t0 + 29.minutes) { request_reset }
      expect(link_tokens).to be_empty

      ctx = anon_ctx
      travel_to(t0 + 30.minutes) { request_reset(ctx:) }
      expect(link_tokens.size).to eq(1)
      expect(user.reload).not_to be_locked
      expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)).to eq([ "user.unlock" ])
    end

    it "無効のアカウントには送らない" do
      user.update!(status: "disabled", disabled_at: t0, disabled_reason: "admin")
      request_reset
      expect(link_tokens).to be_empty
    end
  end

  describe "確認と完了" do
    it "TOTP が合えば新しいパスワードにでき、すべてのセッションと OAuth を終わらせる", urs: %w[URS-SEC-003 URS-SEC-004] do
      token = requested_token
      session = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))
      family, oauth = create_oauth_token!(user)
      user.reload.update!(password_changed_at: t0 - 1.hour) # 最短の使用期間は再設定では見ない

      grant = described_class.verify(anon_ctx, token:, code: totp_code).value
      expect(grant).to be_a(described_class::Grant)
      ctx = anon_ctx
      result = described_class.complete(ctx, token:, grant:, password: new_password, confirmation: new_password)
      expect(result).to be_success
      expect(user.reload.authenticate(new_password)).to be_truthy
      expect(session.reload.end_reason).to eq("password_changed")
      expect(oauth_revoked?(family, oauth)).to eq("password_changed")
      expect(link_tokens.last.used_at).to eq(t0)
      expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)).to eq([ "user.password_reset" ])
      expect(sent_mails.map { _1[:subject] }).to include("[EDC] パスワードが変更されました")

      # リンクは 1 回だけ
      again = described_class.complete(anon_ctx, token:, grant:, password: "Another-Pass-77", confirmation: "Another-Pass-77")
      expect(again.details[:invalid_link]).to be(true)
    end

    it "TOTP（又は復旧コード）なしでは再設定できない。失敗はロックの回数に数える", urs: %w[URS-SEC-003 URS-SEC-004] do
      token = requested_token
      result = described_class.complete(anon_ctx, token:, grant: nil, password: new_password, confirmation: new_password)
      expect(result.details[:invalid_link]).to be(true)

      expect(described_class.verify(anon_ctx, token:, code: "000000").code).to eq(:UNAUTHENTICATED)
      expect(user.reload.failed_attempts).to eq(1)
      expect(access_logs.find { _1.event == "mfa_failure" }.filters).to eq("purpose" => "password_reset")
    end

    it "別のリンクで得た確認は使えない（確認はリンクに結び付く）" do
      token = requested_token
      grant = described_class.verify(anon_ctx, token:, code: totp_code).value
      travel_to(t0 + 1.minute) { request_reset }
      newer = token_in(sent_mails.last)
      result = described_class.complete(anon_ctx, token: newer, grant:, password: new_password, confirmation: new_password)
      expect(result.details[:invalid_link]).to be(true)
    end

    it "リンクは 1 時間（ちょうど 1 時間で使えない）", urs: "URS-SEC-004" do
      token = requested_token
      expect(travel_to(t0 + 1.hour - 1.second) { described_class.usable?(anon_ctx, token:) }).to be(true)
      expect(travel_to(t0 + 1.hour) { described_class.usable?(anon_ctx, token:) }).to be(false)
    end

    it "新しいパスワードも規則で確かめる" do
      token = requested_token
      grant = described_class.verify(anon_ctx, token:, code: totp_code).value
      result = described_class.complete(anon_ctx, token:, grant:, password: EdcFactory::PASSWORD, confirmation: EdcFactory::PASSWORD)
      expect(result.details[:violations]).to eq([ :reused ])
    end
  end
end
