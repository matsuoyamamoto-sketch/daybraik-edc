# frozen_string_literal: true

require "rails_helper"

# MCP のツールの定義と認可の表（DS-08 2 章、6.1）。元は mcp/schema/tools.yaml の生成物（mcp/schema/generated）
RSpec.describe "MCP の定義の写し" do
  let(:generated) { Rails.root.join("../mcp/schema/generated") }

  it "config/mcp の tools.<env>.json・policy.json は mcp/schema/generated と同じ（元を直したら写しも直す）" do
    %w[tools.uat.json tools.production.json policy.json].each do |name|
      expect(JSON.parse(Rails.root.join("config/mcp", name).read)).to eq(JSON.parse(generated.join(name).read)), name
    end
  end

  # すべてのツールを RSpec で呼ぶ（OQ-MCP-02。2026-12-18 の点検で、作っていない利用者の道具が見つかったため足し、
  # 段階 17 の 17-2 で利用者の道具を作って、除く一覧をなくした）。ハンドラのないツールも残さない
  it "tools.yaml のすべてのツールは、ハンドラがあり、どこかの RSpec で名前を指定して呼んでいる", urs: %w[URS-MCP-006] do
    names = YAML.safe_load(Rails.root.join("../mcp/schema/tools.yaml").read).fetch("tools").map { _1.fetch("name") }
    specs = Rails.root.glob("spec/**/*_spec.rb").map(&:read).join("\n")
    called = names.select { |n| specs.match?(/["']#{n}["']/) }
    expect(names - called).to eq([])
    expect(names - Mcp::Tools::REGISTRY.keys).to eq([])
  end

  it "DB の mcp_plan_tools は policy.json の plan・apply の行と同じ", urs: %w[URS-MCP-004 URS-MCP-005] do
    tools = Mcp::Policy.policy.fetch("tools")
    expected = tools.select { |_, t| t["kind"] == "plan" }.map do |name, t|
      apply = tools.find { |_, a| a["plan"] == name }&.first
      [ name, apply, t["permission"], t.dig("envs", "uat"), t.dig("envs", "production") ]
    end
    rows = ApplicationRecord.lease_connection.select_rows(
      "SELECT tool, apply_tool, permission, effect_uat, effect_production FROM mcp_plan_tools ORDER BY tool"
    )
    expect(rows).to eq(expected.sort)
  end

  it "作ったツールはすべて定義と認可の表にあり、ハンドラが応答の形に合う名前で登録されている" do
    expect(Mcp::Tools::REGISTRY.keys - Mcp::Policy.tools.keys).to eq([])
    expect(Mcp::Tools::REGISTRY.keys.map { Mcp::Policy.tool(_1).definition }).to all(be_present)
  end

  it "スコープの表示名がすべてある（同意の画面）" do
    Mcp::Policy.scopes.each do |scope|
      %i[ja en].each { |locale| expect(I18n.t("oauth.scopes.#{scope}", locale:, raise: true)).to be_present }
    end
  end
end
