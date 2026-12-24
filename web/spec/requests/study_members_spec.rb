# frozen_string_literal: true

require "rails_helper"

# 試験の利用者の画面（DS-02 9 章）を施設に限った利用者の管理（標準では PI。2026-12-16 のユーザーの決定）で開く:
# その施設の施設単位のロールの付与だけを見て、招待の欄のロール・施設もそれだけ。施設を限らない付与（DM）は試験のすべて
RSpec.describe "試験の利用者の画面（施設に限った利用者の管理）", type: :request do
  let!(:study) { create_study! }
  let!(:site_a) { create_site!(study) }
  let!(:site_b) { create_site!(study) }
  let!(:pi_role) do
    create_role!(study, code: "PI", permissions: %w[study.read data.entry form.sign user.manage], site_scoped: true)
  end
  let!(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
  let!(:dm_role) { create_role!(study, code: "DM", permissions: %w[study.read user.manage]) }
  let!(:monitor_role) { create_role!(study, code: "MONITOR", permissions: %w[study.read sdv.record]) }
  let(:dm) { create_user! }
  let(:pi) { create_user! }
  let!(:crc_a) { grant!(create_user!, crc_role, site_id: site_a) }
  let!(:crc_b) { grant!(create_user!, crc_role, site_id: site_b) }
  let!(:monitor_a) { grant!(create_user!, monitor_role, site_id: site_a) }

  before do
    https!
    grant!(dm, dm_role)
    @pi_a = grant!(pi, pi_role, site_id: site_a)
  end

  def sign_in(user)
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def labels(key) = inertia.props[key].map { _1[:label] }
  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  it "PI: その施設の施設単位のロールの付与だけ。招待のロールは施設単位、施設は自分の施設だけ。ほかの付与の取り消しは 404",
     urs: "URS-USR-007" do
    sign_in(pi)
    get study_members_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(inertia.props[:site_limited]).to be(true)
    expect(inertia.props[:members].map { _1[:id] }).to contain_exactly(crc_a.id, @pi_a.id)
    expect(labels(:roles)).to eq([ "CRC（CRC）", "PI（PI）" ])
    expect(inertia.props[:sites].map { _1[:value] }).to eq([ site_a.to_s ])
    expect(nav_keys).to include("members")
    expect(nav_keys).not_to include("requests") # ユーザーの一括の申請は施設を限った user.manage では決められない（2026-12-16）

    post revoke_study_member_path(study.id, crc_b.id), params: { reason: "異動" }
    expect(response).to have_http_status(:not_found)
    post revoke_study_member_path(study.id, crc_a.id), params: { reason: "異動" }
    expect(response).to redirect_to(study_members_path(study.id))
    expect(flash[:notice]).to eq(I18n.t("members.revoked"))
  end

  it "DM が範囲「試験」の権限を持つロールを施設を選んで招待すると断り、何も作らない（DS-01 5.1。2026-12-21）",
     urs: %w[URS-USR-002 URS-USR-007] do
    stat = create_role!(study, code: "STAT", permissions: %w[study.read export.blinded])
    sign_in(dm)
    post study_members_path(study.id), params: { email: "new.stat@example.org", name_ja: "架空 統計", role_id: stat.id,
                                                 site_id: site_a, verification_method: "photo_id" }
    expect(response).to redirect_to(study_members_path(study.id))
    expect(flash[:alert]).to eq("ロール STAT には施設を限ると効かない権限（「盲検のままエクスポートする」）があるため、" \
                                "施設を限って付与できません。全施設で付与します。")
    expect(User.find_by(email: "new.stat@example.org")).to be_nil
    expect(sent_mails).to be_empty
  end

  it "DM: 試験のすべての付与・ロール・施設" do
    sign_in(dm)
    get study_members_path(study.id)
    expect(inertia.props[:site_limited]).to be(false)
    expect(inertia.props[:members].size).to eq(5)
    expect(labels(:roles)).to eq([ "CRC（CRC）", "DM（DM）", "MONITOR（MONITOR）", "PI（PI）" ])
    expect(inertia.props[:sites].map { _1[:value] }).to contain_exactly(site_a.to_s, site_b.to_s)
    expect(nav_keys).to include("members", "requests") # 試験全体の user.manage はユーザーの一括の申請を決められる（2026-12-16）
  end
end
