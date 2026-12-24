# frozen_string_literal: true

require "rails_helper"

# Identity の画面の流れ（DS-02 2 章の流量、4 章、5 章、9 章、3.1）
RSpec.describe "Identity の画面", type: :request do
  let(:user) { create_user! }
  let!(:secret) { enroll_totp!(user) }

  before { https! } # セッションの Cookie は Secure（__Host-）

  def sign_in(who = user, totp_secret = secret, password: EdcFactory::PASSWORD)
    post login_path, params: { login: who.login, password: }
    post login_otp_path, params: { code: ROTP::TOTP.new(totp_secret).now }
  end

  # 多要素認証の登録の画面の手入力用の鍵（QR はサーバが作る SVG）
  def totp_secret_on_page
    expect(inertia.props[:enrollment][:qr_svg]).to start_with("<svg")
    inertia.props[:enrollment][:secret].delete(" ")
  end

  describe "流量の上限" do
    it "同じログイン ID に 1 分 5 回を超えたら 429（ほかの ID は通る）", urs: "URS-SEC-004" do
      5.times do
        post login_path, params: { login: user.login, password: "Wrong-Pass-123" }
        expect(response).to have_http_status(:unprocessable_content)
      end
      post login_path, params: { login: user.login.upcase, password: "Wrong-Pass-123" }
      expect(response).to have_http_status(:too_many_requests)
      post login_path, params: { login: "someone.else", password: "Wrong-Pass-123" }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "同じ IP から 1 分 10 回を超えたら 429", urs: "URS-SEC-004" do
      10.times { |i| post login_path, params: { login: "nobody#{i}", password: "x" } }
      expect(response).to have_http_status(:unprocessable_content)
      post login_path, params: { login: "nobody99", password: "x" }
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  it "パスワードの期限が切れていれば、変更の画面のほかは使えない", urs: "URS-SEC-004" do
    user.update!(password_changed_at: 366.days.ago)
    sign_in
    get root_path
    expect(response).to redirect_to(edit_password_path)
    get edit_password_path
    expect(inertia.component).to eq("Passwords/Edit")
    expect(inertia.props[:expired]).to be(true)

    patch password_path, params: { current_password: EdcFactory::PASSWORD, password: "Renewed-Pass-2026",
                                   password_confirmation: "Renewed-Pass-2026" }
    expect(response).to redirect_to(root_path)
    get root_path
    expect(response).to have_http_status(:ok)
  end

  it "パスワードの再設定: 依頼 → リンク → TOTP → 新しいパスワード（リンクは URL から外す）", urs: %w[URS-SEC-003 URS-SEC-004] do
    post forgot_password_path, params: { identifier: user.email }
    expect(response).to redirect_to(login_path)
    token = token_in(sent_mails.last)

    get password_reset_path(token:)
    expect(response).to redirect_to(password_reset_path)
    get password_reset_path
    expect(inertia.component).to eq("PasswordResets/Verify")

    post verify_password_reset_path, params: { code: ROTP::TOTP.new(secret).now }
    expect(response).to redirect_to(password_reset_path)
    get password_reset_path
    expect(inertia.component).to eq("PasswordResets/Edit")
    expect(inertia.props[:password_rules][:min]).to eq(Identity::Settings.password_min_length)

    patch password_reset_path, params: { password: "Reset-Pass-2026!", password_confirmation: "Reset-Pass-2026!" }
    expect(response).to redirect_to(login_path)
    post login_path, params: { login: user.login, password: "Reset-Pass-2026!" }
    expect(response).to redirect_to(login_otp_path)
  end

  it "使えないリンクは 404 の画面" do
    get password_reset_path(token: "not-a-real-token")
    follow_redirect!
    expect(response).to have_http_status(:not_found)
    expect(inertia.component).to eq("Auth/Message")
    expect(inertia.props[:message]).to eq(I18n.t("identity.reset.invalid_link"))
  end

  describe "試験の利用者と招待" do
    let(:study) { create_study! }
    let!(:site_id) { create_site!(study) }
    let(:crc) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }

    before { grant!(user, create_role!(study, code: "DM", permissions: %w[study.read user.manage])) }

    it "招待 → メールのリンク → パスワード → QR の TOTP → 復旧コード → ログイン済み", urs: %w[URS-USR-001 URS-SEC-003] do
      sign_in
      get study_members_path(study.id)
      expect(response).to have_http_status(:ok)
      post study_members_path(study.id), params: { email: "new.crc@example.org", name_ja: "新 CRC", role_id: crc.id,
                                                   site_id:, verification_method: "photo_id" }
      expect(response).to redirect_to(study_members_path(study.id))
      token = token_in(sent_mails.find { _1[:to] == "new.crc@example.org" })

      get invitation_path(token:)
      expect(response).to redirect_to(invitation_path)
      get invitation_path
      expect(inertia.component).to eq("Invitations/Password")
      expect(inertia.props[:user]).to include("login" => "new.crc@example.org", "name" => "新 CRC")
      post invitation_password_path, params: { password: "Crc-First-Pass9", password_confirmation: "Crc-First-Pass9" }
      expect(response).to redirect_to(invitation_path)
      get invitation_path
      expect(inertia.component).to eq("Invitations/Mfa")
      new_secret = totp_secret_on_page

      post invitation_activate_path, params: { code: ROTP::TOTP.new(new_secret).now }
      expect(response).to have_http_status(:ok)
      expect(inertia.component).to eq("Auth/RecoveryCodes")
      expect(inertia.props[:codes].size).to eq(10)
      expect(inertia.props[:codes]).to all(match(/\A[2-9A-HJKMNP-Z]{5}-[2-9A-HJKMNP-Z]{5}\z/))
      get root_path
      expect(inertia.props[:current_user]).to include("name" => "新 CRC")
      expect(inertia.props[:studies].map { _1["oid"] }).to eq([ study.oid ])
    end

    it "user.manage がなければ使えない（付与のない試験は 404）" do
      viewer = create_user!
      viewer_secret = enroll_totp!(viewer)
      grant!(viewer, create_role!(study, code: "VIEWER", permissions: %w[study.read]))
      sign_in(viewer, viewer_secret)
      get study_members_path(study.id)
      expect(response).to have_http_status(:forbidden)
      get study_members_path(create_study!.id)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "利用者の管理" do
    it "全体の user.admin を持つ人だけが使え、ロックを解除できる", urs: "URS-SEC-004" do
      sign_in
      get admin_users_path
      expect(response).to have_http_status(:forbidden)

      admin = create_admin!
      admin_secret = enroll_totp!(admin)
      user.reload.update!(locked_at: Time.current, lock_reason: "failed_attempts", failed_attempts: 5)
      sign_in(admin, admin_secret)
      get admin_user_path(user)
      expect(inertia.component).to eq("Admin/Users/Show")
      expect(inertia.props[:user]).to include("login" => user.login)
      post admin_user_operation_path(user, "unlock"), params: { reason: "本人の申し出" }
      expect(response).to redirect_to(admin_user_path(user))
      expect(user.reload).not_to be_locked
    end
  end

  it "多要素認証のリセットの後は、パスワードの後に登録の画面（QR）", urs: "URS-SEC-003" do
    Db::Scope.write(anon_ctx, studies: []) do
      MfaCredential.where(user_id: user.id).update_all(disabled_at: Time.current, disable_reason: "admin_reset")
      User.find(user.id).update!(mfa_reenroll_required: true)
    end
    post login_path, params: { login: user.login, password: EdcFactory::PASSWORD }
    expect(response).to redirect_to(login_enroll_path)
    get login_enroll_path
    expect(inertia.component).to eq("Sessions/Enroll")
    post login_enroll_path, params: { code: ROTP::TOTP.new(totp_secret_on_page).now }
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("Auth/RecoveryCodes")
    get root_path
    expect(response).to have_http_status(:ok)
  end
end
