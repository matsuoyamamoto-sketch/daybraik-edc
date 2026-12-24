# frozen_string_literal: true

require "rails_helper"

# ログイン・ロック・TOTP・セッション（DS-02 6 章、7 章、3.1）
RSpec.describe "Identity のログイン" do
  let(:user) { create_user! }
  let!(:secret) { enroll_totp!(user) }
  let(:t0) { Time.zone.parse("2026-12-04 10:00:00") }

  def password_step(login: user.login, password: EdcFactory::PASSWORD, ctx: anon_ctx)
    Identity::PasswordStep.call(ctx, login:, password:)
  end

  def otp_step(pending, at: Time.current, code: ROTP::TOTP.new(secret).at(at))
    Identity::OtpStep.call(anon_ctx, pending:, code:)
  end

  def login!(at: Time.current)
    pending = password_step.value
    otp_step(pending, at:).value
  end

  def global_logs(request_id) = access_logs(request_id:)

  around { |ex| travel_to(t0) { ex.run } }

  # 時刻を移して実行し、t0 に戻す（外側の travel_to のブロックの中では、ブロック付きの travel_to を重ねられない）
  def at(time)
    travel_to(time)
    yield
  ensure
    travel_to(t0)
  end

  describe "1 段目（ID とパスワード）" do
    it "合えば仮の状態（5 分）を返し、セッションはまだ作らない", urs: "URS-SEC-003" do
      result = password_step
      expect(result).to be_success
      expect(result.value).to have_attributes(user_id: user.id, expires_at: t0 + 5.minutes)
      expect(UserSession.where(user_id: user.id)).to be_empty
    end

    it "パスワード違いは失敗を数え、アクセスログ login_failure", urs: %w[URS-SEC-004 URS-AUD-007] do
      ctx = anon_ctx
      result = password_step(password: "wrong-password-1", ctx:)
      expect(result.code).to eq(:UNAUTHENTICATED)
      expect(user.reload.failed_attempts).to eq(1)
      log = global_logs(ctx.request_id).sole
      expect(log).to have_attributes(event: "login_failure", actor_id: user.id, login_attempted: user.login)
    end

    it "該当なし・無効・システム利用者も同じ文言（アカウントの存在を推測させない）", urs: "URS-SEC-004" do
      disabled = create_user!
      disabled.update!(status: "disabled", disabled_at: t0, disabled_reason: "admin")
      messages = [ password_step(login: "nobody.here"), password_step(login: disabled.login), password_step(login: "system"),
                   password_step(password: "wrong-password-1") ].map(&:message)
      expect(messages.uniq).to eq([ I18n.t("identity.invalid_credentials") ])
    end

    it "存在しない ID でもアクセスログに入力された ID を残す（64 文字まで）", urs: "URS-AUD-007" do
      ctx = anon_ctx
      password_step(login: "x" * 80, ctx:)
      expect(global_logs(ctx.request_id).sole).to have_attributes(actor_id: nil, login_attempted: "x" * 64)
    end
  end

  describe "ロック（5 回）と自動解除（30 分）" do
    before { 5.times { password_step(password: "wrong-password-1") } }

    it "5 回目でロックし、監査証跡 user.lock（システムの処理）とアクセスログ account_locked", urs: "URS-SEC-004" do
      user.reload
      expect(user).to have_attributes(failed_attempts: 5, locked_at: t0, lock_reason: "failed_attempts")
      ev = audit_events(Study::GLOBAL_ID).find { _1.action == "user.lock" }
      expect(ev).to have_attributes(target_id: user.id, origin: "system", actor_id: User::SYSTEM_ID, channel: "web")
      expect(access_logs.map(&:event)).to include("account_locked")
    end

    it "ロック中は正しいパスワードでも同じ文言で失敗する", urs: "URS-SEC-004" do
      expect(password_step.message).to eq(I18n.t("identity.invalid_credentials"))
    end

    it "29 分 59 秒は拒否、30 分で解除して監査証跡 user.unlock（自動解除）、解除の後の失敗は 1 から数える", urs: "URS-SEC-004" do
      at(t0 + 29.minutes + 59.seconds) { expect(password_step).to be_failure }
      at(t0 + 30.minutes) do
        expect(password_step).to be_success
        ev = audit_events(Study::GLOBAL_ID).find { _1.action == "user.unlock" }
        expect(ev).to have_attributes(origin: "system", reason: I18n.t("identity.auto_unlock_reason"))
        password_step(password: "wrong-password-1")
        expect(user.reload).to have_attributes(failed_attempts: 1, locked_at: nil)
      end
    end
  end

  describe "2 段目（TOTP）" do
    let(:pending) { password_step.value }

    it "合えばセッションを作り、失敗の回数を 0 に戻し、アクセスログ login_success", urs: %w[URS-SEC-003 URS-AUD-007] do
      password_step(password: "wrong-password-1")
      token = otp_step(pending).value
      session = UserSession.find_by(token_digest: UserSession.digest(token))
      expect(session).to have_attributes(user_id: user.id, expires_at: t0 + 12.hours, ended_at: nil)
      expect(user.reload).to have_attributes(failed_attempts: 0, last_login_at: t0)
      expect(access_logs.map(&:event)).to include("login_success")
      expect(session.token_digest.bytesize).to eq(32)
      expect(token.bytesize).to be >= 43
    end

    it "前後 1 ステップ（±30 秒）は受け付け、2 ステップは拒否する", urs: "URS-SEC-003" do
      expect(otp_step(pending, at: t0 - 30.seconds)).to be_success
      expect(otp_step(password_step.value, at: t0 + 60.seconds)).to be_failure
    end

    it "同じステップのコードは 2 回使えない" do
      code = ROTP::TOTP.new(secret).at(t0)
      expect(otp_step(pending, code:)).to be_success
      expect(otp_step(password_step.value, code:)).to be_failure
    end

    it "TOTP の失敗もパスワードの失敗と合わせて数え、5 回でロックしてやり直させる", urs: "URS-SEC-004" do
      2.times { password_step(password: "wrong-password-1") }
      2.times { expect(otp_step(pending, code: "000000").message).to eq(I18n.t("identity.invalid_otp")) }
      result = otp_step(pending, code: "000000")
      expect(result.details).to eq({ restart: true })
      expect(user.reload.locked_at).to eq(t0)
      expect(access_logs.map(&:event).count("mfa_failure")).to eq(3)
    end

    it "仮の状態が 5 分を過ぎたら 1 段目からやり直させる" do
      p = pending
      at(t0 + 5.minutes) { expect(otp_step(p).details).to eq({ restart: true }) }
    end
  end

  describe "セッション" do
    it "新しいログインで前のセッションが終わる（superseded）", urs: "URS-SEC-005" do
      first = login!
      at(t0 + 1.minute) { login!(at: t0 + 1.minute) }
      expect(Identity::SessionAuth.call(anon_ctx, token: first)).to eq([ :ended, "superseded" ])
      expect(access_logs.map(&:event)).to include("session_superseded")
      expect(UserSession.active.where(user_id: user.id).count).to eq(1)
    end

    it "無操作 29 分は続き、30 分で終わる（idle_timeout）", urs: "URS-SEC-005" do
      token = login!
      at(t0 + 29.minutes) { expect(Identity::SessionAuth.call(anon_ctx, token:).first).to eq(:ok) }
      at(t0 + 29.minutes + 30.seconds) { expect(Identity::SessionAuth.call(anon_ctx, token:).first).to eq(:ok) }
      at(t0 + 58.minutes + 59.seconds) { expect(Identity::SessionAuth.call(anon_ctx, token:).first).to eq(:ok) }
      at(t0 + 89.minutes) do
        expect(Identity::SessionAuth.call(anon_ctx, token:)).to eq([ :ended, "idle_timeout" ])
      end
      expect(access_logs.map(&:event)).to include("session_timeout")
    end

    it "last_seen_at の更新は 1 分に 1 回まで" do
      token = login!
      at(t0 + 59.seconds) { Identity::SessionAuth.call(anon_ctx, token:) }
      expect(UserSession.find_by(user_id: user.id).last_seen_at).to eq(t0)
      at(t0 + 60.seconds) { Identity::SessionAuth.call(anon_ctx, token:) }
      expect(UserSession.find_by(user_id: user.id).last_seen_at).to eq(t0 + 60.seconds)
    end

    it "操作していても 12 時間で終わる（absolute_timeout）", urs: "URS-SEC-005" do
      token = login!
      (1..24).each { |i| at(t0 + (i * 29).minutes) { Identity::SessionAuth.call(anon_ctx, token:) } }
      at(t0 + 11.hours + 59.minutes) { expect(Identity::SessionAuth.call(anon_ctx, token:).first).to eq(:ok) }
      at(t0 + 12.hours) { expect(Identity::SessionAuth.call(anon_ctx, token:)).to eq([ :ended, "absolute_timeout" ]) }
    end

    it "ロックされたらセッションも終わる" do
      token = login!
      5.times { password_step(password: "wrong-password-1") }
      expect(Identity::SessionAuth.call(anon_ctx, token:)).to eq([ :ended, "locked" ])
    end

    it "ログアウトで終わり、アクセスログ logout" do
      token = login!
      _, u, session = Identity::SessionAuth.call(anon_ctx, token:)
      Identity::Logout.call(web_ctx(u), session:)
      expect(Identity::SessionAuth.call(anon_ctx, token:)).to eq([ :ended, "logout" ])
      expect(access_logs.map(&:event)).to include("logout")
    end
  end

  it "パスワードのハッシュは bcrypt のコスト 12（本番。テストは最小のコストで速くする）" do
    expect(Identity::Settings.bcrypt_cost).to eq(12)
    expect(BCrypt::Engine::DEFAULT_COST).to eq(12)
    expect(ActiveModel::SecurePassword.min_cost).to be(true)
  end

  it "招待中（パスワード未設定）の利用者はログインできない" do
    invited = User.create!(login: "invited.#{SecureRandom.hex(3)}", email: "inv#{SecureRandom.hex(3)}@example.org",
                           name_ja: "招待中", status: "invited")
    expect(password_step(login: invited.login, password: "").code).to eq(:UNAUTHENTICATED)
  end
end
