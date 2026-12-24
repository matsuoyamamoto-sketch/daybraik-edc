# frozen_string_literal: true

require "rails_helper"

# KRI の CSV の値の形（DS-12 10 章。15-7）: DB と同じ桁（率は小数 3 桁、100 件あたりは 2 桁、日数は 1 桁）、数は整数、
# 中央値の数は半端なら小数（1.5）、値がなければ空
RSpec.describe Kri::Stats do
  it "CSV の値は DB と同じ桁にする" do
    expect(described_class.text("missing_form_rate", 0.4)).to eq("0.400")
    expect(described_class.text("queries_per_100", 12.5)).to eq("12.50")
    expect(described_class.text("median_answer_days", 2.0)).to eq("2.0")
    expect(described_class.text("subjects", 3)).to eq("3")
    expect(described_class.text("deviations", 1.0)).to eq("1")
    expect(described_class.text("deviations", 1.5)).to eq("1.5")
    expect(described_class.text("missing_form_rate", nil)).to be_nil
  end
end
