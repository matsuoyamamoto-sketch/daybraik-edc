# frozen_string_literal: true

require "rails_helper"

# 管理者権限（DS-01 5.2・5.6、DS-02 3.1。2026-12-14 のユーザーの決定）: 標準の一覧と DB への登録、付け外し、管理者権限を付けた招待
RSpec.describe "管理者権限" do
  let(:admin) { create_admin! }
  let(:user) { create_user! }
  let(:sys) { RequestContext.system(global_read: true) }

  def roles = @roles ||= sync_global_roles!
  # role は 1 つか配列（いっぺんに複数）
  def grant(user: self.user, role: roles.fetch("AUDIT_GLOBAL"), ctx: web_ctx(admin), reason: "全体の監査担当")
    Access::GlobalGrant.call(ctx, user:, roles: Array(role), reason:)
  end

  def revoke(assignment, ctx: web_ctx(admin), reason: "異動", user: nil)
    Access::GlobalRevoke.call(ctx, assignment:, reason:, user:)
  end

  def production! = allow(Mcp::Settings).to receive(:env).and_return("production")
  def disabled_user = create_user!(status: "disabled", disabled_at: Time.current, disabled_reason: "admin")

  # 医療機関の辞書の管理（INSTITUTION_MGR）は 2026-12-18 に足した（UAT・本番環境。DS-04 21 章）。アーカイブの管理（ARCHIVE_MGR）・承認
  # （ARCHIVE_APPROVER）も同じ日に足した（UAT・本番環境。DS-13。段階 16 の 16-5）。本番環境の試験の作成（STUDY_CREATOR）は 2026-12-19 に
  # 足した（本番環境だけ。段階 18）
  it "標準の一覧: 全体の権限だけ、両方の言語の名前、本番環境で付けられるのは 6 つ", urs: "URS-USR-009" do
    defs = Access::GlobalRoles.definitions
    expect(defs.map { _1["code"] }).to eq(%w[USER_ADMIN STUDY_ADMIN STUDY_CREATOR LIBRARY_MGR AUDIT_GLOBAL INSTITUTION_MGR ARCHIVE_MGR ARCHIVE_APPROVER])
    expect(defs.flat_map { _1["permissions"] }).to all(satisfy { Access::Rules.global?(_1) })
    expect(defs.map { _1.dig("name", "en") }).to all(be_present)
    expect(Access::GlobalRoles.for_env("uat").size).to eq(7)
    expect(Access::GlobalRoles.for_env("production").map { _1["code"] })
      .to eq(%w[USER_ADMIN STUDY_CREATOR AUDIT_GLOBAL INSTITUTION_MGR ARCHIVE_MGR ARCHIVE_APPROVER])
    expect(Access::GlobalRoles.definition("STUDY_CREATOR", "production")["permissions"]).to eq(%w[study.create]) # ライブラリは UAT だけ
  end

  it "DB に入れる: 何度流してもよく、定義とずれたロールは戻して role.update に残す。UAT は 7 つ", urs: %w[URS-USR-007 URS-USR-009] do
    ctx = RequestContext.system(global_read: true)
    codes = Db::Scope.write(ctx, studies: []) { Access::GlobalRoles.sync!.tap { Audit.flush! } }
    expect(codes).to eq(%w[USER_ADMIN STUDY_ADMIN LIBRARY_MGR AUDIT_GLOBAL INSTITUTION_MGR ARCHIVE_MGR ARCHIVE_APPROVER])
    expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)).to eq([ "role.create" ] * 7)
    expect(Db::Scope.write(sys, studies: []) { Access::GlobalRoles.sync! }).to eq([])

    setup_scope([]) { Role.find_by!(study_id: nil, code: "AUDIT_GLOBAL").update!(permissions: %w[audit.read_global user.admin]) }
    ctx = RequestContext.system(global_read: true)
    expect(Db::Scope.write(ctx, studies: []) { Access::GlobalRoles.sync!.tap { Audit.flush! } }).to eq(%w[AUDIT_GLOBAL])
    ev = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole
    expect(ev).to have_attributes(action: "role.update", target_ref: "AUDIT_GLOBAL")
    expect(ev.old_value).to eq({ "permissions" => %w[audit.read_global user.admin] })
    expect(ev.new_value).to eq({ "permissions" => %w[audit.read_global] })
  end

  it "本番環境では、利用者の管理者・試験の作成（本番環境）・全体の監査証跡・医療機関の辞書の管理・アーカイブの管理と承認だけを入れる",
     urs: "URS-USR-009" do
    production!
    expect(sync_global_roles!.keys)
      .to contain_exactly("USER_ADMIN", "STUDY_CREATOR", "AUDIT_GLOBAL", "INSTITUTION_MGR", "ARCHIVE_MGR", "ARCHIVE_APPROVER")
  end

  it "付ける: user.admin と理由が要り、監査証跡（全体）・アクセスログ・本人とほかの利用者の管理者へのメール",
     urs: %w[URS-USR-007 URS-AUD-007 URS-USR-009] do
    other = create_admin!
    expect(grant(ctx: web_ctx(user)).code).to eq(:PERMISSION_DENIED)
    expect(grant(reason: " ").code).to eq(:REASON_REQUIRED)

    ctx = web_ctx(admin)
    result = grant(ctx:)
    expect(result).to be_success
    ev = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole
    expect(ev).to have_attributes(action: "role_assignment.grant", actor_id: admin.id, target_id: result.value.sole.id,
                                  target_ref: "#{user.login}/AUDIT_GLOBAL", reason: "全体の監査担当")
    expect(ev.new_value).to eq({ "user" => user.login, "role" => "AUDIT_GLOBAL" })
    expect(access_logs(request_id: ctx.request_id).sole.filters).to include("op" => "grant", "role" => "AUDIT_GLOBAL")
    expect(Access::Policy.allowed?(web_ctx(user), "audit.read_global")).to be(true)
    expect(global_role_codes(user)).to eq(%w[AUDIT_GLOBAL])

    mails = sent_mails
    expect(mails.map { [ _1[:to], _1[:subject] ] })
      .to contain_exactly([ user.email, "[EDC] 管理者権限が付きました" ], [ other.email, "[EDC] 管理者権限が変わりました（利用者の管理者へ）" ])
    expect(mails.find { _1[:to] == user.email }[:body]).to include("全体の監査証跡の閲覧（AUDIT_GLOBAL）", "全体の監査担当")
    expect(mails.find { _1[:to] == other.email }[:body]).to include(user.login, "付けました")
    expect(grant.code).to eq(:STATE_CONFLICT)
  end

  it "いっぺんに複数を付ける: ロールごとに監査証跡とアクセスログ、メールは本人とほかの利用者の管理者に 1 通ずつ。1 つでも付けられなければどれも付けない",
     urs: %w[URS-USR-007 URS-AUD-007 URS-USR-009] do
    other = create_admin!
    three = roles.values_at("USER_ADMIN", "LIBRARY_MGR", "AUDIT_GLOBAL")
    expect(grant(role: []).code).to eq(:INVALID_INPUT)
    custom = create_global_role!(code: "CUSTOM_GLOBAL", permissions: %w[audit.read_global])
    expect(grant(role: [ roles.fetch("AUDIT_GLOBAL"), custom ]).code).to eq(:INVALID_INPUT)
    expect(global_role_codes(user)).to be_empty
    sent_mails

    ctx = web_ctx(admin)
    result = grant(role: three + [ roles.fetch("AUDIT_GLOBAL") ], ctx:, reason: "管理の担当")
    expect(result).to be_success
    expect(result.value.size).to eq(3)
    expect(global_role_codes(user)).to eq(%w[AUDIT_GLOBAL LIBRARY_MGR USER_ADMIN])
    events = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id)
    expect(events.map { [ _1.action, _1.target_ref, _1.reason ] })
      .to eq(%w[USER_ADMIN LIBRARY_MGR AUDIT_GLOBAL].map { [ "role_assignment.grant", "#{user.login}/#{_1}", "管理の担当" ] })
    expect(access_logs(request_id: ctx.request_id).map { _1.filters["role"] }).to eq(%w[USER_ADMIN LIBRARY_MGR AUDIT_GLOBAL])

    mails = sent_mails
    expect(mails.map { _1[:to] }).to contain_exactly(user.email, other.email)
    expect(mails.find { _1[:to] == user.email }[:body])
      .to include("・利用者の管理者（USER_ADMIN）\n・CRF ライブラリの管理（LIBRARY_MGR）\n・全体の監査証跡の閲覧（AUDIT_GLOBAL）")
    expect(mails.find { _1[:to] == other.email }[:body]).to include("USER_ADMIN", "AUDIT_GLOBAL", "付けました")

    # 既に付いているロールを含めば、どれも付けない
    expect(grant(role: roles.values_at("STUDY_ADMIN", "AUDIT_GLOBAL")).code).to eq(:STATE_CONFLICT)
    expect(global_role_codes(user)).not_to include("STUDY_ADMIN")
  end

  it "付けられるのは今の環境の標準の管理者権限だけ。無効のアカウントには付けない。自分自身には付けられる", urs: %w[URS-USR-007 URS-USR-009] do
    custom = create_global_role!(code: "CUSTOM_GLOBAL", permissions: %w[audit.read_global])
    expect(grant(role: custom).code).to eq(:INVALID_INPUT)
    expect(grant(role: create_role!(create_study!, code: "DM", permissions: %w[study.read])).code).to eq(:INVALID_INPUT)
    expect(grant(user: disabled_user).code).to eq(:STATE_CONFLICT)
    # DB のロールの権限が定義とずれていれば、sync! で戻すまで付けない
    setup_scope([]) { Role.find(roles.fetch("AUDIT_GLOBAL").id).update!(permissions: %w[audit.read_global user.admin]) }
    expect(grant.code).to eq(:INVALID_INPUT)
    setup_scope([]) { Role.find(roles.fetch("AUDIT_GLOBAL").id).update!(permissions: %w[audit.read_global]) }
    expect(grant(user: admin, role: roles.fetch("AUDIT_GLOBAL"))).to be_success
    expect(global_role_codes(admin)).to include("AUDIT_GLOBAL")

    production!
    expect(grant(role: roles.fetch("STUDY_ADMIN")).code).to eq(:INVALID_INPUT)
    expect(grant(role: roles.fetch("AUDIT_GLOBAL"))).to be_success
  end

  it "外す: 理由が要り、行を残して監査証跡（全体）・アクセスログ・メールに残す。権限はすぐ効かなくなる", urs: %w[URS-USR-007 URS-AUD-007 URS-USR-009] do
    assignment = grant.value.sole
    sent_mails
    ActionMailer::Base.deliveries.clear
    expect(revoke(assignment, ctx: web_ctx(user)).code).to eq(:PERMISSION_DENIED)
    expect(revoke(assignment, reason: "").code).to eq(:REASON_REQUIRED)
    expect(revoke(assignment, user: admin).code).to eq(:NOT_FOUND)

    ctx = web_ctx(admin)
    expect(revoke(assignment, ctx:, user:)).to be_success
    row = setup_scope([]) { RoleAssignment.find(assignment.id) }
    expect(row).to have_attributes(revoked_by: admin.id, revoke_reason: "異動")
    ev = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).sole
    expect(ev).to have_attributes(action: "role_assignment.revoke", target_ref: "#{user.login}/AUDIT_GLOBAL", reason: "異動")
    expect([ ev.old_value["revoked"], ev.new_value["revoked"] ]).to eq([ false, true ])
    expect(access_logs(request_id: ctx.request_id).sole.filters).to include("op" => "revoke", "role" => "AUDIT_GLOBAL")
    expect(Access::Policy.allowed?(web_ctx(user), "audit.read_global")).to be(false)
    expect(sent_mails.map { _1[:subject] }).to eq([ "[EDC] 管理者権限が外れました" ])
    expect(revoke(assignment).code).to eq(:STATE_CONFLICT)
  end

  it "最後の利用者の管理者は外せない（招待中・無効のアカウントは数えない）", urs: %w[URS-USR-007 URS-USR-009] do
    admin_id = admin.id
    own = setup_scope([]) { RoleAssignment.active.find_by!(user_id: admin_id, study_id: nil) }
    result = revoke(own)
    expect(result.code).to eq(:STATE_CONFLICT)
    expect(result.message).to include("最後の利用者の管理者")
    [ create_user!(status: "invited"), disabled_user ].each { grant!(_1, roles.fetch("USER_ADMIN"), study: nil) }
    expect(revoke(own).code).to eq(:STATE_CONFLICT)

    grant!(create_user!, roles.fetch("USER_ADMIN"), study: nil)
    expect(revoke(own)).to be_success
    expect(global_role_codes(admin)).to be_empty
  end

  describe "管理者権限を付けた招待（試験に入らない人）" do
    def invite(ctx: web_ctx(admin), email: "Global.Auditor@Example.org", role: roles.fetch("AUDIT_GLOBAL"), reason: "全体の監査担当")
      Identity::Invite.call(ctx, study: nil, email:, name_ja: "監査 太郎", roles: Array(role), verification_method: "photo_id", reason:)
    end

    it "user.admin と理由が要り、招待中のアカウントを作って管理者権限を付ける。既存のメールなら付与だけ", urs: %w[URS-USR-001 URS-USR-007 URS-USR-009] do
      expect(invite(ctx: web_ctx(user)).code).to eq(:PERMISSION_DENIED)
      expect(invite(reason: "").code).to eq(:REASON_REQUIRED)
      # 権限を選ばなければ招待だけ（OI-B39）。既存のメールなら、することがないので断る
      expect(invite(role: [], email: user.email).code).to eq(:STATE_CONFLICT)
      bare = invite(role: [], email: "no.role@example.org")
      expect(bare.value).to include(invited: true)
      expect(global_role_codes(bare.value[:user])).to be_empty

      ctx = web_ctx(admin)
      result = invite(ctx:)
      expect(result).to be_success
      invited = result.value[:user]
      expect(invited).to have_attributes(login: "global.auditor@example.org", status: "invited", identity_verified_by: admin.id)
      expect(global_role_codes(invited)).to eq(%w[AUDIT_GLOBAL])
      expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action))
        .to eq(%w[user.invite user.identity_verify role_assignment.grant])
      expect(sent_mails.map { _1[:subject] }).to include("[EDC] アカウントの招待")
      expect(Identity::Invitation.resend(web_ctx(user), study: nil, user: invited).code).to eq(:PERMISSION_DENIED)
      expect(Identity::Invitation.resend(web_ctx(admin), study: nil, user: invited)).to be_success

      sent_mails
      again = invite(email: user.email, role: roles.values_at("STUDY_ADMIN", "LIBRARY_MGR"))
      expect(again.value).to include(user:, invited: false)
      expect(global_role_codes(user)).to eq(%w[LIBRARY_MGR STUDY_ADMIN])
      expect(sent_mails.select { _1[:to] == user.email }.map { _1[:subject] }).to eq([ "[EDC] 管理者権限が付きました" ])
    end
  end
end
