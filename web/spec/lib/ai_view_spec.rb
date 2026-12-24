# frozen_string_literal: true

require "rails_helper"

# AI ビュー変換（DS-08 8 章、MCP 設計書 6 章）。参照実装 mcp/tools/ai_view.py と共通のテストベクトル
# （mcp/tests/ai_view_cases.yaml）の全ケースで同じ結果になること（DS-08 12 章の差分テスト。OQ の合格基準）
RSpec.describe AiView::Transform do
  cases = YAML.safe_load_file(Rails.root.join("../mcp/tests/ai_view_cases.yaml"), permitted_classes: [], aliases: false)

  it "テストベクトルのケースがそろっている（値 33・起点 5・クエリ文 11）" do
    expect([ cases["value_cases"].size, cases["anchor_cases"].size, cases["query_text_cases"].size ]).to eq([ 33, 5, 11 ])
  end

  describe "起点（MCP 設計書 6.1）", urs: %w[URS-MCP-007 URS-AI-002] do
    cases["anchor_cases"].each do |c|
      it c["name"] do
        anchor, basis = described_class.resolve_anchor(c["study_ai"], c["has_randomization"], c["values"])
        expect({ "anchor" => anchor&.iso8601, "basis" => basis }).to eq(c["expect"])
      end
    end
  end

  describe "値の変換（MCP 設計書 6.2、6.4）", urs: %w[URS-MCP-007 URS-AI-002] do
    cases["value_cases"].each do |c|
      it c["name"] do
        anchor = c["anchor"] && Date.iso8601(c["anchor"])
        got = described_class.to_ai(c["value"], c["item"], cases["codelists"], anchor, c["lang"] || "ja", c["state"] || "value")
        expect(got).to eq(c["expect"])
      end
    end
  end

  describe "クエリ文の検査（query_draft_plan の除外理由）", urs: "URS-AI-002" do
    cases["query_text_cases"].each do |c|
      it c["name"] do
        expect(described_class.check_query_text(c["text"], c["blinded"], c["arm_terms"])).to eq(c["expect"])
      end
    end
  end

  describe "DB の値の型（DS-05 5.1）" do
    it "整数・実数は数、複数選択はコードの配列、そのほかは文字列のまま" do
      expect(described_class.stored_value({ "data_type" => "integer" }, "120")).to eq(120)
      expect(described_class.stored_value({ "data_type" => "float" }, "65.20")).to eq(65.2)
      expect(described_class.stored_value({ "data_type" => "multi_choice" }, "LUNG,LIVER")).to eq(%w[LUNG LIVER])
      expect(described_class.stored_value({ "data_type" => "date" }, "2027-01-10")).to eq("2027-01-10")
      expect(described_class.stored_value({ "data_type" => "integer" }, nil)).to be_nil
    end

    it "全角の数字・空白も Python と同じく伏せる（(?u)）" do
      expect(described_class.scrub("カルテ番号 １２３４５６７")).to eq("カルテ番号 [番号]")
    end
  end
end
