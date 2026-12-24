# frozen_string_literal: true

require "rails_helper"
require "csv"

# 割付群の出力の CSV（15-8。DS-12 7.5）: 列の並び・群の名前（spec の日本語の欄のまま）・層の列のラベル・SAS の長さ（spec のすべての群と
# 書いた値から、出力の文字コードのバイトで数える）・Shift_JIS にない字の警告
RSpec.describe Exports::Assignments do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:arms) { [ { code: "A", label: "Drug-A" }, { code: "PBO", label: "プラセボ群" } ] }
  let(:factors) { [ [ "ECOG PS", "ECOG PS" ], [ "性別", "Sex" ] ] }
  let(:rows) do
    [ { "site_code" => "11", "subject_no" => "11-001", "allocation_no" => "R0001", "allocated_on" => "2026-12-01", "stratum" => "S1",
        "levels" => '["0","M"]', "arm" => "A" },
      { "site_code" => "12", "subject_no" => "12-001", "allocation_no" => "R0002", "allocated_on" => "2026-12-02", "stratum" => "S2",
        "levels" => '["1-2","F"]', "arm" => "C" } ]
  end

  after { FileUtils.rm_rf(dir) }

  def build(encoding: "utf8", arm_list: arms) = described_class.new(dir:, study_oid: "EX-001", arms: arm_list, factors:, encoding:)

  it "列の並びと値。群の名前は spec の名前（英数字だけの名前もそのまま）、spec にない群はコードのまま" do
    w = build
    files = w.write(rows)
    expect(files.sole).to include(path: "csv/rand/ALLOCATIONS.csv", rows: 2)
    text = File.binread(dir.join("csv/rand/ALLOCATIONS.csv")).force_encoding("UTF-8").delete_prefix("\u{FEFF}")
    csv = CSV.parse(text, headers: true, row_sep: "\r\n")
    expect(csv.headers).to eq(%w[STUDYID SITEID SUBJID RANDNO RANDDT STRATUM STRAT1 STRAT2 ARMCD ARM])
    expect(csv.map(&:fields)).to eq([ %w[EX-001 11 11-001 R0001 2026-12-01 S1 0 M A Drug-A], %w[EX-001 12 12-001 R0002 2026-12-02 S2 1-2 F C C] ])
    layout = w.layout.sole
    expect(layout).to include(name: "ALLOCATIONS", path: "csv/rand/ALLOCATIONS.csv", label: "割付群")
    cols = layout[:columns].to_h { [ _1[:name], _1 ] }
    expect(cols["STRAT1"][:label]).to eq("割付因子の水準: ECOG PS")
    expect(cols["STRAT2"][:label]).to eq("割付因子の水準: 性別")
    expect(cols.values.map { _1[:type] }.uniq).to eq([ "char" ])
    # 書いた行は A・C だけでも、群の長さは spec のすべての群（PBO・プラセボ群 = UTF-8 で 15 バイト）から
    expect(cols.transform_values { _1[:length] }).to include("STUDYID" => 6, "SITEID" => 20, "RANDNO" => 20, "RANDDT" => 10, "STRATUM" => 2,
                                                             "STRAT1" => 3, "STRAT2" => 1, "ARMCD" => 3, "ARM" => 15)
  end

  it "群ごとの割付（DS-09 決定 22）: 割付番号の後に割付の ID・段・群の列を足す" do
    w = described_class.new(dir:, study_oid: "EX-001", arms:, factors:, encoding: "utf8", cohorts: true)
    w.write([ rows.first.merge("rand_id" => "RB", "stage" => 1, "cohort" => "B") ])
    csv = CSV.parse(File.binread(dir.join("csv/rand/ALLOCATIONS.csv")).force_encoding("UTF-8").delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n")
    expect(csv.headers).to eq(%w[STUDYID SITEID SUBJID RANDNO RANDID RANDSTG COHORT RANDDT STRATUM STRAT1 STRAT2 ARMCD ARM])
    expect(csv.first.fields).to eq(%w[EX-001 11 11-001 R0001 RB 1 B 2026-12-01 S1 0 M A Drug-A])
    cols = w.layout.sole[:columns].to_h { [ _1[:name], _1[:length] ] }
    expect(cols).to include("RANDID" => 8, "RANDSTG" => 2, "COHORT" => 1)
  end

  it "Shift_JIS では長さを Shift_JIS のバイトで数え、ない字は ? にして警告に数える" do
    w = build(encoding: "cp932", arm_list: [ { code: "A", label: "薬剤Ⅹ①群" }, { code: "B", label: "プラセボ群" } ])
    w.write([ rows.first ])
    cols = w.layout.sole[:columns].to_h { [ _1[:name], _1[:length] ] }
    expect(cols["ARM"]).to eq(10)
    expect(w.warnings).to eq([])
    w = build(encoding: "cp932", arm_list: [ { code: "A", label: "群😀" }, { code: "B", label: "B" } ])
    w.write([ rows.first ])
    expect(w.warnings).to eq([ { "kind" => "csv_unmappable", "file" => "csv/rand/ALLOCATIONS.csv", "column" => "ARM", "count" => 1 } ])
  end
end
