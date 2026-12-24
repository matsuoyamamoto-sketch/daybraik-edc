# frozen_string_literal: true

require "rails_helper"

# ダミーデータ（DS-12 決定 23。段階 15 の 15-3）: 版の spec だけから、データの出力と同じ形の行を作る。同じシード値なら同じデータ、
# 実施中の試験のように（作成日より後の Visit はない・中止・脱落）、値は入力の規則（範囲・選択肢・桁・部分日付・表示の条件・自動計算・
# Visit の予定）に合い、欠測を指定の割合で混ぜ、割付のある試験はダミーの群を付ける
RSpec.describe Exports::Dummy do
  let(:now) { Time.zone.parse("2026-12-14T03:00:00Z") }
  let(:today) { now.in_time_zone("Asia/Tokyo").to_date }
  let(:spec) { JSON.parse(EdcSpec::Loader.load(sample_yaml("DUMMY-T")).first.to_json) }
  let(:defn) { DataCapture::Definition.new(spec) }
  let(:datasets) do
    ApplicationRecord.lease_connection.select_all("SELECT dataset, form_oid, array_to_string(group_oids, ' ') AS group_oids FROM export_datasets($1::jsonb)",
                                                  "spec", [ spec.to_json ]).to_a
  end
  let(:forms) { datasets.map { _1["form_oid"] }.uniq }

  def build(spec: self.spec, **opts)
    options = { "subjects" => 40, "site_count" => 3, "seed" => 11, "missing_rate" => 5 }.merge(opts.transform_keys(&:to_s))
    described_class.new(spec:, datasets:, options:, now:, tz: "Asia/Tokyo", lang: "ja")
  end

  def rows_of(gen) = forms.flat_map { gen.items(_1) }
  def date_of(gen, subject, event, item, form: "VS") = gen.items(form).find { _1.values_at("subject_no", "event_oid", "item_oid") == [ subject, event, item ] }&.dig("value")

  it "同じシード値・作成日なら同じデータで、シード値が違えば違うデータになる", urs: "URS-EXP-008" do
    a = build
    b = build
    expect(b.subjects).to eq(a.subjects)
    expect(rows_of(b)).to eq(rows_of(a))
    expect(rows_of(build(seed: 12))).not_to eq(rows_of(a))
  end

  it "症例は DUMMY-001 から施設 D01〜に振り、状態と日付は実施中の試験のように並ぶ（作成日より後はない）", urs: "URS-EXP-008" do
    gen = build(seed: 12) # すべての状態が出るシード値（追跡調査の間隔を spec の window の 84 日にして、シード値 11 では脱落が出なくなった）
    subjects = gen.subjects
    expect(subjects.map { _1["subject_no"] }).to match_array((1..40).map { format("DUMMY-%03d", _1) })
    expect(subjects.map { _1["site_code"] }.uniq).to eq(%w[D01 D02 D03])
    expect(subjects.map { _1.values_at("site_code", "subject_no") }).to eq(subjects.map { _1.values_at("site_code", "subject_no") }.sort)
    expect(subjects.map { _1["status"] }.uniq).to include("completed", "discontinued", "screen_failed", "randomized", "treatment_ended")
    subjects.each do |s|
      ended = %w[completed discontinued screen_failed].include?(s["status"])
      expect(s["ended_on"].present?).to eq(ended), s["subject_no"]
      expect(s["enrolled_on"]).to be <= today
      expect([ s["eligibility_confirmed_on"], s["randomized_on"], s["treatment_ended_on"], s["ended_on"] ].compact)
        .to all(be >= s["enrolled_on"]).and all(be <= today)
      # 治療終了日は治療終了のフォーム（DSEOT）の Visit の日で、割付日と観察終了日の間（DS-05 4.2）
      expect(s["treatment_ended_on"]).to be_present if s["status"] == "treatment_ended"
      expect(s["treatment_ended_on"]).to be_nil if %w[screening enrolled randomized screen_failed].include?(s["status"])
      expect(s["treatment_ended_on"]).to be_between(s["randomized_on"], s["ended_on"] || today) if s["treatment_ended_on"]
      expect(date_of(gen, s["subject_no"], "EOT", "DSSTDAT", form: "DSEOT")).to eq(s["treatment_ended_on"]&.iso8601) if s["treatment_ended_on"]
      if %w[randomized treatment_ended completed discontinued].include?(s["status"])
        expect(s["randomized_on"]).to eq(s["eligibility_confirmed_on"])
        expect(s["arm_code"]).to be_in(%w[A B])
        expect(s["arm"]).to eq(s["arm_code"] == "A" ? "XY-123 群" : "プラセボ群")
      else
        expect(s.values_at("randomized_on", "eligibility_confirmed_on", "arm_code")).to eq([ nil, nil, nil ])
      end
    end
    expect(gen.arms).to eq([ { code: "A", label: "XY-123 群" }, { code: "B", label: "プラセボ群" } ])
    # 観察終了の終了理由は状態に合う（完了は COMPLETED、中止はほか。欠測の行は除く）
    reasons = gen.items("DSEOS").select { _1["item_oid"] == "DSDECOD" && _1["value"] }.to_h { [ _1["subject_no"], _1["value"] ] }
    expect(reasons).not_to be_empty
    reasons.each do |no, code|
      status = subjects.find { _1["subject_no"] == no }["status"]
      expect(code == "COMPLETED").to eq(status == "completed"), "#{no} #{status} #{code}"
    end
    rows = rows_of(gen)
    expect(rows.map { _1["entered_at"] }.max).to be <= now
    expect(rows.select { _1["data_type"] == "date" && _1["value"] }.map { Date.iso8601(_1["value"]) }.max).to be <= today
  end

  it "Visit の日付は window に沿う（割付日が Day 1。W4 は Day 29 ± 3、スクリーニングは Day -28〜-1）", urs: "URS-EXP-008" do
    gen = build
    checked = gen.subjects.select { _1["randomized_on"] }.count do |s|
      rand = date_of(gen, s["subject_no"], "RAND", "VSDAT")
      w4 = date_of(gen, s["subject_no"], "W4", "VSDAT")
      scr = date_of(gen, s["subject_no"], "SCR", "VSDAT")
      expect(Date.iso8601(rand)).to eq(s["randomized_on"]) if rand
      expect((Date.iso8601(w4) - s["randomized_on"]).to_i).to be_between(25, 31) if w4
      expect((Date.iso8601(scr) - s["randomized_on"]).to_i).to be_between(-28, -1) if scr
      expect(Date.iso8601(scr)).to eq(s["enrolled_on"]) if scr # 登録日は最初の Visit
      w4
    end
    expect(checked).to be >= 10
  end

  it "起点が日付の項目の Visit は、その項目のフォームを使う Visit の日から数える（DS-05 7.2）", urs: "URS-EXP-008" do
    spec["events"].find { _1["oid"] == "W4" }["window"]["anchor"] = "IC.DSSTDAT" # 同意取得日（SCR のフォーム）
    gen = build(spec:)
    checked = gen.subjects.count do |s|
      scr = date_of(gen, s["subject_no"], "SCR", "VSDAT")
      w4 = date_of(gen, s["subject_no"], "W4", "VSDAT")
      next false unless scr && w4

      expect((Date.iso8601(w4) - Date.iso8601(scr)).to_i).to be_between(25, 31), s["subject_no"] # SCR の日を Day 1 に Day 29 ± 3
      true
    end
    expect(checked).to be >= 10
  end

  it "値は入力の規則に合う: 正規化しても変わらず、自動計算は計算した値、表示の条件で隠れる項目は空", urs: "URS-EXP-008" do
    gen = build(missing_rate: 0)
    rows = rows_of(gen)
    rows.each do |r|
      item = defn.item(r["form_oid"], r["item_oid"])
      expect(r["state"]).to eq("value")
      value, error = DataCapture::Normalize.call(item, defn, r["value"])
      expect([ value&.value, error ]).to eq([ r["value"], nil ]), "#{r['form_oid']}.#{r['item_oid']} = #{r['value']}"
      expect(r["source"]).to eq(item.derivation ? "derived" : "entry")
    end
    # 年齢 = age(生年月日, 同意取得日)。生年月日は 20〜85 歳
    gen.subjects.first(10).each do |s|
      age = gen.items("DM").find { _1["subject_no"] == s["subject_no"] && _1["item_oid"] == "AGE" } or next
      expect(age["value"].to_i).to be_between(19, 86)
    end
    # 繰り返す行は症例ごとに 0〜4。継続中（AEONGO が N でない）の行に終了日はなく、終了日は開始日より後
    ae = gen.items("AE").group_by { _1.values_at("subject_no", "row_no") }
    expect(ae.keys.group_by(&:first).values.map(&:size).max).to be <= 4
    ae.each_value do |cells|
      v = cells.to_h { [ _1["item_oid"], _1["value"] ] }
      expect(v.key?("AEENDAT")).to be(false) unless v["AEONGO"] == "N"
      expect(v["AEENDAT"]).to be >= v["AESTDAT"][0, v["AEENDAT"].size] if v["AEENDAT"] && v["AESTDAT"]
    end
    expect(gen.items("AE").select { _1["item_oid"] == "AETERM" }.map { _1["value"] }).to all(match(/\A有害事象名 \d+\z/))
    expect(gen.items("DM").map { _1["form_status"] }.uniq).to eq([ "complete" ])
    # 並びは export_item_rows と同じ（施設・症例・Visit 番号・Visit・回・フォーム・グループ・行）
    keys = gen.items("VS").map { _1.values_at("site_code", "subject_no") + [ _1["visitnum"].to_f, _1["repeat_no"] ] }
    expect(keys).to eq(keys.sort)
  end

  it "欠測は指定の割合で空か未実施にし、自由記載は長さの上限で切る", urs: "URS-EXP-008" do
    none = rows_of(build(missing_rate: 0))
    half = rows_of(build(missing_rate: 50))
    expect(none.count { _1["state"] == "not_done" }).to eq(0)
    entry = half.count { _1["source"] == "entry" }
    expect(half.count { _1["state"] == "not_done" }.fdiv(entry)).to be_between(0.2, 0.45)
    expect(half.count { _1["state"] == "not_done" && !_1["value"].nil? }).to eq(0)

    short = JSON.parse(spec.to_json)
    find_item(short, "AE", "AETERM")["length"] = 4
    expect(build(spec: short, missing_rate: 0).items("AE").select { _1["item_oid"] == "AETERM" }.map { _1["value"] }.uniq).to eq([ "有害事象" ])
  end

  it "割付番号は割付日・症例番号の順に R0001…、因子の水準は水準のコード・選択肢・施設番号から選び、群のほかの値は因子で変わらない（DS-12 20.10）", urs: "URS-EXP-008" do
    with_site = JSON.parse(spec.to_json)
    with_site["randomization"]["factors"] << { "item" => Randomization::Design::SITE_FACTOR, "weight" => 1 }
    gen = build(spec: with_site)
    allocated = gen.subjects.select { _1["randomized_on"] }.sort_by { _1.values_at("randomized_on", "subject_no") }
    expect(allocated.size).to be > 3
    expect(allocated.map { _1["allocation_no"] }).to eq((1..allocated.size).map { format("R%04d", _1) })
    expect(allocated.map { _1["levels"].size }.uniq).to eq([ 4 ])
    expect(allocated.map { _1["levels"][3] }).to eq(allocated.map { _1["site_code"] }) # 施設の因子は施設番号
    expect(allocated.map { _1["levels"][0] }.uniq - %w[0 1]).to eq([])                 # 水準のコード
    expect(allocated.map { _1["levels"][1] }.uniq - %w[M F]).to eq([])                 # 水準がなければ選択肢
    plain = build
    expect(gen.subjects.map { _1.except("levels") }).to eq(plain.subjects.map { _1.except("levels") })
    expect(rows_of(gen)).to eq(rows_of(plain))
  end

  it "群ごとの割付: 症例の群を群の項目に入れ、その群の割付の群か決まった群を付ける。水準は層の列の並び（DS-09 決定 22）", urs: %w[URS-EXP-008 URS-RND-014] do
    cohort = cohort_spec!(JSON.parse(spec.to_json))
    gen = build(spec: cohort)
    expect(gen.arms.map { _1[:code] }).to eq(%w[BA BP CA CP XA])
    part = gen.items("DM").select { _1["item_oid"] == "DMCOHORT" }.to_h { [ _1["subject_no"], _1["value"] ] }
    enrolled = gen.subjects.select { _1["eligibility_confirmed_on"] }
    expect(enrolled.map { part[_1["subject_no"]] }.uniq).to contain_exactly("A", "B", "C")
    enrolled.each do |s|
      case part[s["subject_no"]]
      when "A"
        expect(s).to include("arm_code" => "XA", "arm" => "XY-123 群（パート A）", "randomized_on" => nil)
        expect(s.keys).not_to include("allocation_no", "levels")
        expect(s["status"]).not_to eq("randomized")
      when "B"
        expect(s["arm_code"]).to be_in(%w[BA BP])
        expect(s["levels"].size).to eq(3) # RB の因子 3 つ（RC は因子なし）
      when "C"
        expect(s["arm_code"]).to be_in(%w[CA CP])
        expect(s["levels"]).to eq([ nil, nil, nil ])
      end
    end
    expect(gen.subjects.flat_map(&:keys)).not_to include("rand_id")
    expect(rows_of(build(spec: cohort))).to eq(rows_of(gen))
  end

  it "同じ症例の再割付: 1 段目の群が対象の群に入る症例を、2 段目の割付の Visit の日に段の群から割り付ける。割付番号は段をまたいで割付日の順" \
     "（DS-09 決定 23）", urs: %w[URS-EXP-008 URS-RND-016] do
    rr = rerand_spec!(JSON.parse(spec.to_json))
    sets = ApplicationRecord.lease_connection.select_all("SELECT dataset, form_oid, array_to_string(group_oids, ' ') AS group_oids FROM export_datasets($1::jsonb)",
                                                         "spec", [ rr.to_json ]).to_a
    options = { "subjects" => 60, "site_count" => 3, "seed" => 11, "missing_rate" => 5 }
    gen = described_class.new(spec: rr, datasets: sets, options:, now:, tz: "Asia/Tokyo", lang: "ja")
    staged = gen.subjects.select { _1["rand_dates"].key?("2") }
    expect(staged.size).to be >= 3
    expect(staged.map { _1["arm_code2"] }.uniq.size).to be >= 2
    staged.each do |s|
      no = s["subject_no"]
      rand2 = s["rand_dates"]["2"]
      expect(s["arm_code2"]).to be_in(s["arm_code"] == "A" ? %w[M O S T] : %w[S T]) # R2 は 1 段目が A の症例だけ
      expect(s["arm2"]).to eq({ "M" => "維持療法群", "O" => "経過観察群", "S" => "救援療法 X 群", "T" => "救援療法 Y 群" }.fetch(s["arm_code2"]))
      expect(rand2).to be > s["randomized_on"]
      expect(rand2).to be <= today
      expect(s["treatment_ended_on"]).to be_nil.or(be >= rand2)
      resp = gen.items("RESP").find { _1.values_at("subject_no", "event_oid", "item_oid") == [ no, "RAND2", "RSDAT" ] }
      expect(resp["value"]).to eq(rand2.iso8601) if resp&.dig("value")
      w8 = date_of(gen, no, "W8", "VSDAT")
      expect((Date.iso8601(w8) - rand2).to_i).to be_between(25, 31) if w8 # W8 の起点は 2 段目の割付日（SYS.RANDDT2）
      expect(s["levels"].size).to eq(4)
      expect(s["levels"][3]).to eq(%w[S T].include?(s["arm_code2"]) ? s["arm_code"] : nil) # R2S は 1 段目の群で層別
    end
    gen.subjects.reject { _1["rand_dates"].key?("2") }.each { expect(_1.keys).not_to include("arm_code2", "allocation_no2") }
    numbers = gen.subjects.flat_map { |s| [ [ s["randomized_on"], s["subject_no"], 1, s["allocation_no"] ] ] +
                                          s["rand_dates"].map { |_k, d| [ d, s["subject_no"], 2, s["allocation_no2"] ] } }
                         .select(&:first).sort_by { _1.take(3) }.map(&:last)
    expect(numbers).to eq((1..numbers.size).map { format("R%04d", _1) })
    expect(gen.subjects.flat_map(&:keys).grep(/rand_id/)).to eq([])
    again = described_class.new(spec: rr, datasets: sets, options:, now:, tz: "Asia/Tokyo", lang: "ja")
    expect(again.subjects).to eq(gen.subjects)
  end

  it "同じ症例の再割付: 治療終了の後の段は割り付けない（治療終了のフォームを 2 段目の割付の Visit より前の W4 に置いた spec）",
     urs: %w[URS-EXP-008 URS-RND-016] do
    rr = rerand_spec!(JSON.parse(spec.to_json))
    rr["events"].find { _1["oid"] == "W4" }["forms"] << "DSEOT"
    sets = ApplicationRecord.lease_connection.select_all("SELECT dataset, form_oid, array_to_string(group_oids, ' ') AS group_oids FROM export_datasets($1::jsonb)",
                                                         "spec", [ rr.to_json ]).to_a
    gen = described_class.new(spec: rr, datasets: sets, options: { "subjects" => 60, "site_count" => 3, "seed" => 11, "missing_rate" => 5 },
                              now:, tz: "Asia/Tokyo", lang: "ja")
    expect(gen.subjects.count { _1["treatment_ended_on"] }).to be >= 3
    expect(gen.subjects.map { _1["rand_dates"] }.uniq).to eq([ {} ])
  end

  it "割付のない試験は群を付けず、適格の症例は登録の状態にする", urs: "URS-EXP-008" do
    plain = JSON.parse(spec.to_json).except("randomization")
    gen = build(spec: plain)
    expect(gen.arms).to eq([])
    expect(gen.subjects.map { _1["status"] }.uniq).to include("enrolled").and(satisfy { !_1.include?("randomized") })
    expect(gen.subjects.map { _1["randomized_on"] }.uniq).to eq([ nil ])
  end
end
