# frozen_string_literal: true

require "rails_helper"

# 値の正規化と検証のうち、日付不明を許す日付（partial_date。DS-05 5.1）。spec の allow_unknown（2026-12-13 のユーザーの選択）:
# 省略時（day）は日だけ不明を許し、month_day は月も不明にできる。不明（UN）は後ろだけ
RSpec.describe DataCapture::Normalize do
  def item(allow = nil)
    spec = { "oid" => "CMSTDAT", "data_type" => "partial_date" }
    spec["allow_unknown"] = allow if allow
    DataCapture::Definition::Item.new(form_oid: "CM", group_oid: "CM_MAIN", repeating: true, oid: "CMSTDAT", spec:)
  end

  def run(raw, allow = nil) = described_class.call(item(allow), nil, raw)

  it "日まで分かる日付・日が不明（UN）の日付は、どちらの設定でも受け付け、取りうる範囲を返す" do
    [ nil, "day", "month_day" ].each do |allow|
      expect(run("2027/3/15", allow)[0].to_h).to include(value: "2027-03-15", lo: Date.new(2027, 3, 15), hi: Date.new(2027, 3, 15))
      expect(run("２０２７－０２－ＵＮ", allow)[0].to_h).to include(value: "2027-02", lo: Date.new(2027, 2, 1), hi: Date.new(2027, 2, 28))
      expect(run("2027-02", allow)[0].value).to eq("2027-02")
    end
  end

  it "省略時（day）は月を不明にできない（年だけ・UN-UN は誤り）。誤りの文も日だけの形" do
    %w[2027 2027-UN-UN 2027-un].each do |raw|
      value, error = run(raw)
      expect(value).to be_nil
      expect(error).to eq("この項目は月まで入力してください（不明にできるのは日だけです）。")
    end
    expect(run("2027-UN-UN", "day")[1]).to eq("この項目は月まで入力してください（不明にできるのは日だけです）。")
    expect(run("2027-13-01")[1]).to eq("日付を YYYY-MM-DD・YYYY-MM で入力してください（不明な日は UN）。")
  end

  it "month_day は月と日も不明にでき、年の範囲を返す。誤りの文は月日の形" do
    expect(run("2027-UN-UN", "month_day")[0].to_h).to include(value: "2027", lo: Date.new(2027, 1, 1), hi: Date.new(2027, 12, 31))
    expect(run("2027", "month_day")[0].value).to eq("2027")
    expect(run("2027-UN-15", "month_day")[1]).to eq("日付を YYYY-MM-DD・YYYY-MM・YYYY で入力してください（不明な日・月は UN）。")
    expect(run("2027-02-30", "month_day")[1]).to eq("日付を YYYY-MM-DD・YYYY-MM・YYYY で入力してください（不明な日・月は UN）。")
  end
end
