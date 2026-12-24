# frozen_string_literal: true

require "rails_helper"

# テスト用の役（DS-01 5.7。2026-12-16 のユーザーの決定）: UAT・開発で、uat.test を持つ人（標準では DM・LEAD_DM）が、
# UAT 用の施設（T01〜T03）の施設単位のロールに画面でその場で切り替えて施設の操作を試す。切り替えている間はその役の権限だけで
# 操作し、記録は本人の名前に「テスト用の役」の印が付く。テスト用の責任医師は施設の登録開始の責任医師に数える。本番環境では使えない
RSpec.describe "テスト用の役", type: :request do
  let!(:study) { create_study! }
  let!(:t01) { create_site!(study, code: "T01") }
  let!(:t02) { create_site!(study, code: "T02") }
  let!(:site_05) { create_site!(study, code: "05") }
  let!(:pi_role) do
    create_role!(study, code: "PI", permissions: %w[study.read data.entry form.sign user.manage], site_scoped: true)
  end
  let!(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
  let!(:dm_role) { create_role!(study, code: "DM", permissions: %w[study.read uat.test user.manage site.manage audit.read]) }
  let!(:office_role) { create_role!(study, code: "STUDY_OFFICE", permissions: %w[study.read]) }
  let!(:monitor_role) { create_role!(study, code: "MONITOR", permissions: %w[study.read sdv.record]) }
  let(:dm) { create_user! }
  let!(:dm_grant) { grant!(dm, dm_role) }
  let!(:crc_t01) { grant!(create_user!, crc_role, site_id: t01) }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless (@enrolled ||= Set.new).include?(user.id)
    @enrolled << user.id
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def test_role = inertia.props[:test_role]

  def audit_rows
    read_scope(study) { AuditEvent.where(study_id: study.id).order(:seq).pluck(:action, :test_role, :actor_login, :new_value) }
  end

  def session_test_assignment(user)
    Db::Scope.read(anon_ctx, studies: []) { UserSession.active.find_by!(user_id: user.id).test_assignment_id }
  end

  def switch_to(role, site)
    post study_test_role_path(study.id), params: { site_id: site, role_id: role.id }
  end

  it "uat.test を持つ人には試験の画面で UAT 用の施設と施設単位のロールの選択肢を出し、持たない人・本番環境には出さない",
     urs: %w[URS-REL-003 URS-USR-003] do
    sign_in(dm)
    get study_path(study.id)
    expect(test_role[:active]).to be_nil
    expect(test_role[:switch][:sites].map { _1[:code] }).to eq(%w[T01 T02]) # T01〜T03 だけ（施設 05 は選べない）
    expect(test_role[:switch][:roles].map { _1[:code] }).to eq(%w[PI CRC])   # 施設単位のロールだけ
    expect(test_role[:switch][:url]).to eq(study_test_role_path(study.id))

    office = create_user!
    grant!(office, office_role)
    sign_in(office)
    get study_path(study.id)
    expect(test_role).to be_nil
    switch_to(crc_role, t01)
    expect(response).to have_http_status(:forbidden)

    sign_in(dm)
    with_edc_env("production") do
      get study_path(study.id)
      expect(test_role).to be_nil
      switch_to(crc_role, t01)
      expect(response).to have_http_status(:not_found)
    end
    expect(session_test_assignment(dm)).to be_nil
  end

  it "切り替えるとその役の権限だけで操作し、記録に印が付く。やめるとふだんの権限に戻る", urs: %w[URS-USR-003 URS-AUD-002] do
    sign_in(dm)
    switch_to(pi_role, t01)
    expect(response).to redirect_to(study_path(study.id))
    expect(flash[:notice]).to include("T01", "PI")
    follow_redirect!
    expect(test_role[:active]).to include(site: "T01", role: "PI", site_id: t01, role_id: pi_role.id)
    expect(test_role[:end_url]).to eq(test_role_path)

    # PI の権限だけ（施設 T01 に限った利用者の管理。DM のふだんの権限（施設の管理）は効かない）
    get study_members_path(study.id)
    expect(inertia.props[:site_limited]).to be(true)
    get study_sites_path(study.id)
    expect(inertia.props[:urls][:new]).to be_nil
    post revoke_study_member_path(study.id, crc_t01.id), params: { reason: "異動" }
    expect(response).to redirect_to(study_members_path(study.id))

    delete test_role_path
    expect(response).to redirect_to(study_path(study.id))
    follow_redirect!
    expect(test_role[:active]).to be_nil
    expect(session_test_assignment(dm)).to be_nil
    get study_members_path(study.id)
    expect(inertia.props[:site_limited]).to be(false)
    get study_sites_path(study.id)
    expect(inertia.props[:urls][:new]).to be_present
    get audit_trails_path(study.id)
    expect(inertia.props[:page][:rows].map { [ _1[:action], _1[:test_role] ] }).to include([ "role_assignment.revoke", "T01/PI" ])

    rows = audit_rows.map { _1.first(3) }
    expect(rows).to include([ "role_assignment.test_start", nil, dm.login ], [ "role_assignment.revoke", "T01/PI", dm.login ],
                            [ "role_assignment.test_end", nil, dm.login ])
    expect(audit_rows.find { _1[0] == "role_assignment.test_start" }[3]).to eq("site" => "T01", "role" => "PI", "created" => true)
  end

  it "同じ施設・ロールの役は使い回し、別の役へはそのまま移れる。選べない施設・ロールは断る" do
    sign_in(dm)
    switch_to(crc_role, t01)
    first = session_test_assignment(dm)
    switch_to(pi_role, t02) # 切り替え中でも、ふだんの権限（uat.test）で確かめて移る
    expect(session_test_assignment(dm)).not_to eq(first)
    switch_to(crc_role, t01)
    expect(session_test_assignment(dm)).to eq(first)
    expect(audit_rows.select { _1[0] == "role_assignment.test_start" }.map { _1[3]["created"] }).to eq([ true, true, false ])

    [ [ crc_role, site_05, "invalid_choice" ], [ dm_role, t01, "invalid_choice" ], [ crc_role, nil, "choose" ] ].each do |role, site, key|
      switch_to(role, site)
      expect(response).to redirect_to(study_path(study.id))
      expect(flash[:alert]).to eq(I18n.t("access.test_role.#{key}"))
    end
    expect(session_test_assignment(dm)).to eq(first)
  end

  it "テスト用の責任医師は登録開始の責任医師に数え、付与の一覧・職務分離・取り消しには入らない" do
    sign_in(dm)
    switch_to(pi_role, t01)
    delete test_role_path
    read_scope(study) do
      expect(Sites::ListView.pi_site_ids(study.id)).to include(t01)
      expect(sql_value("SELECT study_site_has_pi($1, $2)", study.id, t01)).to be(true)
    end
    test_row = read_scope(study) { RoleAssignment.active_test.find_by!(user_id: dm.id) }

    get study_members_path(study.id)
    expect(inertia.props[:members].map { _1[:id] }).not_to include(test_row.id)
    expect(Access::Grant.call(web_ctx(dm), study:, user: dm, role: monitor_role)).to be_success # 施設単位のロールとの併用の禁止に数えない
    expect(Access::Revoke.call(web_ctx(dm), study:, assignment: test_row.id, reason: "取り消し").code).to eq(:NOT_FOUND)
    expect(Access::Policy.allowed?(web_ctx(dm), "form.sign", study:, site: t01)).to be(false) # 切り替えていなければ効かない
  end

  it "uat.test のふだんの付与がなくなると、次の要求でテスト用の役が外れる" do
    sign_in(dm)
    switch_to(crc_role, t01)
    expect(session_test_assignment(dm)).to be_present
    setup_scope([ study.id ]) { Role.find(dm_role.id).update!(permissions: %w[study.read user.manage]) }
    get study_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(test_role).to be_nil
    expect(session_test_assignment(dm)).to be_nil
    revoke!(dm_grant) # テスト用の役の行だけが残る試験は、試験スコープに入らない（付与がない試験と同じく 404）
    get study_path(study.id)
    expect(response).to have_http_status(:not_found)
  end

  it "テスト用の役は画面の人の操作の文脈だけに入れられる" do
    expect { RequestContext.mcp(actor: dm, request_id: Edc::Ids.request_id).with(test_assignment_id: 1) }.to raise_error(ArgumentError)
    expect { RequestContext.new(request_id: Edc::Ids.request_id, actor: dm, channel: "system", origin: "system", test_assignment_id: 1) }
      .to raise_error(ArgumentError)
    expect(RequestContext.web(actor: dm, request_id: Edc::Ids.request_id, test_assignment_id: 1).test_assignment_id).to eq(1)

    # 同じ要求の中でも、ふだんの文脈とテスト用の役の文脈の判定は別に覚える
    row = setup_scope([ study.id ]) do
      RoleAssignment.create!(user_id: dm.id, study_id: study.id, site_id: t01, role_id: crc_role.id, granted_by: dm.id, test: true)
    end
    real = web_ctx(dm)
    as_test = RequestContext.web(actor: dm, request_id: real.request_id, test_assignment_id: row.id)
    expect(Access::Policy.allowed?(real, "uat.test", study:)).to be(true)
    expect(Access::Policy.allowed?(as_test, "uat.test", study:)).to be(false)
    expect(Access::Policy.allowed?(as_test, "data.entry", study:, site: t01)).to be(true)
    expect(Access::Policy.allowed?(real, "data.entry", study:, site: t01)).to be(false)
  end
end
