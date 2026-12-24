# frozen_string_literal: true

require "rails_helper"

# 画面の「Claude Code を開く」と利用者のメニューの「MCP の接続」を出す人（2026-12-12 のユーザーの決定、DS-08 決定 12。段階 24-2 で
# サイドバーからヘッダーの利用者のメニューに移した）:
# AI の下書きを作れる権限（spec.define か query.draft）を持つ人だけ。試験の画面ではその試験で、ほかの画面ではどれかの試験で判定する
RSpec.describe "Claude Code を開くボタンと接続中のアプリを出す人", type: :request do
  let!(:study_a) { create_study! }
  let!(:study_b) { create_study! }
  let(:user) { builder!(study_a, permissions: %w[study.read data.view]) } # 試験 A では CRC と同じ権限

  before { https! }

  def sign_in(user)
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def ai_tools = inertia.props[:current_user]["ai_tools"]
  def nav_keys = inertia.props[:nav].flat_map { |s| s["links"].map { _1["key"] } }
  def menu = inertia.props[:current_user]["menu"]

  it "AI の下書きの権限がどの試験にもなければ出さない", urs: "URS-MCP-001" do
    sign_in(user)
    get root_path
    expect(ai_tools).to be(false)
    expect(menu).to eq("account" => account_path, "connections" => nil)
    get study_path(study_a.id)
    expect(ai_tools).to be(false)
    expect(menu["connections"]).to be_nil
    expect(nav_keys).not_to include("connections", "account") # サイドバーには出さない（利用者のメニューだけ）
  end

  it "試験 A で CRC、試験 B で DM の人は、B の画面とほかの画面では出し、A の画面では出さない" do
    grant!(user, create_role!(study_b, code: "DM_B", permissions: %w[study.read spec.define]))
    sign_in(user)
    get root_path
    expect(ai_tools).to be(true)
    expect(menu["connections"]).to eq(connections_path)
    expect(nav_keys).not_to include("connections")
    get study_path(study_b.id)
    expect(ai_tools).to be(true)
    expect(menu["connections"]).to eq(connections_path)
    get study_path(study_a.id)
    expect(ai_tools).to be(false)
    expect(menu["connections"]).to be_nil
  end

  it "MCP を使える人には、この環境の MCP（Claude Code に登録する名前・URL・登録のコマンド）を渡す。環境ごとに名前を分ける（2026-12-13）" do
    sign_in(user)
    get root_path
    expect(inertia.props[:mcp_server]).to be_nil
    grant!(user, create_role!(study_b, code: "DM_B", permissions: %w[study.read spec.define]))
    get connections_path
    expect(inertia.props[:mcp_server]).to eq(
      "name" => "edc-dev", "url" => Mcp::Settings.resource,
      "add_command" => "claude mcp add --transport http --scope local --client-id claude-code edc-dev #{Mcp::Settings.resource}",
      "setup_command" => "powershell -ExecutionPolicy Bypass -File .\\install.ps1 -Name edc-dev -Url #{Mcp::Settings.resource}"
    )
    allow(Mcp::Settings).to receive(:env).and_return("production")
    expect(Mcp::Settings.claude_code_server_name).to eq("edc-prod")
    expect(Mcp::Settings.claude_code_add_command).to end_with(" edc-prod #{Mcp::Settings.resource}")
    allow(Mcp::Settings).to receive(:env).and_return("uat")
    expect(Mcp::Settings.claude_code_server_name).to eq("edc-uat")
  end

  it "query.draft だけでも出す" do
    grant!(user, create_role!(study_b, code: "QD_B", permissions: %w[study.read query.draft]))
    sign_in(user)
    get study_path(study_b.id)
    expect(ai_tools).to be(true)
  end
end
