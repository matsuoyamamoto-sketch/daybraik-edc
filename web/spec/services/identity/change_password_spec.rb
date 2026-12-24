# frozen_string_literal: true

require "rails_helper"

# 本人によるパスワードの変更と期限切れ（DS-02 4.2、4.3）
RSpec.describe Identity::ChangePassword do
  let(:user) { create_user! }
  let(:t0) { Time.zone.parse("2026-12-04 10:00:00") }
  let(:new_password) { "Brand-New-Pass-42" }

  before { travel_to(t0) } # 時刻を止める（テストの中でブロック付きの travel_to を使えるように、ブロックなし）

  def change(session:, current: EdcFactory::PASSWORD, new: new_password, confirmation: new, ctx: web_ctx(user))
    described_class.call(ctx, session:, current_password: current, new_password: new, confirmation:)
  end

  def session_of(token) = UserSession.find_by(token_digest: UserSession.digest(token))

  context "パスワードを決めてから 24 時間を過ぎていれば" do
    before { user.update!(password_changed_at: t0 - 2.days) }

    it "変更し、履歴に足し、今のセッションは残して OAuth のトークンを失効させる", urs: %w[URS-SEC-004 URS-AUD-001] do
      # 有効なセッションは 1 人 1 つ（DS-02 決定 1）のため、ほかのセッションは新しいログインで既に終わっている
      current = session_of(start_session!(user))
      family, token = create_oauth_token!(user)
      ctx = web_ctx(user)

      result = change(session: current, ctx:)
      expect(result).to be_success
      expect(user.reload.authenticate(new_password)).to be_truthy
      expect(user.password_changed_at).to eq(t0)
      expect(PasswordHistory.where(user_id: user.id).count).to eq(1)
      expect(current.reload).to be_active
      expect(oauth_revoked?(family, token)).to eq("password_changed")
      event = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole
      expect(event).to have_attributes(action: "user.password_change", new_value: { "password_changed" => true })
      expect(sent_mails).to contain_exactly(include(to: user.email, subject: "[EDC] パスワードが変更されました"))
    end

    it "今のパスワードが違えば数え（reauth_failure）、5 回目でロックしてセッションも終わる", urs: "URS-SEC-004" do
      session = session_of(start_session!(user))
      4.times { expect(change(session:, current: "Wrong-Pass-123").details).to eq(locked: false) }
      expect(access_logs.map(&:event).count("reauth_failure")).to eq(4)
      expect(access_logs.find { _1.event == "reauth_failure" }.filters).to eq("purpose" => "password_change")

      result = change(session:, current: "Wrong-Pass-123")
      expect(result.details).to eq(locked: true)
      expect(user.reload).to be_locked
      expect(session.reload.end_reason).to eq("locked")
    end

    it "規則に合わなければ何も変えない", urs: "URS-SEC-004" do
      session = session_of(start_session!(user))
      result = change(session:, new: "short")
      expect(result.code).to eq(:INVALID_INPUT)
      expect(result.details[:violations]).to include(:length)
      expect(user.reload.authenticate(EdcFactory::PASSWORD)).to be_truthy
      expect(sent_mails).to be_empty
    end

    it "確認が一致しなければ、今のパスワードも確かめない" do
      session = session_of(start_session!(user))
      result = change(session:, current: "Wrong-Pass-123", confirmation: "Other-Pass-999")
      expect(result.code).to eq(:INVALID_INPUT)
      expect(user.reload.failed_attempts).to eq(0)
    end
  end

  it "最短の使用期間（24 時間）の中は変えられない。期限切れなら変えられる", urs: "URS-SEC-004" do
    user.update!(password_changed_at: t0 - 23.hours)
    session = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))
    expect(change(session:).details[:violations]).to eq([ :min_age ])

    user.reload.update!(password_changed_at: t0 - 366.days)
    expect(user).to be_password_expired
    expect(change(session:)).to be_success
  end

  it "有効期限は 1 年（ちょうど 1 年で期限切れ）" do
    user.update!(password_changed_at: t0 - 365.days + 1.second)
    expect(user.password_expired?(t0)).to be(false)
    expect(user.password_expired?(t0 + 1.second)).to be(true)
  end
end
