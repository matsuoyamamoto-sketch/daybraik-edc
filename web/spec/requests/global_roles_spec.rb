# frozen_string_literal: true

require "rails_helper"

# 管理者権限の画面（利用者の管理の一覧・詳細・招待）と、試験の利用者の画面の付与の取り消し（DS-01 5.6、DS-02 3.1・9 章。2026-12-14）
RSpec.describe "管理者権限と付与の取り消しの画面", type: :request do
  let(:admin) { create_admin! }
  let(:user) { create_user! }
  let!(:roles) { sync_global_roles! }

  before { https! }

  def sign_in(who)
    enroll_totp!(who)
    cookies[Identity::Settings.session_cookie] = start_session!(who)
  end

  it "利用者の管理: 一覧に管理者権限の列と招待の欄、詳細で付けて外す（理由が要る）", urs: %w[URS-USR-003 URS-USR-007 URS-USR-009] do
    grant!(user, roles.fetch("AUDIT_GLOBAL"), study: nil)
    sign_in(user)
    get admin_users_path
    expect(response).to have_http_status(:forbidden)
    post admin_user_global_roles_path(user), params: { role_ids: [ roles.fetch("STUDY_ADMIN").id ], reason: "x" }
    expect(response).to have_http_status(:forbidden)

    sign_in(admin)
    get admin_users_path, params: { q: user.login }
    expect(inertia.component).to eq("Admin/Users/Index")
    expect(inertia.props[:users].sole).to include("login" => user.login, "global_roles" => "AUDIT_GLOBAL")
    expect(inertia.props[:roles].map { _1[:label] }).to eq([ "USER_ADMIN（利用者の管理者）", "STUDY_ADMIN（試験の作成とライブラリの登録）",
                                                             "LIBRARY_MGR（CRF ライブラリの管理）", "AUDIT_GLOBAL（全体の監査証跡の閲覧）",
                                                             "INSTITUTION_MGR（医療機関の辞書の管理）", "ARCHIVE_MGR（アーカイブの管理）",
                                                             "ARCHIVE_APPROVER（アーカイブの承認）" ])

    # 定義とずれたロールは選択肢に出さない（sync! で戻すまで）
    setup_scope([]) { Role.find(roles.fetch("STUDY_ADMIN").id).update!(permissions: %w[study.create]) }
    get admin_users_path
    expect(inertia.props[:roles].map { _1[:label] }).not_to include("STUDY_ADMIN（試験の作成とライブラリの登録）")
    setup_scope([]) { Role.find(roles.fetch("STUDY_ADMIN").id).update!(permissions: %w[study.create library.manage]) }

    get admin_user_path(user)
    expect(inertia.component).to eq("Admin/Users/Show")
    held = inertia.props[:global_roles].sole
    expect(held[:label]).to eq("AUDIT_GLOBAL（全体の監査証跡の閲覧）")
    expect(inertia.props[:grantable_roles].map { _1[:label] }).not_to include(held[:label])
    expect(inertia.props[:resend_url]).to be_nil

    post admin_user_global_roles_path(user), params: { role_ids: [ roles.fetch("STUDY_ADMIN").id ], reason: "" }
    expect(flash[:alert]).to eq("変更の理由を入力してください。")
    post admin_user_global_roles_path(user), params: { reason: "試験の作成の担当" }
    expect(flash[:alert]).to eq("付ける管理者権限を選んでください。")
    # チェックボックスでいっぺんに複数
    post admin_user_global_roles_path(user), params: { role_ids: roles.values_at("STUDY_ADMIN", "LIBRARY_MGR").map(&:id), reason: "試験の作成とライブラリの担当" }
    expect(response).to redirect_to(admin_user_path(user))
    expect(flash[:notice]).to eq("管理者権限を付けました。")
    expect(global_role_codes(user)).to eq(%w[AUDIT_GLOBAL LIBRARY_MGR STUDY_ADMIN])

    post admin_user_global_role_revoke_path(user, held[:id]), params: { reason: "異動" }
    expect(flash[:notice]).to eq("管理者権限を外しました。")
    expect(global_role_codes(user)).to eq(%w[LIBRARY_MGR STUDY_ADMIN])
    post admin_user_global_role_revoke_path(create_user!, held[:id]), params: { reason: "異動" }
    expect(response).to have_http_status(:not_found)
  end

  it "利用者の管理: 管理者権限を付けて招待し、詳細から招待を送り直す", urs: %w[URS-USR-001 URS-USR-007 URS-USR-009] do
    sign_in(admin)
    post admin_users_path, params: { email: "office.admin@example.org", name_ja: "管理 花子", locale: "ja",
                                     role_ids: [ roles.fetch("USER_ADMIN").id ], verification_method: "staff_directory", reason: "" }
    expect(response).to redirect_to(admin_users_path)
    expect(flash[:alert]).to eq("変更の理由を入力してください。")

    post admin_users_path, params: { email: "office.admin@example.org", name_ja: "管理 花子", locale: "ja",
                                     role_ids: roles.values_at("USER_ADMIN", "AUDIT_GLOBAL").map(&:id), verification_method: "staff_directory",
                                     reason: "利用者の管理の 2 人目" }
    invited = User.find_by_login("office.admin@example.org")
    expect(response).to redirect_to(admin_user_path(invited))
    expect(global_role_codes(invited)).to eq(%w[AUDIT_GLOBAL USER_ADMIN])

    # 管理者権限を選ばずに招待だけ（最初の DM・LEAD_DM。2026-12-23）。登録済みのメールでは、することがないので断る
    plain = { email: "first.dm@example.org", name_ja: "架空 最初の DM", locale: "ja", verification_method: "staff_directory", reason: "試験の準備" }
    post admin_users_path, params: plain
    first = User.find_by_login("first.dm@example.org")
    expect(response).to redirect_to(admin_user_path(first))
    expect(first).to be_invited
    expect(global_role_codes(first)).to be_empty
    post admin_users_path, params: plain
    expect(response).to redirect_to(admin_users_path)
    expect(flash[:alert]).to eq("このメールアドレスは登録済みです。付ける管理者権限があれば選んでください。")

    get admin_user_path(invited)
    expect(inertia.props[:resend_url]).to eq(admin_user_resend_path(invited))
    post admin_user_resend_path(invited)
    expect(flash[:notice]).to eq(I18n.t("identity.invite.resent"))
  end

  it "試験の利用者: 行ごとに理由を入れて付与を取り消す（user.manage）", urs: %w[URS-USR-003 URS-USR-007] do
    study = create_study!
    dm = create_user!
    grant!(dm, create_role!(study, code: "DM", permissions: %w[study.read user.manage]))
    crc = grant!(user, create_role!(study, code: "MONITOR", permissions: %w[study.read query.raise]))
    sign_in(user)
    post revoke_study_member_path(study.id, crc.id), params: { reason: "異動" }
    expect(response).to have_http_status(:forbidden)

    sign_in(dm)
    get study_members_path(study.id)
    member = inertia.props[:members].find { _1[:login] == user.login }
    expect(member[:revoke_url]).to eq(revoke_study_member_path(study.id, crc.id))
    post member[:revoke_url], params: { reason: "" }
    expect(flash[:alert]).to eq("変更の理由を入力してください。")
    post member[:revoke_url], params: { reason: "異動" }
    expect(response).to redirect_to(study_members_path(study.id))
    expect(flash[:notice]).to eq("付与を取り消しました。")
    get study_members_path(study.id)
    expect(inertia.props[:members].map { _1[:login] }).not_to include(user.login)
    post revoke_study_member_path(study.id, 0), params: { reason: "異動" }
    expect(response).to have_http_status(:not_found)
  end
end
