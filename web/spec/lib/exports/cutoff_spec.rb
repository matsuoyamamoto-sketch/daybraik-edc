# frozen_string_literal: true

require "rails_helper"

# データの出力のカットオフ（DS-12 決定 24。段階 15 の 15-4）: DB の関数が返した形の行を、カットオフの日の時点の形に直す。
# 臨床の日付（spec の cutoff_date）で行・値を選び、Visit（回）の日付で基準の日付のないデータセットを切り、終了の日付（cutoff_end）が
# 後なら空にして継続中の印を付けて置き換える。症例はカットオフの時点に戻す
RSpec.describe Exports::Cutoff do
  let(:spec) { JSON.parse(EdcSpec::Loader.load(sample_yaml("CUT-T")).first.to_json) }
  let(:datasets) do
    ApplicationRecord.lease_connection.select_all(
      "SELECT dataset, form_oid, array_to_string(group_oids, ' ') AS group_oids, repeating FROM export_datasets($1::jsonb)",
      "spec", [ spec.to_json ]
    ).to_a
  end
  let(:dataset_of) { datasets.flat_map { |d| d["group_oids"].split.map { [ [ d["form_oid"], _1 ], d["dataset"] ] } }.to_h }

  def cut(spec: self.spec, date: "2026-06-05") = described_class.new(spec:, datasets:, date:)

  # export_item_rows の形の 1 行
  def row(form, group, item, value, event: "SCR", row_no: 1, state: "value", subject: "001", repeat: 1)
    { "dataset" => dataset_of.fetch([ form, group ]), "site_code" => "11", "subject_no" => subject, "excluded" => false,
      "event_oid" => event, "visitnum" => nil, "repeat_no" => repeat, "form_oid" => form, "form_status" => "complete",
      "group_oid" => group, "row_no" => row_no, "row_removed" => false, "item_oid" => item, "data_type" => "text",
      "state" => state, "value" => state == "value" ? value : nil, "masked" => false, "source" => "manual", "version" => 1,
      "entered_by" => "crc", "entered_at" => nil, "updated_by" => "crc", "updated_at" => nil }
  end

  def picked(rows) = rows.map { _1.values_at("event_oid", "item_oid", "row_no", "value") }

  def scr_visit(event: "SCR", ic: "2026-06-01", vs: "2026-06-10", ecog: "2026-06-03")
    { "IC" => [ row("IC", "IC_MAIN", "DSSTDAT", ic, event:) ],
      "VS" => [ row("VS", "VS_MAIN", "VSDAT", vs, event:), row("VS", "VS_MAIN", "SYSBP", "120", event:) ],
      "ECOG" => [ row("ECOG", "ECOG_MAIN", "RSDAT", ecog, event:), row("ECOG", "ECOG_MAIN", "ECOG101", "1", event:) ],
      "DM" => [ row("DM", "DM_MAIN", "SEX", "M", event:) ],
      "IE" => [ row("IE", "IE_MAIN", "IEYN", "Y", event:) ] }
  end

  it "症例: 登録日がカットオフより後の症例を外し、後の日付を空にして状態をその時点に戻す（同意撤回はそのまま。治療終了日も戻す）", urs: "URS-EXP-009" do
    c = cut
    base = { "site_code" => "11", "consent_withdrawn_on" => nil, "withdrawal_data_use" => nil, "excluded" => false, "treatment_ended_on" => nil }
    rows = [
      base.merge("subject_no" => "001", "status" => "completed", "enrolled_on" => "2026-05-01", "eligibility_confirmed_on" => "2026-05-10",
                 "randomized_on" => "2026-05-12", "treatment_ended_on" => "2026-05-30", "ended_on" => "2026-06-20"),
      base.merge("subject_no" => "002", "status" => "randomized", "enrolled_on" => "2026-05-20", "eligibility_confirmed_on" => "2026-06-01",
                 "randomized_on" => "2026-06-10", "ended_on" => nil),
      base.merge("subject_no" => "003", "status" => "screen_failed", "enrolled_on" => "2026-06-01", "eligibility_confirmed_on" => nil,
                 "randomized_on" => nil, "ended_on" => "2026-06-08", "consent_withdrawn_on" => "2026-06-08", "withdrawal_data_use" => "exclude",
                 "excluded" => true),
      base.merge("subject_no" => "004", "status" => "discontinued", "enrolled_on" => "2026-04-01", "eligibility_confirmed_on" => "2026-04-05",
                 "randomized_on" => "2026-04-06", "ended_on" => "2026-06-05"),
      base.merge("subject_no" => "005", "status" => "screening", "enrolled_on" => "2026-06-06", "eligibility_confirmed_on" => nil,
                 "randomized_on" => nil, "ended_on" => nil),
      base.merge("subject_no" => "006", "status" => "treatment_ended", "enrolled_on" => "2026-05-02", "eligibility_confirmed_on" => "2026-05-03",
                 "randomized_on" => "2026-05-04", "treatment_ended_on" => "2026-06-15", "ended_on" => nil)
    ]
    out = c.subjects(rows)
    expect(out.map { _1.values_at("subject_no", "status", "eligibility_confirmed_on", "randomized_on", "treatment_ended_on", "ended_on") }).to eq(
      [ [ "001", "treatment_ended", "2026-05-10", "2026-05-12", "2026-05-30", nil ], [ "002", "enrolled", "2026-06-01", nil, nil, nil ],
        [ "003", "screening", nil, nil, nil, nil ], [ "004", "discontinued", "2026-04-05", "2026-04-06", nil, "2026-06-05" ],
        [ "006", "randomized", "2026-05-03", "2026-05-04", nil, nil ] ]
    )
    expect(out[2]).to include("consent_withdrawn_on" => "2026-06-08", "excluded" => true) # 同意撤回と除外の印は今のまま
    expect(c.rows([ row("DM", "DM_MAIN", "SEX", "F", subject: "005") ])).to eq([]) # 外した症例の行も出さない
    expect(c.finish.summary).to include("date" => "2026-06-05", "subjects_excluded" => 1, "subjects_rolled_back" => 4)
  end

  it "each_row は Visit（回）ごとに読みながら返す（全件を読み終わる前に出す。結果は rows と同じ）" do
    source = %w[SCR W4 EOT].map { |e| row("DM", "DM_MAIN", "SEX", "F", event: e) }
    read = 0
    lazy = Enumerator.new { |y| source.each { read += 1; y << _1 } }
    seen = []
    cut.each_row(lazy) { |r| seen << [ r["event_oid"], read ] }
    expect(seen).to eq([ [ "SCR", 2 ], [ "W4", 3 ], [ "EOT", 3 ] ])
    expect(cut.each_row(lazy).to_a).to eq(cut.rows(source))
  end

  it "症例: 2 段目からの割付日（rand_dates）もカットオフより後の段を除く。前の段だけなら変えない（DS-09 決定 23）", urs: %w[URS-EXP-009 URS-RND-016] do
    c = cut
    base = { "site_code" => "11", "status" => "randomized", "enrolled_on" => "2026-04-01", "eligibility_confirmed_on" => "2026-04-02",
             "randomized_on" => "2026-04-03", "treatment_ended_on" => nil, "ended_on" => nil, "consent_withdrawn_on" => nil,
             "withdrawal_data_use" => nil, "excluded" => false }
    rows = [ base.merge("subject_no" => "001", "rand_dates" => { "2" => "2026-05-01", "3" => "2026-06-10" }.to_json),
             base.merge("subject_no" => "002", "rand_dates" => { "2" => "2026-06-05" }),
             base.merge("subject_no" => "003", "rand_dates" => { "2" => "2026-06-06" }) ]
    out = c.subjects(rows)
    expect(out.map { Exports::DataFiles.rand_dates(_1) }).to eq([ { "2" => "2026-05-01" }, { "2" => "2026-06-05" }, {} ])
    expect(out[1]).to eq(rows[1]) # カットオフの日（06-05）の割付は残す
    expect(c.finish.summary).to include("subjects_rolled_back" => 2)
  end

  it "Visit: 基準の日付で値・行を選び、基準の日付のないデータセットは同じ Visit のいちばん早い日で切る", urs: "URS-EXP-009" do
    c = cut
    visits = [ scr_visit, scr_visit(event: "W4", ic: nil, vs: "2026-06-20", ecog: "2026-07-01") ]
    by_form = ->(f) { visits.flat_map { _1[f] || [] }.reject { _1["value"].nil? && _1["state"] == "value" } }
    c.prepare { by_form.call(_1) }
    out = %w[IC VS ECOG DM IE].to_h { [ _1, picked(c.rows(by_form.call(_1))) ] }
    expect(out["IC"]).to eq([ [ "SCR", "DSSTDAT", 1, "2026-06-01" ] ])
    expect(out["VS"]).to eq([])                                                    # 測定日 06-10 は後: 行ごと外す
    expect(out["ECOG"]).to eq([ [ "SCR", "RSDAT", 1, "2026-06-03" ], [ "SCR", "ECOG101", 1, "1" ] ])
    expect(out["DM"]).to eq([ [ "SCR", "SEX", 1, "M" ] ])                          # SCR の日付はいちばん早い 06-01
    expect(out["IE"]).to eq([ [ "SCR", "IEYN", 1, "Y" ] ])                         # W4 の DM・IE は W4 の日付 06-20 で外す
    expect(c.finish.summary["datasets"]).to include({ "dataset" => "VS", "rows_excluded" => 2, "values_blanked" => 0, "rows_ongoing" => 0,
                                                      "values_replaced" => 0 })
    expect(c.warnings).to eq([])
  end

  it "1 つのデータセットに基準の日付が 2 つ: 後の日付に対応する値だけを空にして印を付ける（cutoff_date の items）", urs: "URS-EXP-009" do
    vs = spec["forms"].find { _1["oid"] == "VS" }["item_groups"][0]["items"]
    vs.insert(1, { "oid" => "HTDAT", "label" => "身長の測定日", "data_type" => "date", "cutoff_date" => { "items" => [ "HEIGHT" ] } },
              { "oid" => "HEIGHT", "label" => "身長", "data_type" => "float" })
    c = cut(spec:)
    rows = [ row("VS", "VS_MAIN", "VSDAT", "2026-06-10"), row("VS", "VS_MAIN", "HTDAT", "2026-06-02"), row("VS", "VS_MAIN", "HEIGHT", "170.5"),
             row("VS", "VS_MAIN", "WEIGHT", "60.2") ]
    out = c.rows(rows)
    expect(out.map { _1.values_at("item_oid", "value", "cut") }).to eq(
      [ [ "VSDAT", nil, true ], [ "HTDAT", "2026-06-02", nil ], [ "HEIGHT", "170.5", nil ], [ "WEIGHT", nil, true ] ]
    )
    rows2 = [ row("VS", "VS_MAIN", "VSDAT", "2026-06-10", event: "W4"), row("VS", "VS_MAIN", "HTDAT", "2026-06-09", event: "W4"),
              row("VS", "VS_MAIN", "HEIGHT", "170.0", event: "W4") ]
    expect(c.rows(rows2)).to eq([]) # 2 つとも後なら行ごと外す
    expect(c.finish.summary["datasets"].sole).to include("dataset" => "VS", "rows_excluded" => 1, "values_blanked" => 2)
  end

  it "横持ち: 後の日付に対応する未実施の値は NOTDONE に入れず CUTITEMS に出す（縦持ちはない）", urs: "URS-EXP-009" do
    vs = spec["forms"].find { _1["oid"] == "VS" }["item_groups"][0]["items"]
    vs.insert(1, { "oid" => "HTDAT", "label" => "身長の測定日", "data_type" => "date", "cutoff_date" => { "items" => [ "HEIGHT" ] } },
              { "oid" => "HEIGHT", "label" => "身長", "data_type" => "float" })
    c = cut(spec:)
    datasets = ApplicationRecord.lease_connection.select_all(
      "SELECT dataset, seq, form_oid, array_to_string(group_oids, ' ') AS group_oids, repeating, label_ja, label_en FROM export_datasets($1::jsonb)",
      "spec", [ spec.to_json ]
    ).to_a
    columns = ApplicationRecord.lease_connection.select_all("SELECT * FROM export_columns($1::jsonb, 'utf8') ORDER BY dataset, seq", "spec",
                                                            [ spec.to_json ]).to_a
    rows = [ row("VS", "VS_MAIN", "VSDAT", "2026-06-10"), row("VS", "VS_MAIN", "HTDAT", "2026-06-02"), row("VS", "VS_MAIN", "HEIGHT", "170.5"),
             row("VS", "VS_MAIN", "WEIGHT", nil, state: "not_done"), row("VS", "VS_MAIN", "SYSBP", nil, state: "not_done") ]
    vs_rows = c.rows(rows)
    vs_rows.find { _1["item_oid"] == "SYSBP" }.merge!("cut" => nil, "value" => nil) # 対応する日付が内の未実施（比べるための行）
    Dir.mktmpdir do |dir|
      Exports::DataFiles.new(dir:, spec:, study_oid: "CUT-T", datasets:, columns:, encoding: "utf8", lang: "ja", tz: "Asia/Tokyo", cutoff: c)
                        .write(subjects: [], items: ->(form) { form == "VS" ? vs_rows : [] })
      wide = CSV.parse(File.read(File.join(dir, "csv/wide/VS.csv"), encoding: "bom|utf-8"), headers: true).map(&:to_h).sole
      expect(wide).to include("HTDAT" => "2026-06-02", "HEIGHT" => "170.5", "VSDAT" => nil, "WEIGHT" => nil, "NOTDONE" => "SYSBP",
                              "CUTITEMS" => "VSDAT,WEIGHT")
      expect(File).not_to exist(File.join(dir, "csv/long/ITEMS.csv"))
    end
  end

  it "繰り返すデータセットで基準の日付が空なら、Visit の日付で切らずに含めて警告に数える", urs: "URS-EXP-009" do
    c = cut
    visit = scr_visit(ic: "2026-06-20", vs: "2026-06-21", ecog: "2026-06-22") # Visit の日付は後（06-20）
    c.prepare { visit[_1] || [] }
    rows = [ row("AE", "AE_MAIN", "AETERM", "事象", row_no: 1), row("AE", "AE_MAIN", "AESTDAT", nil, row_no: 1, state: "not_done") ]
    expect(picked(c.rows(rows))).to eq([ [ "SCR", "AETERM", 1, "事象" ], [ "SCR", "AESTDAT", 1, nil ] ])
    expect(picked(c.rows(visit["DM"]))).to eq([]) # 基準の日付のない繰り返さないデータセットは Visit の日付で外す
    expect(c.finish.warnings).to eq([ { "kind" => "cutoff_no_date", "dataset" => "AE", "count" => 1 } ])
  end

  it "ログの行: 行の日付で切り、終了の日付が後なら空にして継続中の印を付け、置き換える（行がなければ作る）", urs: "URS-EXP-009" do
    c = cut
    ae = ->(n, start, ongo, ende) do
      [ row("AE", "AE_MAIN", "AETERM", "事象 #{n}", event: "LOG", row_no: n), row("AE", "AE_MAIN", "AESTDAT", start, event: "LOG", row_no: n),
        row("AE", "AE_MAIN", "AEONGO", ongo, event: "LOG", row_no: n), (row("AE", "AE_MAIN", "AEENDAT", ende, event: "LOG", row_no: n) if ende) ].compact
    end
    rows = ae.call(1, "2026-06-01", "N", "2026-06-20") + ae.call(2, "2026-06-10", "N", "2026-06-12") +
           ae.call(3, "2026-06", "N", "2026-06") + ae.call(4, nil, "Y", nil) + ae.call(5, "2026-05-01", "N", "2026-06-05")
    rows.find { _1["row_no"] == 4 && _1["item_oid"] == "AESTDAT" }.merge!("state" => "not_done")
    out = c.rows(rows)
    expect(out.map { _1.values_at("row_no", "item_oid", "value", "cut", "cut_ongoing") }).to eq(
      [ [ 1, "AETERM", "事象 1", nil, true ], [ 1, "AESTDAT", "2026-06-01", nil, true ], [ 1, "AEONGO", "Y", true, true ],
        [ 1, "AEENDAT", nil, true, true ],
        [ 3, "AETERM", "事象 3", nil, nil ], [ 3, "AESTDAT", "2026-06", nil, nil ], [ 3, "AEONGO", "N", nil, nil ], [ 3, "AEENDAT", "2026-06", nil, nil ],
        [ 4, "AETERM", "事象 4", nil, nil ], [ 4, "AESTDAT", nil, nil, nil ], [ 4, "AEONGO", "Y", nil, nil ],
        [ 5, "AETERM", "事象 5", nil, nil ], [ 5, "AESTDAT", "2026-05-01", nil, nil ], [ 5, "AEONGO", "N", nil, nil ],
        [ 5, "AEENDAT", "2026-06-05", nil, nil ] ]
    ) # 2 は発現日が後で外す。3 は部分日付（最も早い日 06-01）で含める。4 は発現日が未実施で含める。5 は終了日がカットオフの日（含む）

    cm = [ row("CM", "CM_MAIN", "CMTRT", "薬 A", event: "LOG"), row("CM", "CM_MAIN", "CMSTDAT", "2026", event: "LOG"),
           row("CM", "CM_MAIN", "CMENDAT", "2026-07", event: "LOG"), row("CM", "CM_MAIN", "CMTRT", "薬 B", event: "LOG", row_no: 2) ]
    out = c.rows(cm)
    expect(out.map { _1.values_at("row_no", "item_oid", "value", "source", "cut") }).to eq(
      [ [ 1, "CMTRT", "薬 A", "manual", nil ], [ 1, "CMSTDAT", "2026", "manual", nil ], [ 1, "CMENDAT", nil, "manual", true ],
        [ 1, "CMONGO", "Y", "cutoff", true ], [ 2, "CMTRT", "薬 B", "manual", nil ] ]
    ) # 継続の行がなければ作る（発生源 cutoff）。開始日のない 2 行目は含める
    expect(out[3]).to include("entered_by" => nil, "version" => nil, "data_type" => "single_choice", "state" => "value")

    c.finish
    expect(c.summary["datasets"]).to contain_exactly(
      { "dataset" => "AE", "rows_excluded" => 1, "values_blanked" => 0, "rows_ongoing" => 1, "values_replaced" => 1 },
      { "dataset" => "CM", "rows_excluded" => 0, "values_blanked" => 0, "rows_ongoing" => 1, "values_replaced" => 1 }
    )
    expect(c.warnings).to contain_exactly({ "kind" => "cutoff_no_date", "dataset" => "AE", "count" => 1 },
                                          { "kind" => "cutoff_partial", "dataset" => "AE", "count" => 1 },
                                          { "kind" => "cutoff_no_date", "dataset" => "CM", "count" => 1 },
                                          { "kind" => "cutoff_partial", "dataset" => "CM", "count" => 1 })
  end

  it "横持ちに足す列は CUTONGO（終了の日付があるデータセットだけ）と CUTITEMS。基準の日付がない spec は切らずに警告する", urs: "URS-EXP-009" do
    c = cut
    expect(c.columns("AE", 13).map { _1.values_at("name", "seq", "sas_type") }).to eq([ [ "CUTONGO", 14, "char" ], [ "CUTITEMS", 15, "char" ] ])
    expect(c.columns("VS", 14).map { _1["name"] }).to eq([ "CUTITEMS" ])
    expect(c.columns("AE", 13).last["sas_length"]).to eq(%w[AETERM AESTDAT AEONGO AEENDAT AETOXGR AESER AEREL AEIRR].join(",").bytesize)

    plain = JSON.parse(spec.to_json)
    plain["forms"].each { |f| f["item_groups"].each { |g| g["items"].each { _1.delete("cutoff_date") } } }
    u = cut(spec: plain)
    expect(u.marked?).to be(false)
    expect(picked(u.rows([ row("VS", "VS_MAIN", "VSDAT", "2026-07-01") ]))).to eq([ [ "SCR", "VSDAT", 1, "2026-07-01" ] ])
    expect(u.finish.warnings).to include({ "kind" => "cutoff_unmarked", "count" => 0 }, { "kind" => "cutoff_no_date", "dataset" => "VS", "count" => 1 })
  end
end
