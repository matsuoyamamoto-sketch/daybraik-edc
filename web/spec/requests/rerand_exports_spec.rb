# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# 同じ症例の再割付（DS-09 決定 23）の出力（DS-12）: 症例の表の段ごとの割付日 RANDDT2（いつも）と、キーオープンの後の段ごとの群の列
# ARMCD2・ARM2・RANDNO2・群のコードリスト CL.ARM2・層の列の番号（段をまたいで続ける）、割付群の出力（15-8）の 1 行 = 症例 × 段。
# 例の spec を rerand_spec! で再割付のある試験にした（2 段目の R2S は 1 段目の群で層別。層の列は R1 の 3 つの後に R2S の 1 段目の群）
RSpec.describe "再割付の出力", type: :request do
  include_context "repeatable read" # 出力のワーカー（DS-12 5 章）

  let!(:world) { uat_study! { |s| rerand_spec!(s) } }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }
  let(:stat) { staff!(study, "STAT") }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }
  let(:today) { site_today(site) }
  # 2 段目まで割り付けた症例と、1 段目だけの症例
  let!(:two) do
    ready_subject!(study, site, crc).first.tap do |s|
      allocate!(study, s, pi)
      resp!(study, site, crc, s, "SD")
      allocate!(study, s, pi)
    end
  end
  let!(:one) { ready_subject!(study, site, crc).first.tap { allocate!(study, _1, pi) } }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))

  def key_open!
    call!(Locks::Apply, web_ctx(dm), study:, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定")
    session = session_of(dm)
    id = Randomization::KeyOpen.request(web_ctx(dm), session:, study:, reason: "最終解析を始めるため", password: EdcFactory::PASSWORD,
                                                     login: Identity::Reauthenticate.first_in_session?(session) ? dm.login : nil).value
    session = session_of(lead)
    Randomization::KeyOpen.approve(web_ctx(lead), session:, study:, key_open: id, comment: "内容を確かめた", password: EdcFactory::PASSWORD,
                                                  login: Identity::Reauthenticate.first_in_session?(session) ? lead.login : nil)
  end

  def zip_of(path, number)
    get path
    job = inertia.props[:jobs].find { _1[:number] == number }
    raise "出力 #{number} が失敗: #{job[:error]}" unless job[:status] == "done"

    download_zip(job)
  end

  def export!
    sign_in(stat)
    post exports_path(study.id), params: { kind: "data", formats: %w[csv sas], options: { label_lang: "ja", encoding: "utf8" } }
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    zip_of(exports_path(study.id), number)
  end

  def csv(text) = CSV.parse(text.dup.force_encoding("UTF-8").delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n").map(&:to_h)

  it "データの出力: RANDDT2 はいつも、段ごとの群の列と CL.ARM2 はキーオープンの後だけ。層の列は段をまたいで続ける",
     urs: %w[URS-RND-016 URS-EXP-006] do
    files = export!
    rows = csv(files["csv/wide/SUBJECTS.csv"]).index_by { _1["SUBJID"] }
    keys = rows.values.first.keys
    expect(keys[keys.index("RANDDT") + 1]).to eq("RANDDT2")
    expect(keys).not_to include("ARMCD", "ARMCD2", "STRAT1")
    expect(rows[two.subject_no]["RANDDT2"]).to eq(today)
    expect(rows[one.subject_no]["RANDDT2"]).to be_nil
    expect(csv(files["csv/meta/COLUMNS.csv"]).find { _1["DATASET"] == "SUBJECTS" && _1["NAME"] == "RANDDT2" })
      .to include("LABEL" => "2 段目の割付日", "SASLEN" => "10")

    key_open!
    files = export!
    rows = csv(files["csv/wide/SUBJECTS.csv"]).index_by { _1["SUBJID"] }
    expect(rows.values.first.keys.last(10)).to eq(%w[ARMCD ARM RANDNO ARMCD2 ARM2 RANDNO2 STRAT1 STRAT2 STRAT3 STRAT4])
    arm1 = arm_of(study, two)
    arm2 = arm_of(study, two, stage: 2)
    expect(rows[two.subject_no]).to include("ARMCD" => arm1, "ARMCD2" => arm2, "ARM2" => { "S" => "救援療法 X 群", "T" => "救援療法 Y 群" }.fetch(arm2),
                                            "RANDNO2" => allocation_of(study, two, stage: 2)["allocation_no"], "STRAT4" => arm1)
    expect(rows[two.subject_no].values_at("STRAT1", "STRAT2", "STRAT3")).to eq([ "0", "M", ">=65" ])
    expect(rows[one.subject_no]).to include("ARMCD" => arm_of(study, one), "ARMCD2" => nil, "ARM2" => nil, "RANDNO2" => nil, "STRAT4" => nil)
    cols = csv(files["csv/meta/COLUMNS.csv"]).select { _1["DATASET"] == "SUBJECTS" }.index_by { _1["NAME"] }
    expect(cols["ARMCD2"]).to include("LABEL" => "2 段目の群のコード（キーオープン）", "CODELIST" => "CL.ARM2", "SASFMT" => "$CLARM2F")
    expect(cols["STRAT4"]["LABEL"]).to eq("割付因子の水準: 1 段目の群（R2S）")
    expect(csv(files["csv/meta/CODELISTS.csv"]).select { _1["CODELIST"] == "CL.ARM2" }.map { _1["CODE"] }).to eq(%w[M O S T])
    expect(files.keys.grep(/\.sas\z/)).not_to be_empty
    expect(files.select { |k, _| k.end_with?(".sas") }.values.join).to include("$CLARM2F")
    readme = files["README_ja.txt"].dup.force_encoding("UTF-8")
    expect(readme).to include("■ 再割付", "RANDDT2", "ARMCD2・ARM2・RANDNO2 は段ごとの本当の割付", "CL.ARM2")
  end

  it "割付群の出力: 1 行 = 症例 × 段で、割付の ID・段の列。2 段目の層は本当の値（1 段目の群）", urs: %w[URS-RND-016 URS-EXP-006] do
    sign_in(rand_mgr)
    post randomization_exports_path(study.id), params: { formats: %w[csv], encoding: "utf8" }
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    rows = csv(zip_of(randomization_exports_path(study.id), number)["csv/rand/ALLOCATIONS.csv"])
    expect(rows.first.keys).to eq(%w[STUDYID SITEID SUBJID RANDNO RANDID RANDSTG RANDDT STRATUM STRAT1 STRAT2 STRAT3 STRAT4 ARMCD ARM])
    expect(rows.map { _1.values_at("SUBJID", "RANDID", "RANDSTG") })
      .to eq([ [ two.subject_no, "R1", "1" ], [ two.subject_no, "R2S", "2" ], [ one.subject_no, "R1", "1" ] ])
    arm1 = arm_of(study, two)
    arm2 = arm_of(study, two, stage: 2)
    expect(rows[1]).to include("STRATUM" => "SYS.ARMCD=#{arm1}", "STRAT4" => arm1, "ARMCD" => arm2,
                               "ARM" => { "S" => "救援療法 X 群", "T" => "救援療法 Y 群" }.fetch(arm2)) # 群の名前はその段の割付から
    expect(rows[1].values_at("STRAT1", "STRAT2", "STRAT3")).to all(be_nil)
  end
end
