# frozen_string_literal: true

require "rails_helper"

# キーオープン（DS-09 8.1）の後のデータの出力の群の列: 症例の行に群・割付番号・因子の水準を足す（Exports::Package）。
# カットオフで割付日を空にした症例・割付していない症例には足さない。群の名前はラベルの言語
RSpec.describe Exports::Package do
  let(:spec) { JSON.parse(EdcSpec::Loader.load(sample_yaml("KO-T")).first.to_json) }
  let(:alloc_rows) do
    [ { "site_code" => "11", "subject_no" => "001", "allocation_no" => "R0001", "arm" => "B", "levels" => '["0","M",">=65"]', "rand_id" => "R1", "stage" => 1 },
      { "site_code" => "11", "subject_no" => "002", "allocation_no" => "R0002", "arm" => "A", "levels" => '["1-2","F","<65"]', "rand_id" => "R1", "stage" => 1 } ]
  end

  def package(lang: "ja")
    conn = instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
    job = { "id" => 1, "kind" => "data", "key_open_id" => 7, "options" => { "label_lang" => lang }.to_json, "formats" => '["csv"]' }
    allow(conn).to receive(:select_all) do |sql, *_|
      sql == described_class::JOB_SQL ? [ job ] : alloc_rows
    end
    pkg = described_class.new(conn, 1, instance_double(User, time_zone: "Asia/Tokyo"))
    pkg.instance_variable_set(:@spec, spec)
    pkg
  end

  it "割付日のある症例だけに群（ラベルの言語の名前）・割付番号・水準を足す" do
    subjects = [ { "site_code" => "11", "subject_no" => "001", "randomized_on" => "2026-12-01" },
                 { "site_code" => "11", "subject_no" => "002", "randomized_on" => nil }, # カットオフで割付日を空にした
                 { "site_code" => "11", "subject_no" => "003", "randomized_on" => nil } ]
    out = package.send(:with_allocations, subjects)
    expect(out[0]).to include("arm_code" => "B", "arm" => "プラセボ群", "allocation_no" => "R0001", "levels" => [ "0", "M", ">=65" ])
    expect(out[1].keys).not_to include("arm_code", "allocation_no", "levels")
    expect(out[2]).to eq(subjects[2])
    expect(package(lang: "en").send(:with_allocations, subjects.first(1)).first["arm"]).to eq("Placebo")
    expect(package.send(:factor_labels)).to eq([ [ "ECOG PS", "ECOG PS" ], %w[性別 Sex], [ "年齢（同意取得時）", "Age at Consent" ] ])
  end

  # 群ごとの割付（DS-09 決定 22）: 割付 RB（群 B。因子 3 つ）と RC（群 C。因子なし）、群 A は決まった群 XA
  def cohort_spec
    rz = spec.delete("randomization")
    spec["randomizations"] = {
      "cohort_item" => "DM.SEX",
      "fixed_arms" => [ { "cohort" => "A", "code" => "XA", "name" => { "ja" => "XY-123 群（パート A）", "en" => "XY-123 (Part A)" } } ],
      "list" => [ rz.merge("id" => "RB", "cohorts" => [ "B" ], "arms" => [ { "code" => "BA", "name" => { "ja" => "BA 群" }, "ratio" => 1 },
                                                                         { "code" => "BP", "name" => { "ja" => "BP 群" }, "ratio" => 1 } ]),
                  { "id" => "RC", "cohorts" => [ "C" ], "method" => "permuted_block", "trigger_event" => rz["trigger_event"], "block_sizes" => [ 2 ],
                    "arms" => [ { "code" => "CA", "name" => { "ja" => "CA 群" }, "ratio" => 1 }, { "code" => "CP", "name" => { "ja" => "CP 群" }, "ratio" => 1 } ] } ]
    }
    spec
  end

  it "群ごとの割付: 水準は層の列の並びに置き、割付のない群の症例は決まった群。層の列のラベルの後ろに割付の id（DS-09 決定 22）" do
    cohort_spec
    spec["randomizations"]["list"][1]["factors"] = [ { "item" => Randomization::Design::SITE_FACTOR, "weight" => 1 } ]
    rows = [ { "site_code" => "11", "subject_no" => "001", "allocation_no" => "R0001", "arm" => "CP", "levels" => '["11"]', "rand_id" => "RC", "stage" => 1 } ]
    pkg = package
    allow(pkg.instance_variable_get(:@conn)).to receive(:select_all) { |sql, *_| sql == described_class::JOB_SQL ? [] : rows }
    subjects = [ { "site_code" => "11", "subject_no" => "001", "randomized_on" => "2026-12-01", "cohort" => "C" },
                 { "site_code" => "11", "subject_no" => "002", "randomized_on" => nil, "cohort" => "A" },
                 { "site_code" => "11", "subject_no" => "003", "randomized_on" => nil, "cohort" => "B" } ]
    out = pkg.send(:with_allocations, subjects)
    expect(out[0]).to include("arm_code" => "CP", "arm" => "CP 群", "allocation_no" => "R0001", "levels" => [ nil, nil, nil, "11" ])
    expect(out[1]).to include("arm_code" => "XA", "arm" => "XY-123 群（パート A）")
    expect(out[1].keys).not_to include("allocation_no", "levels")
    expect(out[2]).to eq(subjects[2]) # 割付のある群でまだ割り付けていない
    expect(pkg.send(:factor_labels)).to eq([ [ "ECOG PS（RB）", "ECOG PS (RB)" ], [ "性別（RB）", "Sex (RB)" ],
                                             [ "年齢（同意取得時）（RB）", "Age at Consent (RB)" ], [ "施設（RC）", "Site (RC)" ] ])
    expect(pkg.send(:arm_list).map { _1[:code] }).to eq(%w[BA BP CA CP XA])
  end

  it "同じ症例の再割付: 段ごとの列に群・割付番号を足し、水準は段をまたいだ層の列。カットオフで段の割付日を除いた段は足さない（DS-09 決定 23）" do
    rerand_spec!(spec)
    rows = [ { "site_code" => "11", "subject_no" => "001", "allocation_no" => "R0001", "arm" => "A", "levels" => '["0","M",">=65"]', "rand_id" => "R1", "stage" => 1 },
             { "site_code" => "11", "subject_no" => "001", "allocation_no" => "R0003", "arm" => "S", "levels" => '["A"]', "rand_id" => "R2S", "stage" => 2 },
             { "site_code" => "11", "subject_no" => "002", "allocation_no" => "R0002", "arm" => "B", "levels" => '["1-2","F","<65"]', "rand_id" => "R1", "stage" => 1 },
             { "site_code" => "11", "subject_no" => "002", "allocation_no" => "R0004", "arm" => "T", "levels" => '["B"]', "rand_id" => "R2S", "stage" => 2 } ]
    pkg = package
    allow(pkg.instance_variable_get(:@conn)).to receive(:select_all) { |sql, *_| sql == described_class::JOB_SQL ? [] : rows }
    subjects = [ { "site_code" => "11", "subject_no" => "001", "randomized_on" => "2026-12-01", "rand_dates" => '{"2": "2026-12-10"}' },
                 { "site_code" => "11", "subject_no" => "002", "randomized_on" => "2026-12-01", "rand_dates" => {} } ] # カットオフで 2 段目を除いた
    out = pkg.send(:with_allocations, subjects)
    expect(out[0]).to include("arm_code" => "A", "arm_code2" => "S", "arm2" => "救援療法 X 群", "allocation_no2" => "R0003",
                              "levels" => [ "0", "M", ">=65", "A" ])
    expect(out[1]).to include("arm_code" => "B", "allocation_no" => "R0002", "levels" => [ "1-2", "F", "<65", nil ])
    expect(out[1].keys).not_to include("arm_code2", "arm2", "allocation_no2")
  end

  it "群ごとの割付のキーオープンの前のデータの出力: 決まった群があれば ARMCD・ARM だけを足し、割付のない群の症例だけ入れる" do
    cohort_spec
    pkg = package
    pkg.instance_variable_set(:@job, pkg.instance_variable_get(:@job).merge("key_open_id" => nil))
    expect(pkg.send(:arm_options)).to include(fixed_only: true)
    out = pkg.send(:with_fixed_arms, [ { "subject_no" => "002", "randomized_on" => nil, "cohort" => "A" },
                                      { "subject_no" => "003", "randomized_on" => nil, "cohort" => nil } ])
    expect(out.map { _1["arm_code"] }).to eq([ "XA", nil ])
    spec["randomizations"].delete("fixed_arms")
    expect(pkg.send(:arm_options)).to eq({})
  end

  it "施設の因子の名前は「施設」（Site）" do
    spec["randomization"]["factors"] << { "item" => Randomization::Design::SITE_FACTOR, "weight" => 1 }
    expect(package.send(:factor_labels).last).to eq(%w[施設 Site])
  end
end
