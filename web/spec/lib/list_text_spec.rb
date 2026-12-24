# frozen_string_literal: true

require "rails_helper"

# 画面に出す文の区切りと括弧（ListText。2026-12-21 のユーザーの決定）: 日本語は「・」「、」と全角の括弧、英語は ", " と半角の括弧
RSpec.describe ListText do
  it "日本語は「・」「、」と全角の括弧", urs: "URS-I18N-001" do
    I18n.with_locale(:ja) do
      expect(described_class.join(%w[A B C])).to eq("A・B・C")
      expect(described_class.join(%w[A B], :comma)).to eq("A、B")
      expect(described_class.paren("x")).to eq("（x）")
    end
  end

  it "英語は「, 」と半角の括弧（前に空白）", urs: "URS-I18N-001" do
    I18n.with_locale(:en) do
      expect(described_class.join(%w[A B C])).to eq("A, B, C")
      expect(described_class.join(%w[A B], :comma)).to eq("A, B")
      expect(described_class.paren("x")).to eq(" (x)")
      expect(described_class.join([ "Screen", "Human" ]).then { "Name#{described_class.paren(_1)}" }).to eq("Name (Screen, Human)")
    end
  end
end
