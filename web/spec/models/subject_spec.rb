# frozen_string_literal: true

require "rails_helper"

# 症例の状態の選択肢（DS-05 4 章・4.2）: 訂正で戻す状態は治療終了日・割付日で決まり、observation_end のある試験（by_form）では
# 完了・中止とその訂正を画面に出さない（観察終了のフォームの入力完了で変わる）
RSpec.describe Subject do
  let(:day) { Date.new(2026, 12, 1) }

  it "訂正は治療終了日があれば治療終了（観察中）、割付日があれば割付済み、なければ組み入れに戻す" do
    expect(described_class.new(status: "completed", treatment_ended_on: day, randomized_on: day).transitions).to eq(%w[treatment_ended])
    expect(described_class.new(status: "discontinued", randomized_on: day).transitions).to eq(%w[randomized])
    expect(described_class.new(status: "completed").transitions).to eq(%w[enrolled])
    expect(described_class.new(status: "screen_failed").transitions).to eq(%w[screening])
    expect(described_class.new(status: "treatment_ended", treatment_ended_on: day).transitions).to eq(%w[completed discontinued])
  end

  it "observation_end のある試験では、完了・中止とその訂正を選択肢に出さない（スクリーニング脱落は画面のまま）" do
    expect(described_class.new(status: "treatment_ended", treatment_ended_on: day).transitions(by_form: true)).to eq([])
    expect(described_class.new(status: "enrolled").transitions(by_form: true)).to eq([])
    expect(described_class.new(status: "completed", treatment_ended_on: day).transitions(by_form: true)).to eq([])
    expect(described_class.new(status: "screening").transitions(by_form: true)).to eq(%w[enrolled screen_failed])
    expect(described_class.new(status: "screen_failed").transitions(by_form: true)).to eq(%w[screening])
  end
end
