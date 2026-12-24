# frozen_string_literal: true

require "rails_helper"

# 最初の利用者の管理者（導入の手順。bin/rails edc:admin:bootstrap。DS-14 IQ-08。2026-12-14）
RSpec.describe Identity::BootstrapAdmin do
  def run(ctx: RequestContext.system(global_read: true), email: "First.Admin@Example.org", reason: "導入（IQ）")
    described_class.call(ctx, email:, name_ja: "最初 管理者", verification_method: "photo_id", reason:)
  end

  it "システムの処理だけ。利用者の管理者がいなければ、標準の管理者権限を入れて USER_ADMIN を付けて招待する", urs: %w[URS-USR-001 URS-USR-007 URS-USR-009] do
    expect(run(ctx: web_ctx(create_user!)).code).to eq(:PERMISSION_DENIED)
    expect(run(reason: "").code).to eq(:REASON_REQUIRED)

    ctx = RequestContext.system(global_read: true)
    result = run(ctx:)
    expect(result).to be_success
    user = result.value[:user]
    expect(result.value).to include(invited: true, resent: false)
    expect(user).to have_attributes(login: "first.admin@example.org", status: "invited", invited_by: User::SYSTEM_ID)
    expect(global_role_codes(user)).to eq(%w[USER_ADMIN])
    actions = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)
    # 標準の管理者権限は開発（UAT と同じ）で 7 つ（医療機関の辞書の管理 INSTITUTION_MGR、アーカイブの管理と承認 ARCHIVE_MGR・
    # ARCHIVE_APPROVER は 2026-12-18 に足した）
    expect(actions).to eq(([ "role.create" ] * 7) + %w[user.invite user.identity_verify role_assignment.grant])
    expect(sent_mails.map { [ _1[:to], _1[:subject] ] }).to include([ "First.Admin@Example.org", "[EDC] アカウントの招待" ])

    # 招待中のまま期限が過ぎたら、同じメールでもう一度流すとリンクを送り直す。別のメールでは止まる
    again = run
    expect(again.value).to include(user:, invited: false, resent: true)
    other = run(email: "other.admin@example.org")
    expect(other.code).to eq(:STATE_CONFLICT)
    expect(other.message).to include("first.admin@example.org")
  end

  it "有効な利用者の管理者がいれば止まる（無効のアカウントは数えない）。既存のアカウントなら付与だけ", urs: %w[URS-USR-007 URS-USR-009] do
    admin = create_admin!
    expect(run.code).to eq(:STATE_CONFLICT)
    expect(run(ctx: web_ctx(admin)).code).to eq(:PERMISSION_DENIED) # 利用者の管理者でも画面からは呼べない

    setup_scope([]) { User.find(admin.id).update!(status: "disabled", disabled_at: Time.current, disabled_reason: "admin") }
    member = create_user!
    result = run(email: member.email)
    expect(result).to be_success
    expect(result.value).to include(user: member, invited: false)
    expect(global_role_codes(member)).to eq(%w[USER_ADMIN])
  end
end
