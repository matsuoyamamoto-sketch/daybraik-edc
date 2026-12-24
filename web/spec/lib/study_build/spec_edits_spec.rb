# frozen_string_literal: true

require "rails_helper"

# 画面編集で直せる属性（DS-03 決定 3、11.1）を正規化した spec に当てる計算。範囲の外・型の違いは断る
RSpec.describe StudyBuild::SpecEdits do
  let(:spec) { EdcSpec::Normalize.call(EdcSpec::Loader.load(StudyBuildHelpers::SAMPLE.read).first, StudyBuild::Engine.schema) }

  def item(s, form, oid) = s["forms"].find { _1["oid"] == form }["item_groups"].flat_map { _1["items"] }.find { _1["oid"] == oid }
  def apply(edits) = described_class.new(spec).apply(edits)

  def error_of(edits)
    apply(edits)
    nil
  rescue described_class::Error => e
    [ e.code, e.params ]
  end

  it "項目のラベル・ヘルプ・許容範囲・必須を直す（英語が空なら日本語の文字列だけ。元の spec は変えない）" do
    out = apply("item:VS.WEIGHT" => { "label" => { "ja" => "体重（kg）", "en" => "Body weight" }, "help" => { "ja" => "服を着たまま", "en" => "" },
                                     "range" => { "min" => 25, "max" => 200.5 }, "required" => true })
    expect(item(out, "VS", "WEIGHT")).to include("label" => { "ja" => "体重（kg）", "en" => "Body weight" }, "help" => "服を着たまま",
                                                  "range" => { "min" => 25, "max" => 200.5 }, "required" => true)
    expect(item(spec, "VS", "WEIGHT")["label"]).to eq({ "ja" => "体重", "en" => "Weight" })

    out = apply("item:DM.BRTHDAT" => { "help" => nil }, "item:VS.SYSBP" => { "range" => { "min" => nil, "max" => nil } })
    expect(item(out, "DM", "BRTHDAT")).not_to have_key("help")
    expect(item(out, "VS", "SYSBP")).not_to have_key("range")
  end

  it "フォームの名称・説明・項目グループの見出し、Visit の名称、コードリストの表示と選択肢の並び、チェックの有効/無効とメッセージ" do
    out = apply("form:IE" => { "name" => { "ja" => "適格性" }, "instructions" => { "ja" => "登録前に確認", "en" => "Check before" },
                               "groups" => { "IE_UNMET" => { "label" => { "ja" => "満たさない基準" } }, "IE_MAIN" => { "label" => nil } } },
                "event:SCR" => { "name" => { "ja" => "スクリーニング期", "en" => "Screening" } },
                "codelist:CL.SEX" => { "decodes" => { "F" => { "ja" => "女", "en" => "Female" } }, "order" => %w[F M] },
                "codelist:CL.ECOG" => { "order" => %w[4 3 2 1 0] },
                "check:EC.VS.001" => { "active" => false, "message" => { "ja" => "収縮期血圧を確かめてください。" } })
    ie = out["forms"].find { _1["oid"] == "IE" }
    expect(ie).to include("name" => "適格性", "instructions" => { "ja" => "登録前に確認", "en" => "Check before" })
    expect(ie["item_groups"].to_h { [ _1["oid"], _1["label"] ] }).to eq("IE_MAIN" => nil, "IE_UNMET" => "満たさない基準")
    expect(out["events"].find { _1["oid"] == "SCR" }["name"]).to eq({ "ja" => "スクリーニング期", "en" => "Screening" })
    sex = out["codelists"].find { _1["oid"] == "CL.SEX" }["items"]
    expect(sex.map { [ _1["code"], _1["decode"] ] }).to eq([ [ "F", { "ja" => "女", "en" => "Female" } ], [ "M", { "ja" => "男性", "en" => "Male" } ] ])
    expect(out["codelists"].find { _1["oid"] == "CL.ECOG" }["items"].map { _1["code"] }).to eq([ 4, 3, 2, 1, 0 ]) # 整数のコードは整数のまま
    expect(out["edit_checks"].find { _1["oid"] == "EC.VS.001" }).to include("active" => false, "message" => "収縮期血圧を確かめてください。")
  end

  it "Visit のフォームは並べ替えるだけ（この Visit だけで使用終了にしたフォームはその形のまま。名称を直さなくてよい。2026-12-18）" do
    out = apply("event:SCR" => { "forms" => %w[IC IE DM VS ECOG] })
    scr = out["events"].find { _1["oid"] == "SCR" }
    expect(scr["forms"]).to eq(%w[IC IE DM VS ECOG])
    expect(scr["name"]).to eq({ "ja" => "スクリーニング", "en" => "Screening" })
    expect(spec["events"].find { _1["oid"] == "SCR" }["forms"]).to eq(%w[IC DM IE VS ECOG]) # 元の spec は変えない

    retired = { "form" => "ECOG", "retired" => { "reason" => "評価をやめた" } }
    spec["events"].find { _1["oid"] == "SCR" }["forms"][4] = retired
    expect(apply("event:SCR" => { "forms" => %w[ECOG IC DM IE VS] })["events"].find { _1["oid"] == "SCR" }["forms"])
      .to eq([ retired, "IC", "DM", "IE", "VS" ])
    expect(described_class.new(spec).values[:events]["SCR"][:forms].last).to eq({ oid: "ECOG", name: "ECOG Performance Status", retired: true })
    # フォームそのものが使用終了なら、どの Visit でも印を付ける
    expect(described_class.new(spec).values[:events]["SCR"][:forms].find { _1[:oid] == "IE" }[:retired]).to be(false)
    spec["forms"].find { _1["oid"] == "IE" }["retired"] = { "reason" => "評価をやめた" }
    expect(described_class.new(spec).values[:events]["SCR"][:forms].find { _1[:oid] == "IE" }[:retired]).to be(true)

    # 足す・消す・重なる・型の違いは断る（足す・消す・使用終了は YAML か Claude Code）
    expect(error_of("event:SCR" => { "forms" => %w[IC DM IE VS ECOG AE] })).to eq([ :form_order_mismatch, { key: "event:SCR" } ])
    expect(error_of("event:SCR" => { "forms" => %w[IC DM IE VS] })&.first).to eq(:form_order_mismatch)
    expect(error_of("event:SCR" => { "forms" => %w[IC DM IE VS VS] })&.first).to eq(:form_order_mismatch)
    expect(error_of("event:SCR" => { "forms" => "IC,DM" })).to eq([ :invalid_value, { key: "event:SCR", attr: "forms" } ])
    expect(error_of("event:SCR" => { "forms" => [ { "form" => "IC" } ] })&.first).to eq(:invalid_value)
    expect(error_of("event:SCR" => { "name" => nil })&.first).to eq(:text_required) # 名称は今までどおり空にできない
  end

  it "範囲の外・知らない要素・型の違う値は断る（式・構造は画面では直せない）" do
    expect(error_of("item:VS.WEIGHT" => { "derivation" => "1" })).to eq([ :unknown_attr, { key: "item:VS.WEIGHT", attr: "derivation" } ])
    expect(error_of("check:EC.VS.001" => { "assert" => "true" })&.first).to eq(:unknown_attr)
    expect(error_of("study:x" => { "name" => { "ja" => "x" } })&.first).to eq(:unknown_element)
    expect(error_of("item:VS.NOPE" => { "required" => true })&.first).to eq(:unknown_element)
    expect(error_of("item:VS.VSDAT" => { "range" => { "min" => 1 } })&.first).to eq(:range_not_numeric)
    expect(error_of("item:VS.WEIGHT" => { "range" => { "min" => "20" } })&.first).to eq(:invalid_value)
    expect(error_of("item:VS.WEIGHT" => { "range" => { "min" => 300, "max" => 20 } })&.first).to eq(:range_order) # lint は見ていない
    expect(error_of("item:VS.WEIGHT" => { "required" => "yes" })&.first).to eq(:invalid_value)
    expect(error_of("item:VS.WEIGHT" => { "label" => { "ja" => " ", "en" => "W" } })&.first).to eq(:text_required)
    expect(error_of("item:VS.WEIGHT" => { "label" => nil })&.first).to eq(:text_required)
    expect(error_of("item:VS.WEIGHT" => { "label" => { "ja" => "x", "fr" => "y" } })&.first).to eq(:invalid_value)
    expect(error_of("item:VS.WEIGHT" => { "label" => { "ja" => "x" * 2001 } })&.first).to eq(:text_too_long)
    # 選択肢は並べ替えるだけ（足す・消すは YAML か Claude Code。2026-12-13 のユーザーの選択）
    expect(error_of("codelist:CL.SEX" => { "add" => [ { "code" => "U", "decode" => { "ja" => "不明" } } ] })&.first).to eq(:unknown_attr)
    expect(error_of("codelist:CL.SEX" => { "order" => %w[F M U] })&.first).to eq(:order_mismatch) # 足す
    expect(error_of("codelist:CL.SEX" => { "order" => %w[F] })&.first).to eq(:order_mismatch) # 消す
    expect(error_of("codelist:CL.SEX" => { "order" => %w[F F] })&.first).to eq(:order_mismatch) # 重なる
    expect(error_of("codelist:CL.SEX" => { "order" => "F,M" })&.first).to eq(:invalid_value)
    expect(error_of("codelist:CL.SEX" => { "decodes" => { "Z" => { "ja" => "z" } } })&.first).to eq(:unknown_code)
    expect(error_of("form:IE" => { "groups" => { "NOPE" => { "label" => nil } } })&.first).to eq(:unknown_group)
    expect(error_of({})&.first).to eq(:empty)
    expect(error_of("item:VS.WEIGHT" => {})&.first).to eq(:not_hash_attrs)
  end

  it "カットオフの基準の日付は日付の項目にだけ付け外しでき、対応する項目の付いた印は付けたままなら残す（DS-12 決定 24）" do
    out = apply("item:VS.VSDAT" => { "cutoff_date" => false }, "item:DM.BRTHDAT" => { "cutoff_date" => true })
    expect(item(out, "VS", "VSDAT")).not_to have_key("cutoff_date")
    expect(item(out, "DM", "BRTHDAT")["cutoff_date"]).to be(true)

    item(spec, "VS", "VSDAT")["cutoff_date"] = { "items" => [ "SYSBP" ] }
    expect(described_class.new(spec).values[:items]["VS.VSDAT"]).to include(cutoff_date: true, cutoff_items: [ "SYSBP" ])
    expect(item(apply("item:VS.VSDAT" => { "cutoff_date" => true }), "VS", "VSDAT")["cutoff_date"]).to eq({ "items" => [ "SYSBP" ] })
    expect(item(apply("item:VS.VSDAT" => { "cutoff_date" => false }), "VS", "VSDAT")).not_to have_key("cutoff_date")

    expect(error_of("item:VS.WEIGHT" => { "cutoff_date" => true })).to eq([ :invalid_value, { key: "item:VS.WEIGHT", attr: "cutoff_date" } ])
    expect(error_of("item:VS.VSDAT" => { "cutoff_date" => "yes" })&.first).to eq(:invalid_value)
    expect(error_of("item:AE.AEENDAT" => { "cutoff_end" => true })&.first).to eq(:unknown_attr) # 終了の日付は画面では書かない
  end

  it "画面の欄の今の値（多言語のテキストは ja・en、数値の項目の印、コードは文字）" do
    values = described_class.new(spec).values
    expect(values[:items]["VS.WEIGHT"]).to eq({ label: { ja: "体重", en: "Weight" }, help: nil, range: { "min" => 20, "max" => 250 },
                                               required: false, numeric: true, date: false, cutoff_date: false, cutoff_items: nil })
    expect(values[:items]["VS.VSDAT"]).to include(date: true, cutoff_date: true, cutoff_items: nil) # カットオフの基準の日付（決定 24）
    expect(values[:items]["DM.BRTHDAT"][:help]).to eq({ ja: "日が不明の場合は UN と入力", en: "Enter UN if day is unknown" })
    expect(values[:forms]["IE"][:groups].map { _1[:oid] }).to eq(%w[IE_MAIN IE_UNMET])
    expect(values[:codelists]["CL.GRADE"][:items].first).to eq({ code: "1", decode: { ja: "Grade 1", en: "" } })
    expect(values[:checks]["EC.VS.001"]).to include(active: true)
    expect(values[:events]["SCR"][:name]).to eq({ ja: "スクリーニング", en: "Screening" })
    # Visit のフォームの並び（名称は表示の言語。2026-12-18）
    expect(values[:events]["SCR"][:forms].map { _1[:oid] }).to eq(%w[IC DM IE VS ECOG])
    expect(I18n.with_locale(:ja) { described_class.new(spec).values }[:events]["SCR"][:forms].first).to eq({ oid: "IC", name: "同意取得", retired: false })
    expect(I18n.with_locale(:en) { described_class.new(spec).values }[:events]["SCR"][:forms].first[:name]).to eq("Informed Consent")
  end
end
