# frozen_string_literal: true

require "rails_helper"

# spec のビューアーの値（DS-03 決定 7）: 人が読める表、式の読める形、前の改訂との読める差分。例の spec で確かめる
RSpec.describe StudyBuild::SpecView, urs: %w[URS-CRF-008 URS-REL-002] do
  let(:schema) { JSON.parse(File.read(Rails.root.join("../spec/schema/study_spec.schema.json"))) }
  let(:spec) { EdcSpec::Normalize.call(SpecYaml.load_file(Rails.root.join("../spec/examples/sample_study.yaml").to_s), schema) }
  let(:ja) { described_class.new(spec, lang: "ja") }
  let(:en) { described_class.new(spec, lang: "en") }

  def item(data, form, oid) = data["forms"].find { _1["oid"] == form }["item_groups"].flat_map { _1["items"] }.find { _1["oid"] == oid }

  describe "式の読める形" do
    it "同じフォームの項目はラベル、ほかのフォームの項目はフォームの名前も付ける" do
      expect(ja.expression("DM.AGE >= 18", form: "DM")).to eq("「年齢（同意取得時）」 ≥ 18")
      expect(ja.expression("AE.AESTDAT >= IC.DSSTDAT", form: "AE")).to eq("「発現日」 ≥ 「同意取得・同意取得日」")
      expect(en.expression("DM.AGE >= 18", form: "DM")).to eq("[Age at Consent] ≥ 18")
    end

    it "Visit の付いた参照とシステムの値を読める形にする" do
      expect(ja.expression("VS.WEIGHT@SCR > 0", form: "VS")).to eq("「体重（スクリーニング）」 > 0")
      expect(ja.expression("study_day(VS.VSDAT, SYS.RANDDT) > 1", form: "VS")).to eq("「測定日」 の試験日（Day 1 = 「割付日」） > 1")
    end

    it "選択肢の項目と比べるコードは表示の文字にする（in の一覧と this も）" do
      expect(ja.expression("IE.IEYN == 'N'", form: "IE")).to eq("「すべての選択基準を満たし、除外基準に該当しない」 = いいえ（N）")
      expect(ja.expression("AE.AEONGO in ['Y', 'N']", form: "AE")).to eq("「継続中」 が [はい（Y）, いいえ（N）] のいずれか")
      expect(ja.expression("this(AE.AEONGO) == 'Y'", form: "AE")).to eq("この行の 「継続中」 = はい（Y）")
      # 選択肢にないコードと、選択肢でない項目の文字はそのまま
      expect(ja.expression("IE.IEYN == 'X'", form: "IE")).to end_with("= 'X'")
    end

    it "and・or・not と関数を文にし、括弧で結び付きを残す" do
      expect(ja.expression("VS.SYSBP >= 80 and VS.SYSBP <= 200", form: "VS")).to eq("「収縮期血圧」 ≥ 80 かつ 「収縮期血圧」 ≤ 200")
      expect(ja.expression("(VS.SYSBP > 1 or VS.DIABP > 1) and VS.VSDAT == null", form: "VS"))
        .to eq("(「収縮期血圧」 > 1 または 「拡張期血圧」 > 1) かつ 「測定日」 = 空欄")
      expect(ja.expression("not is_blank(VS.WEIGHT)", form: "VS")).to eq("「体重」 が入力済み")
      expect(ja.expression("not (VS.SYSBP > 1)", form: "VS")).to eq("(「収縮期血圧」 > 1) ではない")
      expect(ja.expression("abs(VS.WEIGHT - VS.WEIGHT@SCR) / VS.WEIGHT@SCR <= 0.1", form: "VS"))
        .to eq("((「体重」 - 「体重（スクリーニング）」) の絶対値) / 「体重（スクリーニング）」 ≤ 0.1")
      expect(ja.expression("VS.SYSBP - (VS.DIABP - 1) > 0", form: "VS")).to eq("「収縮期血圧」 - (「拡張期血圧」 - 1) > 0")
      expect(ja.expression("count(AE.AETERM where AE.AESER == 'Y') >= 1", form: "AE"))
        .to eq("「有害事象名」（「重篤」 = はい（Y） の行） の件数 ≥ 1")
    end

    it "構文の誤りは nil（画面は元の式だけを出す）、空なら nil" do
      expect(ja.expression("DM.AGE >=", form: "DM")).to be_nil
      expect(ja.expression(nil)).to be_nil
    end
  end

  describe "表" do
    it "試験・Visit・フォーム・コードリスト・チェックを画面の言語で出す" do
      props = ja.props
      expect(props[:study]).to include(name: "架空薬 XY-123 の第 II 相無作為化二重盲検比較試験", blinding: "二重盲検", regulatory_category: "治験（GCP）",
                                       protocol: "EX-001 第 1.0 版 2026-11-01")
      w4 = props[:events].find { _1[:oid] == "W4" }
      expect(w4).to include(name: "4 週目", type: "予定", window: "割付日 を起点に Day 29（−3〜＋3 日）")
      expect(w4[:forms].map { _1[:oid] }).to eq(%w[VS ECOG])
      # 起点が日付の項目（DS-05 7.2）: フォーム名・項目のラベル
      expect(props[:events].find { _1[:oid] == "FU" }[:window]).to eq("治療終了・治療終了日 を起点に Day 85（−14〜＋14 日）、以降 84 日ごと")
      dm = props[:forms].find { _1[:oid] == "DM" }
      expect(dm[:visits]).to eq([ "スクリーニング" ])
      age = dm[:groups][0][:items].find { _1[:oid] == "AGE" }
      expect(age).to include(key: "DM.AGE", label: "年齢（同意取得時）", data_type: "整数", unit: "歳", required: false)
      expect(age[:derivation]).to eq(raw: "age(DM.BRTHDAT, IC.DSSTDAT)", text: "「同意取得・同意取得日」 の時点の満年齢（生年月日 「生年月日」）")
      expect(dm[:groups][0]).to include(repeating: false, summary: nil)
      # 繰り返すグループの、たたんだ行の要約の項目（spec の summary_items。なければ初めの 3 項目。DS-05 13 章）
      ae = props[:forms].find { _1[:oid] == "AE" }[:groups].find { _1[:oid] == "AE_MAIN" }
      expect(ae).to include(summary: "有害事象名・発現日・最悪 Grade", summary_default: false)
      cm = props[:forms].find { _1[:oid] == "CM" }[:groups].find { _1[:oid] == "CM_MAIN" }
      expect(cm).to include(summary: "薬剤名・使用理由・開始日", summary_default: true)
      brth = dm[:groups][0][:items].find { _1[:oid] == "BRTHDAT" }
      expect(brth).to include(identifiable: true, ai_exposure: "伏せる", help: "日が不明の場合は UN と入力", data_type: "日付（日の不明を許す）")
      cmst = props[:forms].find { _1[:oid] == "CM" }[:groups][0][:items].find { _1[:oid] == "CMSTDAT" }
      expect(cmst[:data_type]).to eq("日付（月日の不明を許す）") # allow_unknown: month_day
      # カットオフ（DS-12 決定 24）: 基準の日付と、終了の日付の置き換え（選択肢は表示の言葉も）
      ae_items = props[:forms].find { _1[:oid] == "AE" }[:groups][0][:items].index_by { _1[:oid] }
      expect(ae_items["AESTDAT"][:cutoff]).to eq(kind: "date", detail: nil)
      expect(ae_items["AEENDAT"][:cutoff]).to eq(kind: "end", detail: "カットオフより後なら出力で空にして、継続中の印（CUTONGO）を付け、継続中（AEONGO） = はい（Y） にします")
      expect(ae_items["AETERM"][:cutoff]).to be_nil
      item(spec, "VS", "VSDAT")["cutoff_date"] = { "items" => %w[SYSBP DIABP] }
      vs = described_class.new(spec, lang: "ja").props[:forms].find { _1[:oid] == "VS" }[:groups][0][:items].find { _1[:oid] == "VSDAT" }
      expect(vs[:cutoff]).to eq(kind: "date", detail: "対応する項目: 収縮期血圧（SYSBP）、拡張期血圧（DIABP）")
      expect(brth).not_to have_key(:sdtm) # SDTM の注釈・フォームのドメインは出さない（2026-12-13 のユーザーの指示）
      expect(dm).not_to have_key(:domains)
      ny = props[:codelists].find { _1[:oid] == "CL.NY" }
      expect(ny).to include(ct: "C66742 (2025-09-26)")
      expect(ny[:used_by]).to include("IE.IEYN")
      expect(ny[:items].map { [ _1[:code], _1[:decode] ] }).to eq([ %w[Y はい], %w[N いいえ] ])
      ec = props[:checks].find { _1[:oid] == "EC.DM.001" }
      expect(ec).to include(category: "プロトコル", message: "同意取得時の年齢が 18 歳未満です。生年月日をご確認ください。", tests: 3, active: true)
      expect(ec[:target]).to eq(raw: "DM.BRTHDAT", text: "「患者背景・生年月日」")
      expect(ec[:assert]).to eq(raw: "DM.AGE >= 18", text: "「年齢（同意取得時）」 ≥ 18")
      # しぼり込みのフォーム: 対象と式が参照するフォーム（spec の順。Visit の付いた参照も）
      expect(props[:checks].to_h { [ _1[:oid], _1[:forms] ] }).to include("EC.DM.001" => %w[DM], "EC.AE.002" => %w[IC AE], "EC.VS.003" => %w[VS])
      expect(props[:changes]).to eq([]) # 前の改訂がなければ差分はない
    end

    it "割付の群のコードリスト（CL.ARM）を spec のコードリストの後に自動の印で足す。割付のない spec にはない（2026-12-17 のユーザーの決定）" do
      cls = ja.props[:codelists]
      expect(cls.last).to include(oid: "CL.ARM", name: "割付群", data_type: "text", ct: "", used_by: [ "SUBJECTS.ARMCD" ], auto: true)
      expect(cls.last[:items].map { [ _1[:code], _1[:decode], _1[:retired] ] }).to eq([ [ "A", "XY-123 群", nil ], [ "B", "プラセボ群", nil ] ])
      expect(cls[0...-1].map { _1[:auto] }.uniq).to eq([ false ])
      expect(cls.map { _1[:oid] }.count("CL.ARM")).to eq(1)
      expect(en.props[:codelists].last).to include(name: "Arm")
      expect(en.props[:codelists].last[:items].map { _1[:decode] }).to eq(%w[XY-123 Placebo])
      spec.delete("randomization")
      expect(described_class.new(spec, lang: "ja").props[:codelists].map { _1[:oid] }).not_to include("CL.ARM")
    end

    it "フォームの共通の列: 出力と同じ DB の関数の固定の列と NOTDONE、入力の状態・カットオフの列。一部のデータセットだけの列はその旨（2026-12-17 のユーザーの決定）" do
      forms = ja.props[:forms].index_by { _1[:oid] }
      # 繰り返さないグループだけのフォーム: 固定の列（IGSEQ なし）・NOTDONE・FORMSTAT・CUTITEMS（終了の日付の項目がないので CUTONGO なし）
      dm = forms["DM"]
      expect(dm[:datasets]).to eq(%w[DM])
      expect(dm[:common].map { _1[:name] }).to eq(%w[STUDYID SITEID SUBJID EXCLFL VISIT VISITNUM VISITREP NOTDONE FORMSTAT CUTITEMS])
      by = dm[:common].index_by { _1[:name] }
      expect(by["STUDYID"]).to include(label: "試験 ID", data_type: "文字", length: "EXAMPLE-001".bytesize, length_text: nil, codelist: nil,
                                       rand: false, source: "試験の OID（EXAMPLE-001）")
      expect(by["VISIT"][:source]).to eq("Visit の OID（このフォームを使う Visit は SCR）")
      expect(by["VISITNUM"]).to include(data_type: "数値", length: 8)
      expect(by["FORMSTAT"]).to include(label: "入力の状態", length: 11)
      # NOTDONE と CUTITEMS の長さは項目 OID をカンマでつないだ長さ（出力の COLUMNS.csv と同じ）
      cols = ApplicationRecord.lease_connection.select_all("SELECT name, sas_length FROM export_columns($1::jsonb) WHERE dataset = 'DM'",
                                                           "spec", [ spec.to_json ]).to_a.to_h { [ _1["name"], _1["sas_length"].to_i ] }
      expect(by["NOTDONE"][:length]).to eq(cols["NOTDONE"])
      expect(by["CUTITEMS"][:length]).to eq(cols["NOTDONE"])
      # 繰り返さないグループと繰り返すグループのフォーム: IGSEQ は繰り返すデータセットだけ、長さが違う列は長さの文
      ie = forms["IE"]
      expect(ie[:datasets]).to eq(%w[IE IER1])
      igseq = ie[:common].find { _1[:name] == "IGSEQ" }
      expect(igseq[:source]).to eq("繰り返すグループの行の番号（データセット IER1 だけ）")
      expect(ie[:common].map { _1[:name] }.index("IGSEQ")).to eq(7)
      notdone = ie[:common].find { _1[:name] == "NOTDONE" }
      expect(notdone[:length]).to be_nil
      expect(notdone[:length_text]).to match(/\A長さ \d+ バイト（IE）・\d+ バイト（IER1）\z/)
      # 終了の日付（cutoff_end）の項目があるフォームだけ CUTONGO（ログの Visit）
      ae = forms["AE"][:common].index_by { _1[:name] }
      expect(ae.keys.last(3)).to eq(%w[FORMSTAT CUTONGO CUTITEMS])
      expect(ae["CUTONGO"]).to include(label: "カットオフの時点で継続中", length: 1)
      expect(ae["IGSEQ"][:source]).to eq("繰り返すグループの行の番号")
      expect(ae["VISIT"][:source]).to eq("Visit の OID（このフォームを使う Visit は LOG）")
      # 英語
      en_ie = en.props[:forms].find { _1[:oid] == "IE" }[:common].index_by { _1[:name] }
      expect(en_ie["STUDYID"]).to include(label: "Study Identifier", data_type: "Text")
      expect(en_ie["VISITNUM"][:data_type]).to eq("Numeric")
      expect(en_ie["IGSEQ"][:source]).to eq("Row number in the repeating group (dataset IER1 only)")
      expect(en_ie["NOTDONE"][:length_text]).to match(/\ALength \d+ bytes \(IE\), \d+ bytes \(IER1\)\z/)
    end

    it "症例の表（SUBJECTS）: 出力と同じ列・ラベル・長さと、spec の設定で変わる値の出どころ。割付の列は割付のある spec だけ（2026-12-17 のユーザーの要望）" do
      rows = ja.props[:subjects]
      expect(rows.map { _1[:name] }).to eq(Exports::DataFiles::SUBJECT_COLUMNS.map(&:first) + %w[ARMCD ARM RANDNO STRAT1 STRAT2 STRAT3])
      by = rows.index_by { _1[:name] }
      expect(by["STUDYID"]).to include(label: "試験 ID", data_type: "文字", length: nil, codelist: nil, rand: false, source: "試験の OID（EXAMPLE-001）")
      expect(by["SITEID"]).to include(length: 20)
      expect(by["ENRLDT"][:source]).to eq("EDC に症例を登録した日（SYS.ENRLDT。同意取得後に登録）")
      expect(by["ELIGDT"][:source]).to eq("症例の画面で組み入れた日（適格性の確認）")
      expect(by["RANDDT"][:source]).to eq("割付した日（SYS.RANDDT）")
      expect(by["TRTEDT"]).to include(length: 10, source: "治療終了のフォームの項目 DSEOT.DSSTDAT（フォームの入力完了で入る）")
      expect(by["ENDDT"][:source]).to start_with("観察終了のフォームの項目 DSEOS.DSSTDAT（")
      expect(by["WDDT"][:source]).to start_with("観察終了のフォームの項目 DSEOS.DSWDDAT（中止のときだけ）")
      expect(by["WDUSE"][:source]).to include("今の spec では retain")
      expect(by["ARMCD"]).to include(label: "群のコード（キーオープン）", length: nil, codelist: { oid: "CL.ARM", name: "割付群" }, rand: true)
      expect(by["ARM"]).to include(codelist: nil, rand: true)
      expect(by["RANDNO"]).to include(length: 20, rand: true, source: "割付番号")
      expect(by["STRAT1"]).to include(label: "割付因子の水準: ECOG PS", rand: true, source: "割付のときの因子 ECOG.ECOG101 の水準のコード")
      expect(by["STRAT2"][:label]).to eq("割付因子の水準: 性別")
      expect(en.props[:subjects].index_by { _1[:name] }["STRAT3"][:label]).to eq("Level of randomization factor: Age at Consent")
      expect(en.props[:subjects].first).to include(label: "Study Identifier", data_type: "Text")
      expect(en.props[:subjects].index_by { _1[:name] }["ARMCD"][:codelist]).to eq(oid: "CL.ARM", name: "Arm")

      # spec の設定で文が変わる: 適格性の確認後に登録・治療終了日なし・撤回日の項目なし・割付なし（施設の因子は「施設」）
      spec["study"]["subjects"] = { "registration" => "after_eligibility", "withdrawal_data" => "exclude",
                                    "observation_end" => spec["study"]["subjects"]["observation_end"].except("withdrawal_date") }
      spec["randomization"]["factors"] = [ { "item" => "SYS.SITE" } ]
      by = described_class.new(spec, lang: "ja").props[:subjects].index_by { _1[:name] }
      expect(by["ENRLDT"][:source]).to eq("EDC に症例を登録した日（SYS.ENRLDT。適格性の確認後に登録）")
      expect(by["ELIGDT"][:source]).to eq("登録日と同じ（適格と判定して登録する試験）")
      expect(by["TRTEDT"][:source]).to eq("空（spec の study.subjects.treatment_end がない）")
      expect(by["WDDT"][:source]).to start_with("スクリーニング脱落のときに症例の画面で入れた日")
      expect(by["WDUSE"][:source]).to include("今の spec では exclude")
      expect(by["STRAT1"][:label]).to eq("割付因子の水準: 施設")
      expect(by.keys.last).to eq("STRAT1")
      spec["study"].delete("subjects")
      spec.delete("randomization")
      rows = described_class.new(spec, lang: "ja").props[:subjects]
      expect(rows.map { _1[:name] }).to eq(Exports::DataFiles::SUBJECT_COLUMNS.map(&:first))
      by = rows.index_by { _1[:name] }
      expect(by["RANDDT"][:source]).to eq("空（割付のない試験）")
      expect(by["ENDDT"][:source]).to eq("症例の画面で完了・中止・スクリーニング脱落にしたときに入れた日")
      expect(by["WDDT"][:source]).to eq("症例の画面で中止・スクリーニング脱落と同時に記録した同意撤回日")
      expect(by["ENRLDT"][:source]).to include("同意取得後に登録")
    end

    it "症例の表（SUBJECTS）の群ごとの割付（DS-09 決定 22）: 層の列は割付をまたいで並べ、割付の id を付ける。決まった群は ARMCD・ARM の出どころに" do
      cohort_spec!(spec)
      spec["randomizations"]["list"][1]["factors"] = [ { "item" => "SYS.SITE", "weight" => 1 } ]
      rows = ja.props[:subjects]
      expect(rows.map { _1[:name] }.last(6)).to eq(%w[RANDNO STRAT1 STRAT2 STRAT3 STRAT4].unshift("ARM"))
      by = rows.index_by { _1[:name] }
      expect(by["STRAT1"]).to include(label: "割付因子の水準: ECOG PS（RB）", source: "割付 RB の割付のときの因子 ECOG.ECOG101 の水準のコード（ほかの割付の症例は空）")
      expect(by["STRAT4"][:label]).to eq("割付因子の水準: 施設（RC）")
      expect(by["ARMCD"][:source]).to include("割付のない群の症例は決まった群")
      expect(by["RANDDT"][:source]).to eq("割付した日（SYS.RANDDT）")
      expect(ja.props[:codelists].last[:items].map { _1[:code] }).to eq(%w[BA BP CA CP XA])
    end

    it "同じ症例の再割付（DS-09 決定 23）: 段の割付日は RANDDT の後、段ごとの群の列と CL.ARM2、前の段の群の因子は「1 段目の群」" do
      rerand_spec!(spec)
      rows = ja.props[:subjects]
      names = rows.map { _1[:name] }
      expect(names[names.index("RANDDT"), 2]).to eq(%w[RANDDT RANDDT2])
      expect(names.last(10)).to eq(%w[ARMCD ARM RANDNO ARMCD2 ARM2 RANDNO2 STRAT1 STRAT2 STRAT3 STRAT4])
      by = rows.index_by { _1[:name] }
      expect(by["RANDDT2"][:source]).to eq("2 段目の割付（再割付）をした日（SYS.RANDDT2）。その段を割り付けていない症例は空")
      expect(by["ARMCD2"]).to include(label: "2 段目の群のコード（キーオープン）")
      expect(by["ARMCD2"][:source]).to eq("2 段目に割り付けた群のコード（spec の 2 段目の割付の群）")
      expect(by["ARMCD2"][:codelist]).to include(oid: "CL.ARM2")
      expect(by["STRAT4"][:label]).to eq("割付因子の水準: 1 段目の群（R2S）")
      cls = ja.props[:codelists].last(2)
      expect(cls.map { _1.slice(:oid, :used_by) }).to eq([ { oid: "CL.ARM", used_by: [ "SUBJECTS.ARMCD" ] },
                                                          { oid: "CL.ARM2", used_by: [ "SUBJECTS.ARMCD2" ] } ])
      expect(cls.last[:items].map { _1[:code] }).to eq(%w[M O S T])
      expect(en.props[:subjects].find { _1[:name] == "STRAT4" }[:label]).to include("Stage 1 arm")
    end

    it "英語の画面では英語の名前（英語がなければ日本語）" do
      props = en.props
      expect(props[:forms].find { _1[:oid] == "DM" }[:name]).to eq("Demographics")
      expect(props[:events].find { _1[:oid] == "W4" }[:window]).to eq("Day 29 from Randomization date (-3 to +3 days)")
      spec["forms"].find { _1["oid"] == "DM" }["name"] = "日本語だけ"
      expect(described_class.new(spec, lang: "en").props[:forms].find { _1[:oid] == "DM" }[:name]).to eq("日本語だけ")
    end
  end

  describe "要素の置き場所と属性の表（AI の変更とレビュー。DS-03 8.3）" do
    it "項目・フォームとそのフォームの項目のチェックはフォームに、ほかは種類にまとめる" do
      expect(ja.place("item:AE.AEIRR")).to include(group: "AE 有害事象", name: "AEIRR インフュージョンリアクション")
      expect(ja.place("form:AE")).to include(group: "AE 有害事象", name: "フォーム全体（名前・項目グループなど）")
      expect(ja.place("check:EC.AE.001")).to include(group: "AE 有害事象", name: "EC.AE.001 転帰日 ≧ 発現日")
      expect(ja.place("codelist:CL.NY")).to include(group: "コードリスト")
      expect(ja.place("study")).to include(group: "試験")
      # フォームは spec の順、ほかはフォームの後
      expect(ja.place("item:DM.AGE")[:order]).to be < ja.place("item:AE.AEIRR")[:order]
      expect(ja.place("codelist:CL.NY")[:order]).to be > ja.place("item:AE.AEIRR")[:order]
      expect(en.place("item:AE.AEIRR")).to include(group: "AE Adverse Events", name: "AEIRR Infusion-related Reaction")
    end

    it "前と後があれば変わった属性だけ、片方だけならその側のすべての属性を出す" do
      old = item(spec, "DM", "AGE")
      new = old.merge("derivation" => "age(DM.BRTHDAT, IC.DSSTDAT) + 1")
      rows = ja.attr_rows("item:DM.AGE", old, new)
      expect(rows.sole).to include(attr: "自動計算", expression: true)
      expect(rows.sole[:after]).to include(raw: "age(DM.BRTHDAT, IC.DSSTDAT) + 1")
      added = ja.attr_rows("item:DM.AGE", nil, old)
      expect(added.map { _1[:attr] }).to include("OID", "ラベル", "自動計算")
      expect(added.find { _1[:attr] == "ラベル" }).to include(before: "-", after: "年齢（同意取得時） / Age at Consent")
      expect(ja.attr_rows("item:DM.AGE", old, nil).find { _1[:attr] == "OID" }).to include(before: "AGE", after: "-")
    end
  end

  describe "読める差分" do
    let(:revised) do
      Marshal.load(Marshal.dump(spec)).tap do |s|
        age = item(s, "DM", "AGE")
        age["derivation"] = "age(DM.BRTHDAT, IC.DSSTDAT) + 1"
        age["label"] = { "ja" => "年齢", "en" => "Age" }
        s["edit_checks"].reject! { _1["oid"] == "EC.VS.002" }
      end
    end

    it "要素ごとに分類と、属性の前と後（式は読める形も）を出す" do
      changes = described_class.new(revised, base: spec, lang: "ja").props[:changes]
      age = changes.find { _1[:key] == "item:DM.AGE" }
      expect(age).to include(op: "change", op_label: "変更", kind: "項目", name: "DM.AGE 年齢", migration: "再チェック", breaking: false)
      expect(age[:details]).to contain_exactly(
        { attr: "ラベル", expression: false, before: "年齢（同意取得時） / Age at Consent", after: "年齢 / Age" },
        { attr: "自動計算", expression: true,
          before: { raw: "age(DM.BRTHDAT, IC.DSSTDAT)", text: "「同意取得・同意取得日」 の時点の満年齢（生年月日 「生年月日」）" },
          after: { raw: "age(DM.BRTHDAT, IC.DSSTDAT) + 1", text: "(「同意取得・同意取得日」 の時点の満年齢（生年月日 「生年月日」）) + 1" } }
      )
      # ハッシュの値はキーの並びを決めて出す（DB の jsonb は max・min の順に持つが、前と後で入れ替わらないように）
      weight = item(revised, "VS", "WEIGHT").merge("range" => { "min" => 30, "max" => 250 })
      rows = ja.attr_rows("item:VS.WEIGHT", item(spec, "VS", "WEIGHT").merge("range" => { "max" => 250, "min" => 20 }), weight)
      expect(rows.sole).to include(before: "min: 20, max: 250", after: "min: 30, max: 250")
      # 削除した要素は前の改訂の名前で出し、既存データに影響する変更の印を付ける
      removed = changes.find { _1[:key] == "check:EC.VS.002" }
      expect(removed).to include(op: "remove", name: "EC.VS.002 拡張期血圧 < 収縮期血圧", migration: "不可", breaking: true, details: [])
    end

    it "選択肢の並び・表示と項目グループの見出しも読める形で出す（「items の順」「items[F].decode」の値を - にしない）" do
      after = Marshal.load(Marshal.dump(spec)).tap do |s|
        sex = s["codelists"].find { _1["oid"] == "CL.SEX" }
        sex["items"].reverse!
        sex["items"].find { _1["code"] == "F" }["decode"] = { "ja" => "女", "en" => "Female" }
        s["forms"].find { _1["oid"] == "IE" }["item_groups"].find { _1["oid"] == "IE_UNMET" }["label"] = "満たさない基準"
      end
      changes = described_class.new(after, base: spec, lang: "ja").props[:changes]
      sex = changes.find { _1[:key] == "codelist:CL.SEX" }
      expect(sex).to include(migration: "付け替え", breaking: false)
      expect(sex[:details]).to contain_exactly(
        { attr: "選択肢の並び", expression: false, before: "M 男性, F 女性", after: "F 女, M 男性" },
        { attr: "選択肢 F の表示", expression: false, before: "女性 / Female", after: "女 / Female" }
      )
      expect(changes.find { _1[:key] == "form:IE" }[:details]).to include(a_hash_including(attr: "項目グループ IE_UNMET のラベル", after: "満たさない基準"))
      expect(described_class.new(after, base: spec, lang: "en").props[:changes].find { _1[:key] == "codelist:CL.SEX" }[:details].map { _1[:attr] })
        .to contain_exactly("Order of Choices", "Choices F: Label")
    end

    it "Visit のフォームの並びも読める形で出し、付け替えだけ（データの移行なし）とする（画面編集。2026-12-18）" do
      after = Marshal.load(Marshal.dump(spec)).tap { |s| s["events"].find { _1["oid"] == "SCR" }["forms"] = %w[IC IE DM VS ECOG] }
      scr = described_class.new(after, base: spec, lang: "ja").props[:changes].find { _1[:key] == "event:SCR" }
      expect(scr).to include(migration: "付け替え", breaking: false)
      expect(scr[:details]).to eq([ { attr: "フォームの並び", expression: false, before: "IC, DM, IE, VS, ECOG", after: "IC, IE, DM, VS, ECOG" } ])
    end
  end
end
