# frozen_string_literal: true

require "rails_helper"

# CRF 見本・aCRF（CDASH）の画面の値（StudyBuild::CrfOutput・CrfSample。DS-03 決定 11。2026-12-13 のユーザーの決定で、入力画面と同じ
# 部品で描く）。例の spec と、使用終了の要素を足した spec で確かめる
RSpec.describe StudyBuild::CrfOutput, urs: %w[URS-CRF-011 URS-CRF-012 URS-CRF-013] do
  let(:schema) { JSON.parse(File.read(Rails.root.join("../spec/schema/study_spec.schema.json"))) }
  let(:base) { EdcSpec::Normalize.call(SpecYaml.load_file(Rails.root.join("../spec/examples/sample_study.yaml").to_s), schema) }
  let(:at) { Time.zone.parse("2026-12-13 09:30") }
  let(:retire) { { "reason" => { "ja" => "プロトコル改訂", "en" => "Amendment" }, "protocol_version" => "2.0" } }
  # 使用終了: フォーム ECOG、項目 AE.AEIRR、選択肢 CL.SEX の F、Visit W4 での VS
  let(:retired_spec) do
    s = base.deep_dup
    s["forms"].find { _1["oid"] == "ECOG" }["retired"] = retire
    s["forms"].find { _1["oid"] == "AE" }["item_groups"][0]["items"].find { _1["oid"] == "AEIRR" }["retired"] = retire
    s["codelists"].find { _1["oid"] == "CL.SEX" }["items"].find { _1["code"] == "F" }["retired"] = retire
    w4 = s["events"].find { _1["oid"] == "W4" }
    w4["forms"] = w4["forms"].map { _1 == "VS" ? { "form" => "VS", "retired" => retire } : _1 }
    s
  end

  def out(spec = base)
    version = Struct.new(:id, :label, :spec_json, :spec_yaml, :json_sha256_hex, keyword_init: true)
                    .new(id: -1, label: "r3", spec_json: spec, spec_yaml: "", json_sha256_hex: Digest::SHA256.hexdigest(JSON.generate(spec)))
    described_class.new(version, study_oid: "EX", at:)
  end

  def form(props, oid) = props[:forms].find { _1[:definition][:oid] == oid }
  def item(f, oid) = f[:definition][:groups].flat_map { _1[:items] }.find { _1[:oid] == oid }

  it "見本: 入力画面と同じフォームの定義に、表紙・Visit × フォーム表・使う Visit を足す。表示条件・計算は読める式で添える" do
    props = out.sample_props(kind: "blank", lang: "ja")
    expect(props).to include(kind: "blank", title: "CRF 見本")
    expect(props[:footer]).to include(left: "EXAMPLE-001 | プロトコル EX-001 v1.0", right: "CRF 見本")
    logo = Base64.decode64(props[:footer][:logo].delete_prefix("data:image/svg+xml;base64,")) # 左下のロゴ（高さ 5.5mm の SVG に包む）
    expect(logo).to include('width="16.84mm" height="5.5mm" viewBox="0 0 300 98"', 'href="data:image/png;base64,iVBOR')
    expect(props[:cover]).to eq([ { label: "プロトコル", value: "EX-001 v1.0 (2026-11-01)" }, { label: "Study OID", value: "EXAMPLE-001" },
                                  { label: "スペック版", value: "0.1" }, { label: "EDC の版", value: "r3" }, { label: "出力日時", value: "2026-12-13 09:30" } ])
    expect(props[:forms].map { _1[:definition][:oid] }).to eq(%w[IC DM IE VS ECOG DSEOT DSEOS SURV AE CM])
    expect(props[:soa][:visits].map { _1[:oid] }).to eq(%w[SCR RAND W4 EOT FU EOS LOG])
    expect(props[:soa][:rows].find { _1[:oid] == "VS" }[:cells]).to eq([ "on", "on", "on", "on", nil, nil, nil ])

    ie = form(props, "IE")
    expect(ie[:visits]).to eq([ { name: "スクリーニング", retired: false } ])
    expect(item(ie, "IETESTCD")).to include(control: "dropdown", data_type: "single_choice") # 入力画面と同じ定義（Presenter）
    expect(ie[:definition][:groups].last).to include(oid: "IE_UNMET", repeating: true)
    expect(ie[:notes]["IETESTCD"][:show_if]).to eq("「すべての選択基準を満たし、除外基準に該当しない」 = いいえ（N）")
    expect(form(props, "DM")[:notes]["AGE"][:derivation]).to start_with("「同意取得・同意取得日」 の時点の満年齢")
    expect(form(props, "DM")[:notes]["SEX"]).to eq({}) # 見本は CDASH の変数を出さない
    expect(ie[:datasets]).to eq({}) # 見本はデータセットも出さない
    # partial_date の不明を許す範囲（入力画面の定義。省略時は日だけ。2026-12-13 のユーザーの選択）
    expect(item(form(props, "CM"), "CMSTDAT")).to include(data_type: "partial_date", allow_unknown: "month_day")
    expect(item(form(props, "DM"), "BRTHDAT")).to include(allow_unknown: "day")
    expect(item(form(props, "DM"), "SEX")).to include(allow_unknown: nil)
  end

  it "aCRF（CDASH）: 項目に CDASH の変数（なければ項目の OID）、グループに値が出るデータセット。使用終了の要素も残して注記し、見本は使用終了の要素を省く" do
    cdash = out(retired_spec).sample_props(kind: "cdash", lang: "ja")
    expect(cdash[:title]).to eq("注釈付き CRF（CDASH）")
    dm = form(cdash, "DM")
    expect(dm[:notes]["BRTHDAT"]).to eq(cdash: "BRTHDAT")
    expect(dm[:notes]["AGE"]).to include(cdash: "AGE") # cdash のない項目は OID
    expect(dm).not_to have_key(:domains) # SDTM のドメインは出さない（SDTM は EDC の外）
    expect(form(cdash, "IC")[:datasets]).to eq("IC_MAIN" => "IC") # 同意取得日は IC のデータセット（DS-12 6.1）
    expect(form(cdash, "IE")[:datasets]).to eq("IE_MAIN" => "IE", "IE_UNMET" => "IER1")
    expect(form(cdash, "AE")[:datasets]).to eq("AE_MAIN" => "AE") # 繰り返すグループだけが 1 つならフォーム OID
    expect(item(dm, "SEX")[:choices].map { _1[:code] }).to eq(%w[M F]) # 使用終了の選択肢も残す（画面が（使用終了）を付ける）
    expect(form(cdash, "ECOG")[:retired]).to eq("使用終了（プロトコル v2.0 以降 / プロトコル改訂）")
    expect(form(cdash, "AE")[:notes]["AEIRR"][:retired]).to eq("使用終了（プロトコル v2.0 以降 / プロトコル改訂）")
    expect(item(form(cdash, "AE"), "AEIRR")[:retired]).to be_truthy
    expect(form(cdash, "VS")[:visits]).to include({ name: "4 週目", retired: true })
    expect(cdash[:soa][:rows].find { _1[:oid] == "VS" }[:cells][2]).to eq("retired")

    blank = out(retired_spec).sample_props(kind: "blank", lang: "ja")
    expect(blank[:forms].map { _1[:definition][:oid] }).not_to include("ECOG")
    expect(item(form(blank, "AE"), "AEIRR")).to be_nil
    expect(item(form(blank, "DM"), "SEX")[:choices].map { _1[:code] }).to eq(%w[M])
    expect(form(blank, "VS")[:visits].pluck(:name)).not_to include("4 週目")
    expect(blank[:soa][:visits].pluck(:oid)).to eq(%w[SCR RAND EOT FU EOS LOG]) # 4 週目は見本で使うフォームがない（VS は使用終了、ECOG はフォームが使用終了）
    expect(out(retired_spec).form_choices("blank").pluck(:oid)).not_to include("ECOG")
    expect(out(retired_spec).form_choices("cdash").pluck(:oid)).to include("ECOG")
  end

  it "選んだフォームだけ（表も）。英語は spec の英語と英語の文言で描く" do
    props = out.sample_props(kind: "cdash", lang: "en", forms: %w[IC AE])
    expect(props[:forms].map { _1[:definition][:oid] }).to eq(%w[IC AE])
    expect(props[:soa][:rows].pluck(:oid)).to eq(%w[IC AE])
    expect(props[:soa][:visits].pluck(:oid)).to eq(%w[SCR LOG])
    expect(props[:title]).to eq("Annotated CRF (CDASH)")
    expect(props[:cover].first).to eq(label: "Protocol", value: "EX-001 v1.0 (2026-11-01)")
    expect(item(form(props, "IC"), "DSSTDAT")[:label]).to eq("Date of Informed Consent")
    expect(I18n.locale).to eq(:ja) # 選んだ言語はこの値を作る間だけ
  end

  it "知らない種類（SDTM の aCRF も）・言語、選べないフォーム、空のフォームは受け付けない" do
    expect { out.sample_props(kind: "acrf", lang: "ja") }.to raise_error(described_class::Invalid)
    expect { out.sample_props(kind: "blank", lang: "fr") }.to raise_error(described_class::Invalid)
    expect { out.sample_props(kind: "blank", lang: "ja", forms: %w[NOPE]) }.to raise_error(described_class::Invalid)
    expect { out.sample_props(kind: "blank", lang: "ja", forms: []) }.to raise_error(described_class::Invalid)
    expect { out(retired_spec).sample_props(kind: "blank", lang: "ja", forms: %w[ECOG]) }.to raise_error(described_class::Invalid)
  end
end
