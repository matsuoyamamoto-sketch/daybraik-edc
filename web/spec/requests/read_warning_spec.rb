# frozen_string_literal: true

require "rails_helper"

# MCP の 1 日の読み取りの警告の目安（DS-08 7 章 6・7。OI-B23・B25）
RSpec.describe "MCP の読み取りの警告の目安", type: :request, urs: %w[URS-AI-006 URS-MCP-008] do
  let!(:study) { create_study! }
  let(:lead) { create_user!.tap { grant!(_1, create_role!(study, code: "LEAD_DM", permissions: %w[study.read alert.receive])) } }
  let(:dm) { create_user!.tap { grant!(_1, create_role!(study, code: "DM", permissions: %w[study.read data.view])) } }

  before { https! }

  def sign_in(user)
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def current = read_scope(study) { Study.find(study.id) }

  def change!(limit, reason: "症例の多い試験のため", version: current.lock_version)
    post study_read_warning_path(study.id), params: { limit:, reason:, lock_version: version }
  end

  it "警告を受け取る人が理由を付けて変え、監査証跡に残る" do
    sign_in(lead)
    get study_path(study.id)
    expect(inertia.props[:read_warning]).to include(limit: 500, editable: true)
    change!("1200")
    expect(response).to redirect_to(study_path(study.id))
    expect(flash[:notice]).to eq(I18n.t("studies.read_warning.saved"))
    expect(current.mcp_daily_read_warn).to eq(1200)
    event = audit_events(study.id).find { _1.action == "study.update" }
    expect(event).to have_attributes(old_value: { "mcp_daily_read_warn" => 500 }, new_value: { "mcp_daily_read_warn" => 1200 },
                                     reason: "症例の多い試験のため", actor_id: lead.id)
  end

  it "データを読む DM には欄を出さず、変えられない" do
    sign_in(dm)
    get study_path(study.id)
    expect(inertia.props[:read_warning]).to be_nil
    change!("1200")
    expect(response).to have_http_status(:forbidden)
    expect(current.mcp_daily_read_warn).to eq(500)
  end

  it "範囲の外・整数でない値・理由なし・同じ値・古い画面からは変えられない" do
    sign_in(lead)
    [ %w[0 理由を書いた], %w[100001 理由を書いた], %w[12.5 理由を書いた], [ "", "理由を書いた" ], [ "600", "短い" ], %w[500 理由を書いた] ].each do |limit, reason|
      change!(limit, reason:)
      expect(flash[:alert]).to be_present
    end
    change!("600", version: current.lock_version + 1)
    expect(flash[:alert]).to eq(I18n.t("errors.codes.STALE_OBJECT"))
    expect(current.mcp_daily_read_warn).to eq(500)
    expect(audit_events(study.id).map(&:action)).not_to include("study.update")
  end

  it "毎日の掃除が、すべての試験の作業表の処理を呼ぶ。1 試験の誤りで止めない" do
    other = create_study!
    allow(Audit::ChainVerify).to receive(:study_ids).and_return([ study.id, 0, other.id ])
    result = Mcp::ReadCounts.prune!
    expect(result).to include(rows: 0)
    expect(result[:studies] + result[:failed]).to eq(3)
    expect(result[:studies]).to be >= 2
  end
end
