# frozen_string_literal: true

require "rails_helper"

# 施設に限った利用者の管理（2026-12-16 のユーザーの決定。DS-01 5.6、DS-02 9 章）: user.manage を施設に限って付与された人
# （標準では PI）は、その施設の施設単位のロールだけを招待・付与・取り消し・再送でき、ほかの付与はないものとして扱う
RSpec.describe Access::ManagedSites do
  let!(:study) { create_study! }
  let!(:site_a) { create_site!(study) }
  let!(:site_b) { create_site!(study) }
  let(:pi_role) do
    create_role!(study, code: "PI", permissions: %w[study.read data.entry form.sign user.manage], site_scoped: true)
  end
  let(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
  let(:dm_role) { create_role!(study, code: "DM", permissions: %w[study.read user.manage]) }
  let(:monitor_role) { create_role!(study, code: "MONITOR", permissions: %w[study.read sdv.record]) }
  let(:dm) { create_user! }
  let(:pi) { create_user! }
  let(:member) { create_user! }

  before do
    grant!(dm, dm_role)
    @own = grant!(pi, pi_role, site_id: site_a)
  end

  def grant(role, site_id:, who: pi, target: member)
    Access::Grant.call(web_ctx(who), study:, user: target, role:, site_id:, reason: "体制表の更新")
  end

  def revoke(assignment, who: pi) = Access::Revoke.call(web_ctx(who), study:, assignment:, reason: "異動")

  def invite(role, site_id:, email: "new.crc@example.org", who: pi)
    Identity::Invite.call(web_ctx(who), study:, email:, name_ja: "新 CRC", role:, site_id:, verification_method: "staff_directory")
  end

  it "範囲: 施設を限った付与はその施設の ID、施設を限らない付与は nil、付与がなければ空" do
    ids = ->(who) { setup_scope([ study.id ]) { described_class.site_ids(web_ctx(who), study.id) } }
    expect(ids.call(pi)).to eq([ site_a ])
    expect(ids.call(dm)).to be_nil
    expect(ids.call(member)).to eq([])
  end

  it "付与: その施設の施設単位のロール（責任医師の交代も）だけ。ほかの施設・試験全体のロールは PERMISSION_DENIED",
     urs: %w[URS-USR-002 URS-USR-007] do
    expect(grant(crc_role, site_id: site_a)).to be_success
    expect(grant(pi_role, site_id: site_a, target: create_user!)).to be_success
    expect(audit_events(study.id).map(&:action)).to eq(%w[role_assignment.grant role_assignment.grant])

    denied = grant(crc_role, site_id: site_b, target: create_user!)
    expect(denied.code).to eq(:PERMISSION_DENIED)
    expect(denied.message).to eq(I18n.t("access.grant.site_manager_only"))
    expect(grant(monitor_role, site_id: site_a, target: create_user!).code).to eq(:PERMISSION_DENIED)
    expect(grant(dm_role, site_id: nil, target: create_user!).code).to eq(:PERMISSION_DENIED)
    # 施設を限らない付与（DM）は今のまま、どの施設・ロールも
    expect(grant(monitor_role, site_id: site_b, who: dm, target: create_user!)).to be_success
    expect(grant(dm_role, site_id: nil, who: dm, target: create_user!)).to be_success
  end

  it "取り消し: その施設の施設単位のロールの付与だけ（自分の付与も）。ほかは NOT_FOUND", urs: "URS-USR-007" do
    crc_b = grant!(create_user!, crc_role, site_id: site_b)
    monitor_a = grant!(create_user!, monitor_role, site_id: site_a)
    dm_assignment = grant!(create_user!, dm_role)
    [ crc_b, monitor_a, dm_assignment ].each { expect(revoke(_1).code).to eq(:NOT_FOUND) }
    expect(audit_events(study.id)).to be_empty

    expect(revoke(grant!(member, crc_role, site_id: site_a))).to be_success
    other_pi = grant!(create_user!, pi_role, site_id: site_a)
    expect(revoke(other_pi)).to be_success
    expect(revoke(crc_b, who: dm)).to be_success
    expect(revoke(@own)).to be_success
  end

  it "施設に限った user.manage の付与は、利用者を管理する最後の人の数に入れず、その取り消しも止めない", urs: "URS-USR-007" do
    lone = create_study!
    site = create_site!(lone)
    role = create_role!(lone, code: "PI", permissions: %w[study.read form.sign user.manage], site_scoped: true)
    grant!(pi, role, site_id: site)
    other = grant!(create_user!, role, site_id: site)
    expect(Access::Revoke.call(web_ctx(pi), study: lone, assignment: other, reason: "交代")).to be_success
  end

  it "招待: その施設の施設単位のロールだけ。断ったときはアカウントも作らない。本人確認は招待した PI の記録", urs: "URS-USR-001" do
    result = invite(crc_role, site_id: site_a)
    expect(result).to be_success
    expect(result.value[:user]).to have_attributes(status: "invited", identity_verified_by: pi.id,
                                                   identity_verification_method: "staff_directory")

    [ [ crc_role, site_b ], [ monitor_role, site_a ], [ dm_role, nil ] ].each_with_index do |(role, site_id), i|
      email = "denied#{i}@example.org"
      expect(invite(role, site_id:, email:).code).to eq(:PERMISSION_DENIED)
      expect(User.find_by_login(email)).to be_nil
    end
  end

  it "招待の再送: その施設の施設単位のロールの付与のある人だけ（ほかは NOT_FOUND）" do
    at_a = invite(crc_role, site_id: site_a).value[:user]
    at_b = invite(crc_role, site_id: site_b, email: "site.b@example.org", who: dm).value[:user]
    monitor = invite(monitor_role, site_id: site_a, email: "monitor@example.org", who: dm).value[:user]
    expect(Identity::Invitation.resend(web_ctx(pi), study:, user: at_a)).to be_success
    expect(Identity::Invitation.resend(web_ctx(pi), study:, user: at_b).code).to eq(:NOT_FOUND)
    expect(Identity::Invitation.resend(web_ctx(pi), study:, user: monitor).code).to eq(:NOT_FOUND)
    expect(Identity::Invitation.resend(web_ctx(dm), study:, user: at_b)).to be_success
  end
end
