# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# 割付群の出力（15-8。DS-12 7.5・決定 9）: 割付（非盲検）の画面の「出力」タブから依頼し（rand.unblinded_view と export.blinded）、
# ワーカーが非盲検の接続（edc_unblinded）の REPEATABLE READ で割付の行を読み、依頼した本人がそのタブからダウンロードする。
# 盲検の出力の画面の一覧には出ず、盲検の画面からはダウンロードできない
RSpec.describe "割付群の出力", type: :request do
  include_context "repeatable read"

  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }
  let!(:subjects) do
    [ ready_subject!(study, site, crc, ecog: "0", sex: "M").first, ready_subject!(study, site, crc, ecog: "1", sex: "F").first ]
      .each { allocate!(study, _1, pi) }
  end

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def jobs = inertia.props[:jobs]
  def tab_keys = inertia.props[:tabs][:items].map { _1[:key] }
  def job_row(number) = read_scope(study) { ApplicationRecord.lease_connection.select_one("SELECT * FROM export_jobs WHERE number = $1", "spec", [ number ]) }

  def request_rand_export(formats: %w[csv sas], encoding: "utf8")
    post randomization_exports_path(study.id), params: { formats:, encoding: }
  end

  it "割付責任者が出力のタブから依頼し、ワーカーが非盲検の接続で作り、本人がそのタブからダウンロードする",
     urs: %w[URS-EXP-006 URS-EXP-001 URS-EXP-005] do
    sign_in(rand_mgr)
    get randomization_allocations_path(study.id)
    expect(tab_keys).to eq(%w[allocations lists verifications simulations exports])
    get randomization_exports_path(study.id)
    expect(inertia.component).to eq("Randomization/Exports")
    expect(inertia.props).to include(unblinded: true, jobs: [], poll: false)
    expect(inertia.props[:formats].map { _1[:value] }).to eq(%w[csv sas])
    expect(access_logs(study_id: study.id).count { _1.event == "unblinded_view" }).to eq(1) # 出力のタブは残さない（一覧に群はない）

    request_rand_export
    expect(response).to redirect_to(randomization_exports_path(study.id))
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    row = job_row(number)
    expect(row).to include("kind" => "rand_assignments", "unblinded" => true, "status" => "queued")
    expect(JSON.parse(row["options"])).to eq("encoding" => "utf8")
    expect(audit_events(study.id).select { _1.action == "export.request" }.map(&:target_ref)).to eq([ number ])

    get exports_path(study.id) # 盲検の出力の画面の一覧には出さない
    expect(jobs).to eq([])

    perform_enqueued_jobs
    expect(job_row(number)).to include("status" => "done", "audited_at" => be_present)
    get randomization_exports_path(study.id)
    job = jobs.sole
    expect(job).to include(number:, status: "done", kind: "rand_assignments", formats: %w[CSV SAS])
    zip_file = job[:files].sole
    expect(zip_file[:name]).to match(/\A#{study.oid}_rand_assignments_\d{8}T\d{6}Z\.zip\z/)
    expect(zip_file[:url]).to eq(randomization_export_file_path(study.id, job[:id], zip_file[:name]))

    get export_file_path(study.id, job[:id], zip_file[:name]) # 盲検の画面からはダウンロードできない（EXPORT_UNBLINDED）
    expect(response).to redirect_to(exports_path(study.id))
    expect(flash[:alert]).to include("非盲検の画面")
    post export_password_path(study.id, job[:id]), as: :json # パスワードも同じ
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["message"]).to include("非盲検の画面")

    password = export_password(job)
    get zip_file[:url]
    expect(response.media_type).to eq("application/zip")
    files = zip_entries(response.body, password)
    expect(files.keys).to contain_exactly("manifest.json", "README_ja.txt", "EXPORT_RECORD_ja.pdf", "csv/rand/ALLOCATIONS.csv",
                                          "restore/ALLOCATIONS.jsonl", "sas/read_#{study.oid}.sas", "sas/formats.sas")
    manifest = JSON.parse(files["manifest.json"])
    expect(manifest).to include("kind" => "rand_assignments", "formats" => %w[csv sas], "unblinded" => true, "options" => { "encoding" => "utf8" },
                                "masked_items" => [], "sites" => nil)
    expect(manifest["study_version"]["label"]).to eq("u1")

    csv = CSV.parse(files["csv/rand/ALLOCATIONS.csv"].dup.force_encoding("UTF-8").delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n")
    expect(csv.headers).to eq(%w[STUDYID SITEID SUBJID RANDNO RANDDT STRATUM STRAT1 STRAT2 STRAT3 ARMCD ARM])
    expect(csv.map { _1["SUBJID"] }).to eq(subjects.map(&:subject_no)) # 割り付けた順
    subjects.zip(csv).each do |s, r|
      alloc = allocation_of(study, s)
      arm = arm_of(study, s)
      expect(r.to_h).to include("STUDYID" => study.oid, "SITEID" => "11", "RANDNO" => alloc["allocation_no"], "RANDDT" => alloc["allocated_on"].to_s,
                                "STRATUM" => alloc["stratum"], "ARMCD" => arm, "ARM" => { "A" => "XY-123 群", "B" => "プラセボ群" }.fetch(arm))
    end
    expect(csv.map { _1["STRAT1"] }).to eq(%w[0 1])
    expect(csv.map { _1["STRAT2"] }).to eq(%w[M F])

    # 失った割付を入れ直すための記録（DS-09 5.8）。管理タスクが読める形で、CSV と同じ割付
    lines = Randomization::Restore.parse(files["restore/ALLOCATIONS.jsonl"])
    expect(lines.map { _1.values_at("subject_no", "allocation_no", "arm") }).to eq(csv.map { _1.values_at("SUBJID", "RANDNO", "ARMCD") })
    expect(lines).to all(include("u" => Integer, "allocated_by" => pi.login, "site_code" => "11"))
    expect(manifest["files"].find { _1["path"] == "restore/ALLOCATIONS.jsonl" }).to include("sha256" => Digest::SHA256.hexdigest(files["restore/ALLOCATIONS.jsonl"]))

    sas = files["sas/read_#{study.oid}.sas"].dup.force_encoding("UTF-8")
    expect(sas).to include("data edcdata.ALLOCATIONS", "csv/rand/ALLOCATIONS.csv", "ARM $#{'プラセボ群'.bytesize}", "README_ja.txt")
    expect(sas).not_to include("COLUMNS.csv")
    expect(files["sas/formats.sas"].dup.force_encoding("UTF-8")).not_to include("value ") # 割付群に選択肢の書式はない
    readme = files["README_ja.txt"].dup.force_encoding("UTF-8")
    expect(readme).to include("csv/rand/ALLOCATIONS.csv", "STRAT1", "export.download_unblinded", "ALLOCATIONS の sas7bdat", "「■ 列」")
    expect(readme).not_to include("COLUMNS.csv", "SUBJECTS")

    downloads = access_logs(study_id: study.id).select { _1.event == "export_download" }
    expect(downloads.sole.returned).to include("unblinded" => true)
    expect(audit_events(study.id).select { _1.action == "export.download_unblinded" }.map(&:target_ref)).to eq([ number ])
  end

  it "Shift_JIS も選べ、SAS を外した依頼は CSV だけ。条件は文字コードだけ", urs: %w[URS-EXP-006] do
    sign_in(rand_mgr)
    request_rand_export(formats: %w[csv], encoding: "cp932")
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    get randomization_exports_path(study.id)
    files = download_zip(jobs.sole)
    expect(files.keys.grep(%r{\Asas/})).to eq([])
    text = files["csv/rand/ALLOCATIONS.csv"].dup.force_encoding(Encoding::Windows_31J).encode(Encoding::UTF_8)
    expect(text).to include("XY-123 群").or include("プラセボ群")
    expect(JSON.parse(job_row(number)["options"])).to eq("encoding" => "cp932")

    request_rand_export(formats: %w[pdf])
    expect(flash[:alert]).to eq(I18n.t("exports.errors.formats", locale: :ja))
    request_rand_export(encoding: "latin1")
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options", locale: :ja))
  end

  it "DM（盲検）・export.blinded のない割付の閲覧者は、出力のタブを開けず依頼もダウンロードもできない", urs: %w[URS-EXP-006 URS-RND-005] do
    viewer = builder!(study, permissions: %w[study.read rand.unblinded_view], code: "RVIEW")
    sign_in(viewer)
    get randomization_allocations_path(study.id)
    expect(tab_keys).to eq(%w[allocations lists verifications simulations])
    get randomization_exports_path(study.id)
    expect(response).to have_http_status(:forbidden)
    request_rand_export
    expect(response).to have_http_status(:forbidden)

    sign_in(staff!(study, "DM"))
    get randomization_exports_path(study.id)
    expect(response).to have_http_status(:forbidden)
    request_rand_export
    expect(response).to have_http_status(:forbidden)
    expect(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs WHERE unblinded", "spec") }).to eq(0)
  end

  it "DM（盲検）は割付群の出力のパスワードを見られない", urs: %w[URS-EXP-006 URS-RND-005] do
    sign_in(rand_mgr)
    request_rand_export
    perform_enqueued_jobs
    get randomization_exports_path(study.id)
    url = jobs.sole[:password_url]
    expect(url).to eq(randomization_export_password_path(study.id, jobs.sole[:id]))
    sign_in(staff!(study, "DM"))
    post url, as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it "依頼の権限はアプリが入る前に確かめ、DB の関数も断る（rand.unblinded_view がない）", urs: %w[URS-EXP-006] do
    dm_staff = staff!(study, "DM")
    result = Exports::RequestAssignments.call(web_ctx(dm_staff), study_id: study.id, formats: %w[csv], encoding: "utf8")
    expect(result.code).to eq(:PERMISSION_DENIED)
    expect(result.details[:reason_code]).to be_nil # アプリが断った
    viewer = builder!(study, permissions: %w[study.read rand.unblinded_view], code: "RVIEW")
    result = Exports::RequestAssignments.call(web_ctx(viewer), study_id: study.id, formats: %w[csv], encoding: "utf8")
    expect(result.code).to eq(:PERMISSION_DENIED) # export.blinded もアプリが確かめる
    expect(result.details[:reason_code]).to be_nil
    allow(Access::Policy).to receive(:authorize!).and_return(true)
    result = Exports::RequestAssignments.call(web_ctx(dm_staff), study_id: study.id, formats: %w[csv], encoding: "utf8")
    expect(result.code).to eq(:PERMISSION_DENIED)
    expect(result.details[:reason_code]).to eq("EXPORT_PERMISSION") # DB の関数も断る
  end

  it "ワーカーの非盲検の接続は REPEATABLE READ で edc_unblinded のロール（Db::Scope.unblinded の isolation）" do
    got = Db::Scope.unblinded(web_ctx(rand_mgr), studies: [ study.id ], isolation: :repeatable_read) do |st|
      st.connection.select_rows("SELECT current_setting('transaction_isolation'), current_user", "spec").first
    end
    expect(got).to eq([ "repeatable read", "edc_unblinded" ])
  end

  it "ワーカーは、先に主の接続で読んだ版と開始が結んだ版が違えば作らない（取り消して読み直し、続けば失敗）", urs: %w[URS-EXP-001] do
    sign_in(rand_mgr)
    request_rand_export(formats: %w[csv])
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    stub_const("Exports::Package::CURRENT_VERSION_SQL", <<~SQL.squish)
      SELECT id, kind, seq, version_label, spec_json::text AS spec, encode(json_sha256, 'hex') AS sha
        FROM study_versions WHERE study_id = $1 AND id <> edc_study_version_id($1) ORDER BY id LIMIT 1
    SQL
    perform_enqueued_jobs
    row = job_row(number)
    expect(row["status"]).to eq("failed")
    expect(row["error"]).to include("VersionChanged")
    id = row["id"].to_i
    expect { read_scope(study) { Exports::Package.new(ApplicationRecord.lease_connection, id, rand_mgr, version: { "id" => "0" }) } }
      .to raise_error(ArgumentError, /渡した版/)
  end
end
