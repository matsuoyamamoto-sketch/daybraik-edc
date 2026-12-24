# frozen_string_literal: true

require "rails_helper"

# 招待と有効化（DS-02 9 章、6.2、3.2）
RSpec.describe "Identity の招待" do
  let(:study) { create_study! }
  let(:manager) { create_user! }
  let(:dm_role) { create_role!(study, code: "DM", permissions: %w[study.read user.manage]) }
  let(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
  let!(:site_id) { create_site!(study) }
  let(:t0) { Time.zone.parse("2026-12-04 10:00:00") }
  let(:password) { "Welcome-Pass-2026" }

  before do
    travel_to(t0)
    grant!(manager, dm_role)
  end

  def invite(email: "Hanako.Sato@Example.org", ctx: web_ctx(manager), **args)
    Identity::Invite.call(ctx, study:, email:, name_ja: "佐藤 花子", name_en: "Hanako Sato", role: crc_role, site_id:,
                               verification_method: "staff_directory", **args)
  end

  def invitation_token = token_in(sent_mails.find { _1[:subject] == "[EDC] アカウントの招待" })

  def activate_with(token)
    Identity::Invitation.set_password(anon_ctx, token:, password:, confirmation: password)
    credential = MfaCredential.find_by(user_id: User.find_by_login("hanako.sato@example.org").id, disabled_at: nil)
    [ Identity::Invitation.activate(anon_ctx, token:, code: ROTP::TOTP.new(credential.secret).now), credential ]
  end

  it "新しい人: メールをログイン ID にして招待中のアカウントを作り、本人確認・付与・リンクを記録する", urs: %w[URS-USR-001 URS-USR-007] do
    ctx = web_ctx(manager)
    result = invite(ctx:, reason: "施設の CRC")
    expect(result).to be_success
    user = result.value[:user]
    expect(user).to have_attributes(login: "hanako.sato@example.org", email: "Hanako.Sato@Example.org", status: "invited",
                                    invited_by: manager.id, identity_verified_by: manager.id,
                                    identity_verification_method: "staff_directory", password_digest: nil)
    count = Db::Scope.read(RequestContext.system(global_read: true), studies: [ study.id ]) do
      RoleAssignment.active.where(user_id: user.id, study_id: study.id, site_id:).count
    end
    expect(count).to eq(1)
    expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)).to eq(%w[user.invite user.identity_verify])
    expect(audit_events(study.id, request_id: ctx.request_id).map(&:action)).to eq(%w[role_assignment.grant])
    link = OneTimeToken.find_by(user_id: user.id, purpose: "invitation")
    expect(link).to have_attributes(expires_at: t0 + 72.hours, created_by: manager.id)
    expect(OneTimeToken.find_usable(invitation_token, purpose: "invitation")).to eq(link)
  end

  it "リンクから、パスワード → TOTP → 有効化。ログインも済む", urs: %w[URS-USR-001 URS-SEC-003] do
    invite
    token = invitation_token
    result, credential = activate_with(token)
    expect(result).to be_success
    user = User.find_by_login("hanako.sato@example.org")
    expect(user).to have_attributes(status: "active", activated_at: t0)
    expect(user.authenticate(password)).to be_truthy
    expect(credential.reload.confirmed_at).to eq(t0)
    expect(result.details[:recovery_codes].size).to eq(10)
    expect(PasswordHistory.where(user_id: user.id).count).to eq(1)
    expect(Identity::SessionAuth.call(anon_ctx, token: result.value).first).to eq(:ok)
    actions = audit_events(Study::GLOBAL_ID).map(&:action)
    expect(actions).to include("user.mfa_enroll", "user.activate")
    expect(OneTimeToken.find_usable(token, purpose: "invitation")).to be_nil # 使用済み
  end

  it "6 桁が違えば有効にしない（失敗の回数には数えない）" do
    invite
    token = invitation_token
    Identity::Invitation.set_password(anon_ctx, token:, password:, confirmation: password)
    result = Identity::Invitation.activate(anon_ctx, token:, code: "000000")
    expect(result.code).to eq(:INVALID_INPUT)
    user = User.find_by_login("hanako.sato@example.org")
    expect(user).to have_attributes(status: "invited", failed_attempts: 0)
  end

  it "パスワードは規則で確かめる（メールの @ の前を含むものは不可）", urs: "URS-SEC-004" do
    invite
    result = Identity::Invitation.set_password(anon_ctx, token: invitation_token, password: "Hanako.Sato-99",
                                                         confirmation: "Hanako.Sato-99")
    expect(result.details[:violations]).to eq([ :personal ])
  end

  it "招待中はリンクを使わずにログインできない" do
    invite
    result = Identity::PasswordStep.call(anon_ctx, login: "hanako.sato@example.org", password:)
    expect(result.code).to eq(:UNAUTHENTICATED)
  end

  it "リンクは 72 時間。送り直すと前のリンクは使えない", urs: "URS-USR-001" do
    result = invite
    first = invitation_token
    expect(travel_to(t0 + 72.hours) { Identity::Invitation.state(anon_ctx, token: first) }).to be_nil
    expect(Identity::Invitation.state(anon_ctx, token: first)).to include(step: :password)

    ActionMailer::Base.deliveries.clear
    resent = Identity::Invitation.resend(web_ctx(manager), study:, user: result.value[:user])
    expect(resent).to be_success
    expect(Identity::Invitation.state(anon_ctx, token: first)).to be_nil
    expect(Identity::Invitation.state(anon_ctx, token: invitation_token)).to include(step: :password)
  end

  it "既に登録のあるメールなら、アカウントを作らず付与だけ（無効のアカウントには付与しない）", urs: "URS-USR-002" do
    existing = create_user!(login: "already.here")
    result = invite(email: existing.email.upcase)
    expect(result.value).to eq(user: existing, invited: false)
    expect(sent_mails).to be_empty

    existing.update!(status: "disabled", disabled_at: t0, disabled_reason: "admin")
    other_role = create_role!(study, code: "MONITOR", permissions: %w[study.read sdv.record])
    again = Identity::Invite.call(web_ctx(manager), study:, email: existing.email, name_ja: "x", role: other_role,
                                                   verification_method: "photo_id")
    expect(again.code).to eq(:STATE_CONFLICT)
  end

  it "試験の user.manage が要る" do
    outsider = create_user!
    expect(invite(ctx: web_ctx(outsider)).code).to eq(:NOT_FOUND)
    viewer = create_user!
    grant!(viewer, create_role!(study, code: "VIEWER", permissions: %w[study.read]))
    expect(invite(ctx: web_ctx(viewer)).code).to eq(:PERMISSION_DENIED)
  end

  it "本人確認の方法は必須（その他なら内容も）。ログイン ID の形式に合わないメールは不可", urs: "URS-USR-001" do
    expect(invite(verification_method: "").code).to eq(:INVALID_INPUT)
    expect(invite(verification_method: "other").code).to eq(:INVALID_INPUT)
    expect(invite(verification_method: "other", verification_note: "施設長の電話確認")).to be_success
    expect(invite(email: "taro+edc@example.org").message).to include("ログイン ID の形式")
  end

  it "職務分離は付与と同じく確かめる（施設単位のロールと試験全体の付与の併用も。2026-12-16）", urs: %w[URS-USR-007 URS-USR-010] do
    grant!(manager, create_role!(study, code: "BUILDER", permissions: %w[study.read spec.define]))
    approver = create_role!(study, code: "APPROVER", permissions: %w[study.read release.approve])
    result = Identity::Invite.call(web_ctx(manager), study:, email: manager.email, name_ja: "x", role: approver,
                                                    verification_method: "photo_id")
    expect(result.code).to eq(:SOD_VIOLATION)
    expect(result.message).to include("定義の作成者と公開の承認者を分ける")
    result = Identity::Invite.call(web_ctx(manager), study:, email: manager.email, name_ja: "x", role: crc_role,
                                                    site_id: create_site!(study), verification_method: "photo_id")
    expect(result.code).to eq(:SOD_VIOLATION)
    expect(result.message).to include("施設単位のロール")
  end
end
