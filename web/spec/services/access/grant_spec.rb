# frozen_string_literal: true

require "rails_helper"

# ロールの付与（DS-01 5.5・5.6）
RSpec.describe Access::Grant do
  let!(:study) { create_study! }
  let(:manager) { create_user! }
  let(:member) { create_user! }
  let(:dm_role) { create_role!(study, code: "DM", permissions: %w[study.read data.view query.raise spec.define]) }
  let(:lead_role) { create_role!(study, code: "LEAD_DM", permissions: %w[study.read release.approve]) }
  let(:stat_role) { create_role!(study, code: "STAT_UNBLINDED", permissions: %w[study.read rand.unblinded_view]) }
  let(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }

  before { grant!(manager, create_role!(study, code: "USER_MGR", permissions: %w[study.read user.manage])) }

  def call(role, who: manager, target: member, site_id: nil)
    described_class.call(web_ctx(who), study:, user: target, role:, site_id:, reason: "体制表の更新")
  end

  it "付与し、監査証跡（試験の区画）とアクセスログ permission_change に残す", urs: %w[URS-USR-007 URS-AUD-007] do
    result = call(dm_role)
    expect(result).to be_success
    ev = audit_events(study.id).sole
    expect(ev).to have_attributes(action: "role_assignment.grant", actor_id: manager.id, target_type: "role_assignment",
                                  target_id: result.value.id, target_ref: "#{study.oid}/#{member.login}/DM",
                                  reason: "体制表の更新")
    expect(ev.new_value).to eq({ "user" => member.login, "role" => "DM", "site_id" => nil })
    log = access_logs(study_id: study.id).sole
    expect(log).to have_attributes(event: "permission_change", actor_id: manager.id, request_id: ev.request_id)
    expect(log.filters).to include("op" => "grant", "role" => "DM")
    expect(Access::Policy.allowed?(web_ctx(member), "query.raise", study:)).to be(true)
  end

  it "user.manage がなければ PERMISSION_DENIED、試験に付与がなければ NOT_FOUND", urs: "URS-USR-003" do
    expect(call(dm_role, who: member).code).to eq(:NOT_FOUND)
    grant!(member, create_role!(study, code: "READER", permissions: %w[study.read]))
    expect(call(dm_role, who: member, target: create_user!).code).to eq(:PERMISSION_DENIED)
  end

  context "職務分離（DS-01 5.5）" do
    it "定義の作成者（spec.define）に公開の承認（release.approve）を足せない", urs: "URS-REL-004" do
      expect(call(dm_role)).to be_success
      result = call(lead_role)
      expect(result.code).to eq(:SOD_VIOLATION)
      expect(result.message).to include("定義の作成者と公開の承認者を分ける")
      expect(audit_events(study.id).map(&:action)).to eq([ "role_assignment.grant" ])
    end

    it "非盲検の担当者をデータの入力から外す（ロールを分けても回避できない）", urs: "URS-RND-008" do
      site_id = create_site!(study)
      expect(call(crc_role, site_id:)).to be_success
      result = call(stat_role)
      expect(result.code).to eq(:SOD_VIOLATION)
      expect(result.message).to include("非盲検の担当者をデータの入力・確認から外す")
    end

    it "別の人なら持てる" do
      expect(call(dm_role)).to be_success
      expect(call(lead_role, target: create_user!)).to be_success
    end
  end

  context "施設単位のロールと試験全体の付与（DS-01 5.5。2026-12-16 のユーザーの決定）" do
    let(:site_id) { create_site!(study) }
    let(:office_role) { create_role!(study, code: "STUDY_OFFICE", permissions: %w[study.read query.read kri.read]) }

    it "施設単位のロールの人に試験全体のロールを足せず、試験全体のロールの人に施設単位のロールを足せない", urs: "URS-USR-010" do
      expect(call(crc_role, site_id:)).to be_success
      result = call(dm_role)
      expect(result.code).to eq(:SOD_VIOLATION)
      expect(result.message).to include("施設単位のロール")
      expect(result.details[:rules].map { _1["reason"] }).to eq([ "施設の担当者に試験全体の管理・承認を兼ねさせない" ])

      other = create_user!
      expect(call(lead_role, target: other)).to be_success
      expect(call(crc_role, target: other, site_id:).code).to eq(:SOD_VIOLATION)
      expect(audit_events(study.id).map(&:action)).to eq(%w[role_assignment.grant role_assignment.grant])
    end

    it "見るだけのロール（研究事務局）は施設単位のロールと兼ねられる（どちらの順でも）", urs: "URS-USR-010" do
      expect(call(crc_role, site_id:)).to be_success
      expect(call(office_role)).to be_success
      other = create_user!
      expect(call(office_role, target: other)).to be_success
      expect(call(crc_role, target: other, site_id:)).to be_success
    end

    it "施設を限って付与したロール（施設のモニター）と、取り消した付与は数えない" do
      site_mon = create_role!(study, code: "SITE_MON", permissions: %w[study.read data.view query.raise sdv.record])
      expect(call(crc_role, site_id:)).to be_success
      expect(call(site_mon, site_id: create_site!(study))).to be_success

      other = create_user!
      granted = call(crc_role, target: other, site_id:).value
      expect(Access::Revoke.call(web_ctx(manager), study:, assignment: granted, reason: "施設の担当を外れたため")).to be_success
      expect(call(dm_role, target: other)).to be_success
    end
  end

  it "施設単位のロールは施設を指定する" do
    expect(call(crc_role).code).to eq(:INVALID_INPUT)
  end

  # 範囲が「試験」の権限は施設を限った付与では効かないため、そのロールは施設を限って付与できない（DS-01 5.1。2026-12-21 の
  # ユーザーの決定。前は通り、Ruby の判定で試験の全体に効いていた）
  it "範囲「試験」の権限を持つロールは施設を限って付与できない（全施設なら付与できる）", urs: %w[URS-USR-002 URS-USR-003] do
    site_id = create_site!(study)
    monitor = create_role!(study, code: "MONITOR", permissions: %w[study.read data.view sdv.record kri.read])
    result = call(monitor, site_id:)
    expect(result.code).to eq(:INVALID_INPUT)
    expect(result.message).to eq("ロール MONITOR には施設を限ると効かない権限（「施設別の KRI を見る」）があるため、" \
                                 "施設を限って付与できません。全施設で付与します。")
    wide = create_role!(study, code: "WIDE", permissions: %w[study.read spec.define kri.read audit.read export.blinded])
    expect(call(wide, site_id:).message)
      .to include("（「試験定義を作る・変える」、「施設別の KRI を見る」、「監査証跡を見る・出力する」、ほか 1 件）")
    english = I18n.with_locale(:en) { call(wide, site_id:) }
    expect(english.message).to include("(Create and change the study definition, View site KRIs, View and export the audit trail, 1 more)")
    expect(audit_events(study.id)).to be_empty
    expect(setup_scope([ study.id ]) { RoleAssignment.where(study_id: study.id, user_id: member.id).count }).to eq(0)
    expect(Access::Policy.allowed?(web_ctx(member), "kri.read", study:)).to be(false)

    expect(call(monitor)).to be_success
    expect(Access::Policy.allowed?(web_ctx(member), "kri.read", study:)).to be(true)
    # 権限がすべて範囲「試験・施設」なら施設を限って付与できる（施設のモニター）
    site_mon = create_role!(study, code: "SITE_MON", permissions: %w[study.read data.view sdv.record])
    expect(call(site_mon, site_id:, target: create_user!)).to be_success
  end

  it "同じ付与を重ねられない" do
    expect(call(dm_role)).to be_success
    expect(call(dm_role).code).to eq(:STATE_CONFLICT)
  end

  it "使用終了のロールは付与できない" do
    role_id = dm_role.id
    setup_scope([ study.id ]) { Role.find(role_id).update!(active: false) }
    expect(call(role_id).code).to eq(:STATE_CONFLICT)
  end
end
