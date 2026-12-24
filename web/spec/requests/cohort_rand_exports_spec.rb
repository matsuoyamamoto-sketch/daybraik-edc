# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# 群ごとの割付（DS-09 決定 22）の出力（DS-12）: キーオープンの前のデータの出力の決まった群（割付のない群の症例だけ）と、
# 割付群の出力（15-8）の割付・段・群の列と層の列の並び。例の spec を cohort_spec! で群ごとの割付にし、層の列の並びを確かめるため
# パート C の割付 RC を施設で層別した層別置換ブロック法にした試験（層の列は RB の 3 つの後に RC の施設）
RSpec.describe "群ごとの割付の出力", type: :request do
  include_context "repeatable read"

  let!(:world) do
    uat_study! do |s|
      cohort_spec!(s)["randomizations"]["list"][1].merge!("method" => "stratified_block", "factors" => [ { "item" => "SYS.SITE" } ])
      s
    end
  end
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  let(:stat) { staff!(study, "STAT") }
  let!(:subjects) do
    { "A" => ready_subject!(study, site, crc, cohort: "A").first,
      "B" => ready_subject!(study, site, crc, cohort: "B").first.tap { allocate!(study, _1, pi) },
      "C" => ready_subject!(study, site, crc, cohort: "C").first.tap { allocate!(study, _1, pi) } }
  end

  # 割り付けた症例の群の項目を、割付のない群 A に直す（割付はそのまま。不一致の一覧に出る）
  def correct_cohort_to_a!(subject)
    scr = read_scope(study) { EventInstance.where(study_id: study.id, subject_id: subject.id, event_oid: "SCR").first }
    fi = form_instance(study, scr, "DM")
    save_form!(web_ctx(crc), study, scr, "DM",
               one_row("DM_MAIN", "BRTHDAT" => v("1960-04-01"), "SEX" => v("M"), "DMCOHORT" => v("A", reason: "原資料の転記の誤り")),
               lock_version: fi.lock_version, complete: true)
  end

  def zip_of(path, number)
    get path
    job = inertia.props[:jobs].find { _1[:number] == number }
    download_zip(job)
  end

  def csv(text) = CSV.parse(text.dup.force_encoding("UTF-8").delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n").map(&:to_h)

  it "キーオープンの前のデータの出力: 割付のない群の症例だけ決まった群を ARMCD・ARM に入れる（割付番号・層の列はない）", urs: %w[URS-RND-014 URS-EXP-006] do
    correct_cohort_to_a!(subjects["C"]) # 割り付けた後に A に直した症例には決まった群を入れない（群を漏らさない）
    sign_in(stat)
    post exports_path(study.id), params: { kind: "data", formats: [ "csv" ], options: { label_lang: "ja", encoding: "utf8" } }
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    files = zip_of(exports_path(study.id), number)
    rows = csv(files["csv/wide/SUBJECTS.csv"]).index_by { _1["SUBJID"] }
    expect(rows.values.first.keys.last(2)).to eq(%w[ARMCD ARM])
    expect(rows.values.first.keys).not_to include("RANDNO", "STRAT1")
    expect(rows[subjects["A"].subject_no]).to include("ARMCD" => "XA", "ARM" => "XY-123 群（パート A）", "RANDDT" => nil)
    expect(rows[subjects["B"].subject_no]).to include("ARMCD" => nil, "ARM" => nil)
    expect(rows[subjects["C"].subject_no]).to include("ARMCD" => nil, "ARM" => nil)
    expect(rows[subjects["B"].subject_no]["RANDDT"]).to be_present
    expect(rows.values.map { _1["ARMCD"] }.compact).to eq([ "XA" ]) # 割付のある群の症例の群は出さない
    # 群のコードリスト CL.ARM は spec のすべての群（どの症例がどの群かは出さない。版の詳細のコードリストと同じ）
    arm_cl = csv(files["csv/meta/CODELISTS.csv"]).select { _1["CODELIST"] == "CL.ARM" }
    expect(arm_cl.map { _1["CODE"] }).to eq(%w[BA BP CA CP XA])
  end

  it "割付群の出力: 1 行 = 症例 × 割付で、割付の ID・段・群の列。水準は層の列の並び", urs: %w[URS-RND-014 URS-EXP-006] do
    sign_in(rand_mgr)
    post randomization_exports_path(study.id), params: { formats: %w[csv], encoding: "utf8" }
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    files = zip_of(randomization_exports_path(study.id), number)
    rows = csv(files["csv/rand/ALLOCATIONS.csv"])
    expect(rows.first.keys).to eq(%w[STUDYID SITEID SUBJID RANDNO RANDID RANDSTG COHORT RANDDT STRATUM STRAT1 STRAT2 STRAT3 STRAT4 ARMCD ARM])
    expect(rows.map { _1.values_at("SUBJID", "RANDID", "RANDSTG", "COHORT") })
      .to eq([ [ subjects["B"].subject_no, "RB", "1", "B" ], [ subjects["C"].subject_no, "RC", "1", "C" ] ])
    expect(rows[0].values_at("STRAT1", "STRAT2", "STRAT3", "STRAT4")).to eq([ "0", "M", ">=65", nil ])
    expect(rows[1].values_at("STRAT1", "STRAT2", "STRAT3", "STRAT4")).to eq([ nil, nil, nil, "11" ]) # RC の施設は 4 つ目の層の列
    expect(rows.map { _1["ARMCD"] }).to eq([ arm_of(study, subjects["B"]), arm_of(study, subjects["C"]) ])
    readme = files["README_ja.txt"].dup.force_encoding("UTF-8")
    expect(readme).to include("RANDID", "COHORT")
  end
end
