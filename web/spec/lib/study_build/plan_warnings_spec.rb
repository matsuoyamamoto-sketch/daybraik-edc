# frozen_string_literal: true

require "rails_helper"

# plan の警告を、今回の変更で増えた警告と前の改訂からある警告に分ける（画面編集の確かめの窓・取り込みの確認画面。
# 2026-12-12 のユーザーの選択）。情報（EC テストの「OK」など）は出さない
RSpec.describe StudyBuild::PlanWarnings do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:yaml) { sample_yaml(study.oid) }
  let(:no_source) { mutate_yaml(yaml) { |s| s["forms"].find { _1["oid"] == "VS" }.delete("source") } }

  it "基準の改訂がなければすべて増えた警告。情報は出さない" do
    plan = plan_spec(web_ctx(dm), study, yaml)
    expect(plan.warnings.map(&:severity)).to include("warning", "info")
    split = described_class.split(plan)
    expect(split).to include(base: false, existing: [])
    expect(split[:new].size).to eq(plan.warnings.count { _1.severity == "warning" })
    expect(split[:new].map { _1[:message] }).not_to include(a_string_starting_with("OK"))
  end

  it "前の改訂からある警告と増えた警告に分ける（前の改訂に残した警告が古い文でも、検査の警告は今の検査で前からあるとわかる）" do
    apply_spec!(web_ctx(dm), study, yaml)
    plan = plan_spec(web_ctx(dm), study, no_source, base: 1)
    split = described_class.split(plan)
    expect(split[:base]).to be(true)
    expect(split[:new]).to eq([ { path: "forms/VS", message: "出典（source）がありません（URS-PRT-003）" } ])
    expect(split[:existing]).not_to be_empty
    expect(split[:existing].map { _1[:message] }).not_to include(a_string_starting_with("OK"))

    allow(plan.base).to receive(:warnings).and_return([ { "severity" => "warning", "path" => "forms/AE", "message" => "古い文" } ])
    stored_lost = described_class.split(plan)
    expect(stored_lost[:existing].map { _1[:message] }).to include(a_string_starting_with("AI 生成（origin: ai）の要素が 1 件"))
    expect(stored_lost[:new].map { _1[:path] }).to include("forms/VS")

    # 除く文（画面編集の窓は未レビューの数を別に出す）
    unreviewed = I18n.t("study_build.plan.unreviewed", count: plan.unreviewed)
    expect(described_class.split(plan, except: [ unreviewed ]).values_at(:new, :existing).flatten.map { _1[:message] }).not_to include(unreviewed)
  end
end
