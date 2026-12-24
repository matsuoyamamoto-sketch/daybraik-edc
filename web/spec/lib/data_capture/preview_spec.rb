# frozen_string_literal: true

require "rails_helper"

# フォームのプレビュー（DS-03 11 章、URS-REL-003。2026-12-13 のユーザーの選択）: 画面で入れた値（保存しない）で、入力の誤り・表示条件・
# 自動計算・エディットチェックの判定を返す。例の spec で確かめる
RSpec.describe DataCapture::Preview, urs: %w[URS-REL-003] do
  let(:schema) { JSON.parse(File.read(Rails.root.join("../spec/schema/study_spec.schema.json"))) }
  let(:spec) { EdcSpec::Normalize.call(SpecYaml.load_file(Rails.root.join("../spec/examples/sample_study.yaml").to_s), schema) }
  let(:defn) { DataCapture::Definition.new(spec, label: "r1") }

  def cells(**values) = values.transform_keys(&:to_s).transform_values { { "value" => _1 } }
  def check(result, oid) = result[:checks].select { _1[:oid] == oid }

  it "入力の誤り（型・許容範囲）は保存できない値として返し、評価では不明にする" do
    result = described_class.evaluate(defn, form_oid: "VS", rows: { "VS_MAIN" => [ { "key" => "1", "values" => cells(SYSBP: "350", DIABP: "x") } ] })
    expect(result[:input_errors].keys).to contain_exactly("VS_MAIN.1.SYSBP", "VS_MAIN.1.DIABP")
    expect(result).not_to have_key(:checks) # チェックは「チェックを試す」のときだけ
  end

  it "表示条件は画面の行の名前で返す（繰り返しグループは画面の順に行番号を振る）" do
    rows = { "AE_MAIN" => [ { "key" => "n1", "values" => cells(AETERM: "頭痛", AEONGO: "Y") },
                            { "key" => "n2", "values" => cells(AETERM: "発熱", AEONGO: "N") } ] }
    result = described_class.evaluate(defn, form_oid: "AE", rows:)
    expect(result[:hidden]).to include("AE_MAIN.n1.AEENDAT")
    expect(result[:hidden]).not_to include("AE_MAIN.n2.AEENDAT")
  end

  it "in_window のチェックは、評価する Visit の起点（window.anchor）を使った参照として返す（DS-05 7.2）" do
    spec["edit_checks"] += [
      { "oid" => "EC.VW.901", "target" => "SURV.SSDAT", "assert" => "in_window(SURV.SSDAT)", "message" => { "ja" => "追跡", "en" => "FU" } },
      { "oid" => "EC.VW.902", "target" => "ECOG.RSDAT", "assert" => "in_window(ECOG.RSDAT)", "message" => { "ja" => "ECOG", "en" => "ECOG" } }
    ]
    d = DataCapture::Definition.new(spec, label: "r1")
    surv = described_class.evaluate(d, form_oid: "SURV", rows: { "SURV_MAIN" => [ { "key" => "1", "values" => cells(SSDAT: "2027-03-01") } ] },
                                       checks: true)
    expect(check(surv, "EC.VW.901").sole).to include(outcome: "skip", external: [ "DSEOT.DSSTDAT" ]) # 追跡調査の起点は治療終了日
    ecog = described_class.evaluate(d, form_oid: "ECOG", rows: { "ECOG_MAIN" => [ { "key" => "1", "values" => cells(RSDAT: "2027-03-01") } ] },
                                       checks: true)
    expect(check(ecog, "EC.VW.902").sole[:external]).to eq([ "SYS.RANDDT" ]) # SCR・W4 の起点は割付日
  end

  it "チェックは対象のフォームの有効なものを行ごとに判定し、ほかのフォーム・Visit・システムの値は空として、使った参照を返す" do
    vs = { "VS_MAIN" => [ { "key" => "1", "values" => cells(SYSBP: "250", DIABP: "260", WEIGHT: "60") } ] }
    result = described_class.evaluate(defn, form_oid: "VS", rows: vs, checks: true)
    expect(check(result, "EC.VS.001").sole).to include(cell: "VS_MAIN.1.SYSBP", outcome: "fail", external: [], message: a_string_including("収縮期"))
    expect(check(result, "EC.VS.002").sole).to include(outcome: "skip") # 拡張期血圧は許容範囲の外（保存できない値）で不明
    diabp = described_class.evaluate(defn, form_oid: "VS", rows: { "VS_MAIN" => [ { "key" => "1", "values" => cells(SYSBP: "150", DIABP: "160") } ] },
                                                      checks: true)
    expect(check(diabp, "EC.VS.002").sole).to include(cell: "VS_MAIN.1.DIABP", outcome: "fail")
    expect(check(result, "EC.VS.003").sole[:external]).to eq([ "VS.WEIGHT@SCR" ]) # 前の Visit の値は分からない
    expect(result[:checks].map { _1[:oid] }.uniq).to all(start_with("EC.VS."))

    ok = described_class.evaluate(defn, form_oid: "VS", rows: { "VS_MAIN" => [ { "key" => "1", "values" => cells(SYSBP: "120", DIABP: "80") } ] }, checks: true)
    expect(check(ok, "EC.VS.001").sole[:outcome]).to eq("pass")
    expect(check(ok, "EC.VS.002").sole[:outcome]).to eq("pass")

    rows = { "AE_MAIN" => [ { "key" => "n1", "values" => cells(AETERM: "頭痛", AESTDAT: "2027-01-10", AEONGO: "N", AEENDAT: "2027-01-05") },
                            { "key" => "n2", "values" => cells(AETERM: "発熱", AESTDAT: "2027-01-10", AEONGO: "Y", AEENDAT: "2027-01-05") } ] }
    ae = described_class.evaluate(defn, form_oid: "AE", rows:, checks: true)
    expect(check(ae, "EC.AE.001").map { [ _1[:cell], _1[:outcome] ] }).to eq([ [ "AE_MAIN.n1.AEENDAT", "fail" ], [ "AE_MAIN.n2.AEENDAT", "void" ] ]) # 非表示は void
    expect(check(ae, "EC.AE.002").first[:external]).to eq([ "IC.DSSTDAT" ])
  end

  it "知らないフォームは断り、行の名前のない繰り返しでないグループは行 1 にする" do
    expect { described_class.evaluate(defn, form_oid: "NOPE", rows: {}) }.to raise_error(ArgumentError)
    other = described_class.evaluate(defn, form_oid: "DSEOT", rows: { "DSEOT_MAIN" => [ { "values" => cells(DSDECOD: "OTHER") } ] })
    expect(other[:hidden]).not_to include("DSEOT_MAIN.1.DSTERM")
    completed = described_class.evaluate(defn, form_oid: "DSEOT", rows: { "DSEOT_MAIN" => [ { "values" => cells(DSDECOD: "COMPLETED") } ] })
    expect(completed[:hidden]).to include("DSEOT_MAIN.1.DSTERM")
    expect(described_class.evaluate(defn, form_oid: "DSEOT", rows: {})[:hidden]).to be_empty # 不明（未入力）は表示
  end
end
