# frozen_string_literal: true

require "rails_helper"

# 試験のロールの付与の取り消し（DS-01 5.6。2026-12-14 に管理者権限の画面と同じ段階で作った）
RSpec.describe Access::Revoke do
  let!(:study) { create_study! }
  let(:manager) { create_user! }
  let(:member) { create_user! }
  let(:mgr_role) { create_role!(study, code: "USER_MGR", permissions: %w[study.read user.manage]) }
  let(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
  let!(:site_id) { create_site!(study) }
  let!(:mine) { grant!(manager, mgr_role) }

  def call(assignment, ctx: web_ctx(manager), reason: "異動")
    described_class.call(ctx, study:, assignment:, reason:)
  end

  def row(assignment) = setup_scope([ study.id ]) { RoleAssignment.find(assignment.id) }

  it "取り消す: 理由が要り、行を残して監査証跡（試験の区画）とアクセスログに残す。権限は次の要求から効かない",
     urs: %w[URS-USR-007 URS-AUD-007] do
    assignment = grant!(member, crc_role, site_id:)
    expect(Access::Policy.allowed?(web_ctx(member), "data.entry", study:, site: site_id)).to be(true)
    expect(call(assignment, reason: " ").code).to eq(:REASON_REQUIRED)
    expect(call(assignment, ctx: web_ctx(member)).code).to eq(:PERMISSION_DENIED)
    expect(call(assignment, ctx: web_ctx(create_user!)).code).to eq(:NOT_FOUND)

    ctx = web_ctx(manager)
    expect(call(assignment, ctx:)).to be_success
    expect(row(assignment)).to have_attributes(revoked_by: manager.id, revoke_reason: "異動")
    ev = audit_events(study.id, request_id: ctx.request_id).sole
    expect(ev).to have_attributes(action: "role_assignment.revoke", actor_id: manager.id, reason: "異動",
                                  target_ref: "#{study.oid}/#{member.login}/CRC")
    expect(ev.new_value).to eq({ "user" => member.login, "role" => "CRC", "site_id" => site_id, "revoked" => true })
    expect(access_logs(study_id: study.id, request_id: ctx.request_id).sole.filters).to include("op" => "revoke", "role" => "CRC")
    expect(Access::Policy.allowed?(web_ctx(member), "data.entry", study:, site: site_id)).to be(false)
    expect(call(assignment).code).to eq(:STATE_CONFLICT)

    other_study = create_study!
    grant!(manager, create_role!(other_study, code: "USER_MGR", permissions: %w[study.read user.manage]))
    expect(described_class.call(web_ctx(manager), study: other_study, assignment: mine, reason: "誤り").code).to eq(:NOT_FOUND)
  end

  it "終了していない試験では、利用者の管理を持つ最後の付与は取り消せない（自分の付与は取り消せる。終了の後は止めない）",
     urs: "URS-USR-007" do
    result = call(mine)
    expect(result.code).to eq(:STATE_CONFLICT)
    expect(result.message).to include("最後の人")
    grant!(create_user!(status: "invited"), mgr_role)
    expect(call(mine).code).to eq(:STATE_CONFLICT)

    other = create_user!
    theirs = grant!(other, mgr_role)
    expect(call(mine)).to be_success
    expect(call(theirs, ctx: web_ctx(other)).code).to eq(:STATE_CONFLICT)

    # 終了の後は最後の付与も取り消せる（DS-13 決定 21。作成中・削除の途中の止めは DB の edc_study_open_guard）
    allow_any_instance_of(Study).to receive(:closed?).and_return(true) # rubocop:disable RSpec/AnyInstance
    expect(call(theirs, ctx: web_ctx(other))).to be_success
  end
end
