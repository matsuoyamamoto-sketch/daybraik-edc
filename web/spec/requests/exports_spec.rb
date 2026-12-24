# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# 出力の画面（DS-12 7 章。段階 15 の 15-2）: データの CSV の依頼（export_request）→ ワーカー（REPEATABLE READ の 1 トランザクション。
# Exports::Build）→ 完了の記録（export.complete）→ 自分の依頼の一覧とダウンロード（export_download。本人だけ・7 日まで・アクセスログ）。
# 15-3 のダミーデータ（決定 23）も同じ流れで、版の spec から作った同じ形の zip を返す
RSpec.describe "出力の画面", type: :request do
  include_context "repeatable read"

  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:stat) { staff!(study, "STAT") }
  let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }
  def jobs = inertia.props[:jobs]

  def request_export(options = {}, identifiable: false)
    post exports_path(study.id), params: { kind: "data", formats: [ "csv" ], options: { label_lang: "ja", encoding: "utf8" }.merge(options),
                                           include_identifiable: identifiable }
  end

  def job_row(number) = read_scope(study) { ApplicationRecord.lease_connection.select_one("SELECT * FROM export_jobs WHERE number = $1", "spec", [ number ]) }

  def csv(bytes, encoding: "utf8")
    text = encoding == "cp932" ? bytes.dup.force_encoding(Encoding::Windows_31J).encode(Encoding::UTF_8) : bytes.dup.force_encoding(Encoding::UTF_8).delete_prefix("\u{FEFF}")
    CSV.parse(text, headers: true, row_sep: "\r\n").map { |r| r.to_h.transform_values { _1.to_s } }
  end

  # 有害事象の行: 1 は削除、2 は入力完了、3 は入力中（log の Visit のフォームは行ごとに入力完了。DS-05 決定 12）
  def log_rows!
    ei = log_event(study, s1)
    ctx = web_ctx(crc)
    rest = { "AEONGO" => v("Y"), "AETOXGR" => v("1"), "AESER" => v("N"), "AEREL" => v("RELATED") }
    save_form!(ctx, study, ei, "AE", { "AE_MAIN" => [ { "key" => "a", "values" => { "AETERM" => v("頭痛"), "AESTDAT" => v("2026-11") } },
                                                      { "key" => "b", "values" => { "AETERM" => v("悪心, 軽度"), "AESTDAT" => v("2026-11-20") }.merge(rest) },
                                                      { "key" => "c", "values" => { "AETERM" => v("発疹"), "AESTDAT" => v("2026-11-25") } } ] })
    save_form!(ctx, study, ei, "AE", {}, removals: [ { "group" => "AE_MAIN", "row_no" => 1, "reason" => "重複して入力したため" } ])
    save_form!(ctx, study, ei, "AE", {}, complete: true, row: { "group" => "AE_MAIN", "row_no" => 2 })
  end

  it "データの CSV を依頼し、ワーカーが同じ抽出時点で zip と manifest を作り、依頼した本人がダウンロードする",
     urs: %w[URS-EXP-001 URS-EXP-002 URS-EXP-005] do
    log_rows!
    sign_in(dm)
    get exports_path(study.id)
    expect(inertia.component).to eq("Exports/Index")
    expect(nav_keys).to include("exports")
    expect(inertia.props[:kinds].map { _1[:value] }).to eq(%w[data dummy audit_trail access_log queries deviations signatures release_history kri]) # 記録は 15-6、KRI は 15-7
    expect(inertia.props[:kinds].find { _1[:value] == "data" }[:identifiable]).to be(true) # DM のロールに export.identifiable（2026-12-14）

    request_export
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    expect(number).to be_present
    allow(Exports::RecordPdf).to receive(:render).and_call_original
    expect(enqueued_jobs.map { _1["job_class"] }).to include("Exports::BuildJob")
    get exports_path(study.id)
    expect(jobs.sole).to include(number:, status: "queued", kind: "data", formats: [ "CSV" ], elapsed: be_between(0, 60))
    expect(inertia.props[:poll]).to be(true)
    expect(audit_events(study.id).select { _1.action == "export.request" }.map(&:target_ref)).to eq([ number ])

    perform_enqueued_jobs
    row = job_row(number)
    expect(row["status"]).to eq("done")
    expect(row["audited_at"]).to be_present
    expect(audit_events(study.id).select { _1.action == "export.complete" }.map(&:target_ref)).to eq([ number ])
    expect(enqueued_jobs.map { _1["job_class"] }).not_to include("MailJob") # メールで知らせない（決定 25）

    get exports_path(study.id)
    job = jobs.sole
    expect(job).to include(status: "done", elapsed: nil)
    expect(inertia.props[:poll]).to be(false)
    zip_file = job[:files].find { _1[:name].end_with?(".zip") }
    expect(zip_file[:name]).to match(/\A#{study.oid}_data_\d{8}T\d{6}Z\.zip\z/)
    expect(job[:files].map { _1[:name] }).to eq([ zip_file[:name] ]) # 置き場所と一覧は zip だけ（決定 26、2026-12-14）
    expect(JSON.parse(row["files"]).map { _1["name"] }).to eq([ zip_file[:name] ])

    password = export_password(job)
    get zip_file[:url]
    expect(response.media_type).to eq("application/zip")
    files = zip_entries(response.body, password)
    expect(files.keys).to include("manifest.json", "README_ja.txt", "EXPORT_RECORD_ja.pdf", "csv/wide/DM.csv", "csv/wide/AE.csv", "csv/wide/IER1.csv",
                                  "csv/wide/SUBJECTS.csv", "csv/meta/DATASETS.csv", "csv/meta/COLUMNS.csv",
                                  "csv/meta/CODELISTS.csv")
    expect(files.keys.grep(%r{\Acsv/long/|\Asas/})).to eq([]) # 縦持ちはなくした。SAS は選んだときだけ（4.6）
    expect(Digest::SHA256.hexdigest(response.body)).to eq(JSON.parse(row["files"]).find { _1["name"] == zip_file[:name] }["sha256"])

    manifest = JSON.parse(files["manifest.json"])
    expect(files["manifest.json"].dup.force_encoding("UTF-8")).to eq(EdcSpec::Jcs.dump(manifest)) # JCS
    expect(Digest::SHA256.hexdigest(files["manifest.json"])).to eq(row["manifest_sha256"])
    expect(manifest).to include("export_number" => number, "kind" => "data", "formats" => [ "csv" ], "include_identifiable" => false,
                                "sites" => nil, "time_zone" => dm.time_zone, "masked_items" => [ "DM.BRTHDAT" ],
                                "exporter" => { "login" => dm.login, "name" => dm.name_ja }, "tool" => Exports::Settings::TOOL)
    expect(manifest["study_version"]["label"]).to eq("u1")
    expect(manifest["snapshot_at"]).to match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/)
    files.except("manifest.json", "EXPORT_RECORD_ja.pdf").each do |name, bytes| # 出力の記録は manifest の後に作る（4.8）
      entry = manifest["files"].find { _1["path"] == name }
      expect(entry).to include("bytes" => bytes.bytesize, "sha256" => Digest::SHA256.hexdigest(bytes)), name
    end

    # 横持ち: 固定の列・伏せた値は空・選択肢はコード。症例
    expect(files["csv/wide/DM.csv"]).to start_with("\u{FEFF}".b)
    dm_rows = csv(files["csv/wide/DM.csv"])
    expect(dm_rows.sole).to include("STUDYID" => study.oid, "SITEID" => "11", "SUBJID" => s1.subject_no, "VISIT" => "SCR", "VISITNUM" => "1",
                                    "VISITREP" => "1", "BRTHDAT" => "", "SEX" => "M", "NOTDONE" => "")
    expect(csv(files["csv/wide/SUBJECTS.csv"]).sole).to include("SUBJID" => s1.subject_no, "STATUS" => "enrolled", "TESTFL" => "", "TRTEDT" => "")
    expect(csv(files["csv/wide/SUBJECTS.csv"]).sole.keys).to eq(%w[STUDYID SITEID SUBJID STATUS TESTFL ENRLDT ELIGDT RANDDT TRTEDT ENDDT WDDT
                                                                  WDUSE EXCLFL]) # 治療終了日（DS-05 4.2）は割付日の後
    # 繰り返す行: 削除した行・入力中の行（既定。決定 28）は入れない。Visit 番号のない随時記録は空
    ae = csv(files["csv/wide/AE.csv"])
    expect(ae.map { _1.values_at("IGSEQ", "AESTDAT", "VISIT", "VISITNUM") }).to eq([ [ "2", "2026-11-20", "LOG", "" ] ])
    expect(ae.first.keys).not_to include("FORMSTAT")
    expect(files["csv/wide/AE.csv"].dup.force_encoding("UTF-8")).to include(",\"悪心, 軽度\",") # カンマを含む値は引用符で囲む
    expect(ae.sole["AETERM"]).to eq("悪心, 軽度")
    cols = csv(files["csv/meta/COLUMNS.csv"])
    expect(cols.first.keys).to eq(%w[DATASET SEQ NAME ITEMOID IGOID DATATYPE LABEL SASTYPE SASLEN CODELIST SASFMT IDENTFL]) # XPT の列はなくした
    expect(cols.find { _1["DATASET"] == "SUBJECTS" && _1["NAME"] == "STATUS" }).to include("SASTYPE" => "char", "SASLEN" => "15") # treatment_ended
    expect(cols.find { _1["DATASET"] == "SUBJECTS" && _1["NAME"] == "ENDDT" }).to include("LABEL" => "観察終了日", "SASLEN" => "10")
    expect(cols.find { _1["DATASET"] == "SUBJECTS" && _1["NAME"] == "STUDYID" }["SASLEN"]).to eq(study.oid.bytesize.to_s)
    expect(cols.map { _1["DATASET"] }).not_to include("ITEMS")
    expect(cols.find { _1["DATASET"] == "DM" && _1["NAME"] == "SEX" }).to include("SASTYPE" => "char", "SASFMT" => "$CLSEX", "LABEL" => "性別")
    expect(cols.find { _1["DATASET"] == "DM" && _1["NAME"] == "BRTHDAT" }).to include("IDENTFL" => "Y")
    expect(csv(files["csv/meta/CODELISTS.csv"]).find { _1["CODELIST"] == "CL.SEX" && _1["CODE"] == "M" }["DECODE"]).to eq("男性")
    # 群の列のない出力（キーオープンの前）には、割付の群のコードリスト（CL.ARM）を入れない（2026-12-17）
    expect(csv(files["csv/meta/CODELISTS.csv"]).map { _1["CODELIST"] }).not_to include("CL.ARM")
    readme = files["README_ja.txt"].force_encoding("UTF-8")
    expect(readme).to include("テキストまたは CSV から", "EXPORT_RECORD_ja.pdf（出力の記録）", "入力完了のフォームだけを入れています")
    expect(readme).not_to include("UTC の ISO 8601", "縦持ち", "■ SAS") # 記録の日時の列は記録の出力だけ。SAS は選んだときだけ

    # 出力の記録（4.8）と manifest.json は zip の中だけ。置き場所に置かず、名前を指定してもダウンロードできない
    expect(manifest["files"].map { _1["path"] }).not_to include("EXPORT_RECORD_ja.pdf")
    expect(Exports::RecordPdf).to have_received(:render).with(hash_including(manifest:, manifest_sha256: row["manifest_sha256"], lang: "ja")).once
    expect(files["EXPORT_RECORD_ja.pdf"]).to start_with("%PDF-")
    %w[manifest.json EXPORT_RECORD_ja.pdf].each do |name|
      expect(Exports::Store.path("#{row['object_prefix']}/#{name}")).not_to be_file, name
      get export_file_path(study.id, job[:id], name)
      expect(response).to redirect_to(exports_path(study.id))
      expect(flash[:alert]).to include(name)
    end

    # ダウンロードはアクセスログ export_download に残る（zip の 1 回だけ。断ったものは残らない）
    logs = access_logs(study_id: study.id).select { _1.event == "export_download" }
    expect(logs.map(&:filters)).to all(eq("job" => number, "kind" => "data"))
    expect(logs.map { _1.returned["file"] }).to eq([ zip_file[:name] ])
    expect(logs.first.returned).to include("include_identifiable" => false)
  end

  it "Shift_JIS・施設・identifiable の値を含めて依頼できる（文字コードは CSV にも。決定 21）", urs: %w[URS-EXP-002] do
    sign_in(dm)
    request_export({ encoding: "cp932", label_lang: "en", sites: [ "11" ] }, identifiable: true)
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    get exports_path(study.id)
    job = jobs.sole
    expect(job).to include(identifiable: true, conditions: "英語・Shift_JIS（cp932）・施設 11")
    files = download_zip(job)
    manifest = JSON.parse(files["manifest.json"])
    expect(manifest).to include("include_identifiable" => true, "sites" => [ "11" ], "masked_items" => [],
                                "options" => { "label_lang" => "en", "encoding" => "cp932", "sites" => [ "11" ] })
    expect(files["csv/wide/DM.csv"]).not_to start_with("\u{FEFF}".b)
    expect(csv(files["csv/wide/DM.csv"], encoding: "cp932").sole).to include("BRTHDAT" => "1960-04-01")
    expect(csv(files["csv/meta/COLUMNS.csv"], encoding: "cp932").find { _1["DATASET"] == "DM" && _1["NAME"] == "SEX" }["LABEL"]).to eq("Sex")
    expect(files["README_ja.txt"].force_encoding(Encoding::Windows_31J).encode("UTF-8")).to include("Shift_JIS", "EXPORT_RECORD_en.pdf")
    expect(files["EXPORT_RECORD_en.pdf"]).to start_with("%PDF-") # 出力の記録はラベルの言語（4.8）
    expect(access_logs(study_id: study.id).select { _1.event == "export_download" }.last.returned).to include("include_identifiable" => true)
    expect(audit_events(study.id).find { _1.action == "export.request" && _1.target_ref == number }.new_value)
      .to include("include_identifiable" => true, "sites" => [ "11" ])
  end

  def export_zip(number)
    get exports_path(study.id)
    job = jobs.find { _1[:number] == number }
    [ job, download_zip(job) ]
  end

  it "形式に SAS を選ぶと、出力の文字コードで読込プログラムと書式を zip に入れる。CSV はいつも付ける（4.6・決定 3）",
     urs: %w[URS-EXP-002] do
    sign_in(dm)
    get exports_path(study.id)
    expect(inertia.props[:kinds].find { _1[:value] == "data" })
      .to include(required: "csv", formats: [ { value: "csv", label: "CSV" }, { value: "sas", label: "SAS" } ])
    post exports_path(study.id), params: { kind: "data", formats: [ "sas" ], options: { label_lang: "ja", encoding: "cp932" } }
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    expect(job_row(number)["formats"]).to eq("{csv,sas}") # SAS だけを送っても CSV を付ける
    perform_enqueued_jobs
    job, files = export_zip(number)
    expect(job[:formats]).to eq(%w[CSV SAS])
    program = "sas/read_#{study.oid}.sas"
    read = files[program].dup.force_encoding(Encoding::Windows_31J)
    expect(read).to be_valid_encoding
    read = read.encode("UTF-8")
    expect(read).to include("%str(SHIFT-JIS)", "encoding=\"shift-jis\"", "data edcdata.DM (label=", "data edcdata.AE (label=",
                            "data edcdata.IER1 (label=", "data edcdata.SUBJECTS (label='症例');", "SEX $CLSEX.",
                            "%let path = C:\\EDC\\#{job[:files].first[:name].delete_suffix('.zip')};")
    # 変数の長さは COLUMNS.csv の SASLEN と同じ（文字はバイト、数値は 8）
    cols = csv(files["csv/meta/COLUMNS.csv"], encoding: "cp932")
    %w[DM SUBJECTS].each do |ds|
      lengths = read[/data edcdata\.#{ds} .*?length\r\n(.*?)\r\n  ;/m, 1].split("\r\n").map(&:strip)
      expect(lengths).to eq(cols.select { _1["DATASET"] == ds }.map { |c| c["SASTYPE"] == "num" ? "#{c['NAME']} 8" : "#{c['NAME']} $#{c['SASLEN']}" }), ds
    end
    expect(files["sas/formats.sas"].dup.force_encoding(Encoding::Windows_31J).encode("UTF-8")).to include("value $CLSEX", "'M' = '男性'")
    expect(files["sas/formats.sas"]).not_to include("$CLARM") # 群の列のない出力（2026-12-17）
    manifest = JSON.parse(files["manifest.json"])
    expect(manifest["formats"]).to eq(%w[csv sas])
    [ program, "sas/formats.sas" ].each do |path|
      expect(manifest["files"].find { _1["path"] == path }).to include("rows" => 0, "sha256" => Digest::SHA256.hexdigest(files[path])), path
    end
    expect(files["README_ja.txt"].dup.force_encoding(Encoding::Windows_31J).encode("UTF-8")).to include("■ SAS", program, "日本語の SAS（文字コード shift-jis）")
    expect(files.keys.grep(/\.xpt\z/)).to eq([]) # XPORT はやめた
  end

  context "ラベルが SAS の上限（256 バイト）を超える spec" do
    let!(:world) do
      uat_study! do |spec|
        dm_items = spec["forms"].find { _1["oid"] == "DM" }["item_groups"].flat_map { _1["items"] }
        dm_items.find { _1["oid"] == "SEX" }["label"] = { "ja" => "性" * 100, "en" => "Sex" }
      end
    end

    it "読込プログラムのラベルを切り、警告を manifest と依頼の記録に入れる（4.6）" do
      sign_in(dm)
      post exports_path(study.id), params: { kind: "data", formats: %w[csv sas], options: { label_lang: "ja", encoding: "utf8" } }
      number = flash[:notice][/exp_[0-9A-Z]{26}/]
      perform_enqueued_jobs
      _job, files = export_zip(number)
      manifest = JSON.parse(files["manifest.json"])
      expect(manifest["warnings"]).to include({ "kind" => "sas_label_truncated", "column" => "DM.SEX", "count" => 1 })
      expect(JSON.parse(job_row(number)["warnings"])).to include(include("kind" => "sas_label_truncated"))
      read = files["sas/read_#{study.oid}.sas"].dup.force_encoding("UTF-8")
      expect(read[/SEX = '(.*?)'/, 1]).to eq("性" * 85)
      expect(csv(files["csv/meta/COLUMNS.csv"]).find { _1["DATASET"] == "DM" && _1["NAME"] == "SEX" }["LABEL"]).to eq("性" * 100) # 全文
    end
  end

  it "カットオフ日を付けると、臨床の日付で行・値を選び、終了の日付が後なら空にして継続中の印を付ける。DB の値は変えない（決定 24）",
     urs: %w[URS-EXP-001 URS-EXP-009] do
    day = Date.iso8601(site_today(site).to_s)
    later = (day + 400).iso8601
    save_form!(web_ctx(crc), study, log_event(study, s1), "AE", {
                 "AE_MAIN" => [ { "key" => "a", "values" => { "AETERM" => v("頭痛"), "AESTDAT" => v(day.iso8601), "AEONGO" => v("N"), "AEENDAT" => v(later) } },
                                { "key" => "b", "values" => { "AETERM" => v("悪心"), "AESTDAT" => v(later), "AEONGO" => v("Y") } } ]
               })
    sign_in(dm)
    request_export({ cutoff: day.iso8601, include_in_progress: true }) # 行は入力中のため、入力中も含める（決定 28）
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    job, files = export_zip(number)
    expect(job[:conditions]).to eq("日本語・UTF-8（BOM 付き）・すべての施設・カットオフ #{day.iso8601}・入力中も含む")
    ae = csv(files["csv/wide/AE.csv"])
    expect(ae.map { _1.values_at("IGSEQ", "AETERM", "AEONGO", "AEENDAT", "CUTONGO", "CUTITEMS") }).to eq([ [ "1", "頭痛", "Y", "", "Y", "AEONGO,AEENDAT" ] ])
    dm_row = csv(files["csv/wide/DM.csv"]).sole
    expect(dm_row).to include("SEX" => "M", "CUTITEMS" => "")
    expect(dm_row.keys).not_to include("CUTONGO") # 終了の日付がないデータセットには継続中の列を付けない
    expect(csv(files["csv/wide/SUBJECTS.csv"]).sole).to include("SUBJID" => s1.subject_no, "STATUS" => "enrolled")
    cols = csv(files["csv/meta/COLUMNS.csv"])
    expect(cols.find { _1["DATASET"] == "AE" && _1["NAME"] == "CUTONGO" }).to include("LABEL" => "カットオフの時点で継続中", "SASTYPE" => "char")
    manifest = JSON.parse(files["manifest.json"])
    expect(manifest["options"]).to include("cutoff" => day.iso8601)
    expect(manifest["cutoff"]).to include("date" => day.iso8601, "subjects_excluded" => 0, "subjects_rolled_back" => 0)
    expect(manifest["cutoff"]["datasets"]).to eq([ { "dataset" => "AE", "rows_excluded" => 1, "values_blanked" => 0, "rows_ongoing" => 1,
                                                     "values_replaced" => 1 } ])
    expect(files["README_ja.txt"].force_encoding("UTF-8")).to include("■ カットオフ（#{day.iso8601}）", "CUTONGO = Y")

    # カットオフなしの出力では DB の値のまま（2 行・転帰日あり）で、カットオフの列もない
    request_export({ include_in_progress: true })
    _job, plain = export_zip(flash[:notice][/exp_[0-9A-Z]{26}/].tap { perform_enqueued_jobs })
    expect(csv(plain["csv/wide/AE.csv"]).map { _1.values_at("AETERM", "AEONGO", "AEENDAT") }).to eq([ [ "頭痛", "N", later ], [ "悪心", "Y", "" ] ])
    expect(csv(plain["csv/wide/AE.csv"]).first.keys).not_to include("CUTONGO", "CUTITEMS")
    expect(JSON.parse(plain["manifest.json"])).not_to have_key("cutoff")

    # 登録日より前のカットオフ: 症例を外す
    request_export({ cutoff: (day - 1).iso8601 })
    _job, before = export_zip(flash[:notice][/exp_[0-9A-Z]{26}/].tap { perform_enqueued_jobs })
    expect(csv(before["csv/wide/SUBJECTS.csv"])).to eq([])
    expect(csv(before["csv/wide/AE.csv"])).to eq([])
    expect(JSON.parse(before["manifest.json"])["cutoff"]).to include("subjects_excluded" => 1)

    # カットオフ日の形が違えば断る。ダミーデータには付けられない
    count = read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") }
    request_export({ cutoff: "2026-02-30" })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.cutoff"))
    request_export({ cutoff: "2026/06/30" })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.cutoff"))
    request_export({ cutoff: "20260630" }) # Date.iso8601 は読めるが、YYYY-MM-DD の形だけを受け付ける
    expect(flash[:alert]).to eq(I18n.t("exports.errors.cutoff"))
    request_dummy({ cutoff: day.iso8601 })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options"))
    expect(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") }).to eq(count)
  end

  it "入力中のデータも含めると、入力中のフォーム・行も入れて横持ちに FORMSTAT（行ごとのフォームは行の状態）を足す（決定 28）",
     urs: %w[URS-EXP-001] do
    log_rows!
    sign_in(dm)
    request_export({ include_in_progress: "true" })
    job, files = export_zip(flash[:notice][/exp_[0-9A-Z]{26}/].tap { perform_enqueued_jobs })
    expect(job[:status]).to eq("done")
    ae = csv(files["csv/wide/AE.csv"])
    expect(ae.map { _1.values_at("IGSEQ", "AETERM", "FORMSTAT") }).to eq([ [ "2", "悪心, 軽度", "complete" ], [ "3", "発疹", "in_progress" ] ])
    expect(csv(files["csv/wide/DM.csv"]).sole["FORMSTAT"]).to eq("complete")
    expect(csv(files["csv/meta/COLUMNS.csv"]).find { _1["DATASET"] == "AE" && _1["NAME"] == "FORMSTAT" })
      .to include("LABEL" => "入力の状態", "SASTYPE" => "char", "SASLEN" => "11")
    expect(JSON.parse(files["manifest.json"])["options"]).to include("include_in_progress" => true)
    expect(files["README_ja.txt"].force_encoding("UTF-8")).to include("入力中のフォーム・行も入れています", "in_progress = 入力中")

    # 既定（含めない）は条件に残さない。真偽でない値とダミーデータには付けられない
    request_export({ include_in_progress: "false" })
    _job, plain = export_zip(flash[:notice][/exp_[0-9A-Z]{26}/].tap { perform_enqueued_jobs })
    expect(JSON.parse(plain["manifest.json"])["options"]).not_to have_key("include_in_progress")
    request_export({ include_in_progress: "yes" })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options"))
    request_dummy({ include_in_progress: true })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options"))
  end

  it "export.identifiable がなければ値を含める依頼はできない。依頼した本人でなければダウンロードできない" do
    sign_in(stat)
    get exports_path(study.id)
    expect(inertia.props[:kinds].find { _1[:value] == "data" }[:identifiable]).to be(false)
    request_export({}, identifiable: true)
    expect(flash[:alert]).to be_present
    expect(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") }).to eq(0)

    request_export
    perform_enqueued_jobs
    get exports_path(study.id)
    url = jobs.sole[:files].first[:url]
    sign_in(dm)
    get exports_path(study.id)
    expect(jobs).to eq([]) # 一覧は自分の依頼だけ
    get url
    expect(response).to redirect_to(exports_path(study.id))
    expect(flash[:alert]).to include("依頼した本人だけ")
  end

  it "zip は AES-256 で暗号化し、パスワードは依頼した本人だけが見られ、アクセスログに残り、期限の後に消える（DS-12 7.7）",
     urs: %w[URS-EXP-001] do
    sign_in(dm)
    2.times { request_export }
    perform_enqueued_jobs
    get exports_path(study.id)
    first, second = jobs
    expect(first[:password_url]).to eq(export_password_path(study.id, first[:id]))
    expect(response.body).not_to match(Exports::Password::PATTERN.source.gsub(/\\[Az]/, "")) # 一覧に値を入れない

    password = export_password(first)
    expect(password).to match(Exports::Password::PATTERN)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(export_password(second)).not_to eq(password) # 出力ごとに違う
    logs = access_logs(study_id: study.id).select { _1.event == "export_password" }
    expect(logs.map { _1.filters["job"] }).to eq([ first[:number], second[:number] ])
    expect(logs.map(&:to_json).join).not_to include(password)

    get first[:files].sole[:url]
    body = response.body
    expect(body).to include("manifest.json".b) # ファイルの名前は暗号化されない
    expect { zip_entries(body) }.to raise_error(Zip::Error, /password is required/)
    expect(body).not_to include("export_number".b)
    expect { zip_entries(body, "AAAAA-AAAAA-AAAAA-AAAAA") }.to raise_error(Zip::Error)
    expect(zip_entries(body, password)["README_ja.txt"].force_encoding("UTF-8")).to include("パスワード付き（AES-256）")

    sign_in(stat)
    post first[:password_url], as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["message"]).to include("依頼した本人だけ")
    expect(response.body).not_to include(password)

    expect(Exports::Build.purge_passwords!).to eq(0) # 期限の前は消さない
  end

  def request_dummy(options = {}, identifiable: false, formats: [ "csv" ])
    post exports_path(study.id), params: { kind: "dummy", formats:, options: { label_lang: "ja", encoding: "utf8" }.merge(options),
                                           include_identifiable: identifiable }, as: :json
  end

  def dummy_zip(number)
    get exports_path(study.id)
    job = jobs.find { _1[:number] == number }
    [ job, download_zip(job) ]
  end

  it "ダミーデータの SAS: 群のコード ARMCD に割付の群のコードリストの書式 $CLARM を付ける。表示は出力のラベルの言語（2026-12-17 のユーザーの決定）",
     urs: %w[URS-EXP-008] do
    sign_in(stat)
    request_dummy({ subjects: 2, site_count: 1, seed: 7, missing_rate: 0, label_lang: "en" }, formats: %w[csv sas])
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    job, files = dummy_zip(number)
    expect(job[:status]).to eq("done")
    formats = files["sas/formats.sas"].force_encoding("UTF-8")
    expect(formats).to include("value $CLARM\r\n    'A' = 'XY-123'\r\n    'B' = 'Placebo'\r\n  ;")
    expect(formats.index("value $CLARM")).to be > formats.index("value $CLSEX") # spec のコードリストの後
    read = files[files.keys.grep(%r{\Asas/read_}).sole].force_encoding("UTF-8")
    subjects = read[/data edcdata\.SUBJECTS .*?run;/m]
    expect(subjects[/^  format\r\n(.*?)\r\n  ;/m, 1]).to eq("    ARMCD $CLARM.") # 症例の表で書式を付けるのは群のコードだけ
    expect(csv(files["csv/meta/CODELISTS.csv"]).select { _1["CODELIST"] == "CL.ARM" }.map { _1["DECODE"] }).to eq(%w[XY-123 Placebo])
  end

  it "ダミーデータを依頼すると、入力に使っている版の spec から作った zip を、データの出力と同じ形で返す（決定 23）",
     urs: %w[URS-EXP-001 URS-EXP-008] do
    sign_in(stat)
    get exports_path(study.id)
    expect(inertia.props[:kinds].map { _1[:value] }).to eq(%w[data dummy release_history kri]) # STAT は版の履歴（study.read。15-6）と KRI（kri.read。15-7）も
    expect(inertia.props[:dummy]).to include(subjects: { default: 20, min: 1, max: 1000 }, seed_max: 2_147_483_647)

    request_dummy({ subjects: 6, site_count: 2, seed: 42, missing_rate: 0 })
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    job, files = dummy_zip(number)
    expect(job).to include(kind: "dummy", kind_label: "ダミーデータ", status: "done",
                           conditions: "日本語・UTF-8（BOM 付き）・症例 6・施設 2・欠測 0%・シード値 42")
    expect(job[:password_url]).to be_nil # 作った値なので暗号化しない（7.7）
    expect(files["README_ja.txt"].dup.force_encoding("UTF-8")).not_to include("パスワード")
    expect(job[:files].first[:name]).to match(/\A#{study.oid}_dummy_\d{8}T\d{6}Z\.zip\z/)
    expect(files.keys).to include("manifest.json", "README_ja.txt", "csv/wide/DM.csv", "csv/wide/AE.csv", "csv/wide/SUBJECTS.csv",
                                  "csv/meta/COLUMNS.csv")
    expect(files.keys.grep(%r{\Acsv/long/})).to eq([])
    subjects = csv(files["csv/wide/SUBJECTS.csv"])
    expect(subjects.map { _1["SUBJID"] }).to match_array(%w[DUMMY-001 DUMMY-002 DUMMY-003 DUMMY-004 DUMMY-005 DUMMY-006])
    expect(subjects.map { _1["SITEID"] }.uniq).to contain_exactly("D01", "D02")
    # ダミーの群・割付番号・因子の水準（本当の割付ではない。キーオープンの後のデータの出力と同じ列。DS-09 8.1）
    expect(subjects.first.keys.last(6)).to eq(%w[ARMCD ARM RANDNO STRAT1 STRAT2 STRAT3])
    expect(subjects.filter_map { _1["ARMCD"].presence }.uniq - %w[A B]).to eq([])
    allocated = subjects.select { _1["RANDDT"].present? }
    expect(allocated).not_to be_empty
    expect(allocated.sort_by { [ _1["RANDDT"], _1["SUBJID"] ] }.map { _1["RANDNO"] }).to eq((1..allocated.size).map { format("R%04d", _1) })
    expect(allocated.map { _1["ARMCD"] }).to all(be_present)
    expect(allocated.map { _1["STRAT1"] } - %w[0 1]).to eq([])
    expect(allocated.map { _1["STRAT3"] } - %w[<65 >=65]).to eq([])
    expect(subjects.reject { _1["RANDDT"].present? }.map { _1.values_at("ARMCD", "RANDNO", "STRAT1") }.flatten.compact_blank).to eq([])
    expect(files.values.join.force_encoding("UTF-8")).not_to include(s1.subject_no) # 入力されたデータは使わない
    expect(csv(files["csv/wide/DM.csv"]).map { _1["BRTHDAT"] }.compact_blank).not_to be_empty # 作った値なので伏せない
    subject_cols = csv(files["csv/meta/COLUMNS.csv"]).select { _1["DATASET"] == "SUBJECTS" }
    expect(subject_cols.find { _1["NAME"] == "ARMCD" }).to include("LABEL" => "ダミーの群のコード（本当の割付ではない）", "SASLEN" => "1")
    expect(subject_cols.find { _1["NAME"] == "ARM" }["SASLEN"]).to eq("プラセボ群".bytesize.to_s) # 群の名前のいちばん長いバイト数（SAS の長さ）
    expect(subject_cols.find { _1["NAME"] == "RANDNO" }).to include("LABEL" => "ダミーの割付番号（本当の割付ではない）", "SASLEN" => "20")
    expect(subject_cols.find { _1["NAME"] == "STRAT3" }).to include("SASLEN" => ">=65".bytesize.to_s)
    expect(subject_cols.find { _1["NAME"] == "STRAT2" }["LABEL"]).to eq("ダミーの割付因子の水準（本当の割付ではない）: 性別")
    # 割付の群のコードリスト（CL.ARM。spec の群から作り、spec のコードリストの後。2026-12-17 のユーザーの決定）
    expect(subject_cols.find { _1["NAME"] == "ARMCD" }).to include("CODELIST" => "CL.ARM", "SASFMT" => "$CLARM")
    expect(subject_cols.reject { _1["NAME"] == "ARMCD" }.map { _1.values_at("CODELIST", "SASFMT") }.flatten.compact_blank).to eq([])
    codelists = csv(files["csv/meta/CODELISTS.csv"])
    expect(codelists.last(2).map { _1.to_h.values }).to eq([ [ "CL.ARM", "text", "1", "A", "XY-123 群", "$CLARM" ],
                                                              [ "CL.ARM", "text", "2", "B", "プラセボ群", "$CLARM" ] ])
    expect(codelists.count { _1["CODELIST"] == "CL.ARM" }).to eq(2)
    manifest = JSON.parse(files["manifest.json"])
    expect(manifest).to include("kind" => "dummy", "masked_items" => [], "include_identifiable" => false,
                                "options" => { "label_lang" => "ja", "encoding" => "utf8", "subjects" => 6, "site_count" => 2, "seed" => 42,
                                               "missing_rate" => 0 })
    readme = files["README_ja.txt"].force_encoding("UTF-8")
    expect(readme).to include("ダミーデータです", "本当の割付ではありません", "options.seed = 42", "症例 6 例", "CODELISTS.csv の CL.ARM（割付群")
    expect(readme).not_to include("masked_items")

    # 同じシード値なら同じデータ（入力日時を除く）
    request_dummy({ subjects: 6, site_count: 2, seed: 42, missing_rate: 0 })
    again = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    _job, files2 = dummy_zip(again)
    %w[csv/wide/SUBJECTS.csv csv/wide/DM.csv csv/wide/AE.csv csv/wide/VS.csv].each { expect(files2[_1]).to eq(files[_1]), _1 }
  end

  it "ダミーデータの条件は空なら既定で、シード値は決めて残す。範囲の外・identifiable・ほかの種類の条件は断る", urs: "URS-EXP-008" do
    sign_in(dm)
    request_dummy
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    options = JSON.parse(job_row(number)["options"])
    expect(options).to include("subjects" => 20, "site_count" => 2, "missing_rate" => 5, "seed" => be_between(0, 2_147_483_647))
    request_dummy({ subjects: "", seed: nil })
    expect(JSON.parse(job_row(flash[:notice][/exp_[0-9A-Z]{26}/])["options"])).to include("subjects" => 20, "seed" => Integer)

    count = -> { read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") } }
    before = count.call
    request_dummy({ subjects: 1001 })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.dummy"))
    request_dummy({ missing_rate: 2.5 })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.dummy"))
    request_dummy({}, identifiable: true)
    expect(flash[:alert]).to eq(I18n.t("exports.errors.identifiable"))
    request_dummy({ sites: [ "11" ] })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options"))
    request_export({ seed: 1 })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options"))
    expect(count.call).to eq(before)
  end

  # 記録（15-6）は種類ごとの権限なので、施設の人も出力の画面を開ける（記録の出力のテストは export_records_spec.rb）
  it "export.blinded がない人は、データ・ダミーデータを選べず、依頼もできない" do
    sign_in(crc)
    get subjects_path(study.id)
    expect(nav_keys).to include("exports")
    get exports_path(study.id)
    expect(inertia.props[:kinds].map { _1[:value] }).not_to include("data", "dummy")
    %w[data dummy].each do |kind|
      post exports_path(study.id), params: { kind:, formats: [ "csv" ], options: { label_lang: "ja", encoding: "utf8" } }
      expect(flash[:alert]).to be_present
    end
    expect(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") }).to eq(0)
  end

  # 期限の判定は DB の時刻（export_download が EXPORT_EXPIRED で断る。DDL のテスト ⑤）。ここでは画面の状態の分け方だけ
  it "画面の状態は、完了の記録の前を記録中、期限を過ぎた完了を期限切れにする" do
    c = ExportsController.new
    expect(c.send(:job_status, { "status" => "queued" })).to eq("queued")
    expect(c.send(:job_status, { "status" => "done", "audited_at" => nil, "expired" => "f" })).to eq("recording")
    expect(c.send(:job_status, { "status" => "done", "audited_at" => "2026-12-14", "expired" => "f" })).to eq("done")
    expect(c.send(:job_status, { "status" => "done", "audited_at" => "2026-12-14", "expired" => "t" })).to eq("expired")
    expect(c.send(:job_status, { "status" => "failed" })).to eq("failed")
  end

  it "作れなければ 3 回まで試し、失敗を記録して画面に出す（7.3。メールは送らない）" do
    calls = 0
    allow_any_instance_of(Exports::Package).to receive(:write) { calls += 1; raise IOError, "書けない" } # rubocop:disable RSpec/AnyInstance
    sign_in(dm)
    request_export
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    expect(calls).to eq(3)
    expect(job_row(number)).to include("status" => "failed", "error" => "IOError: 書けない")
    expect(audit_events(study.id).find { _1.action == "export.fail" && _1.target_ref == number }).to be_present
    expect(enqueued_jobs.map { _1["job_class"] }).not_to include("MailJob")
    get exports_path(study.id)
    expect(jobs.sole).to include(status: "failed", error: "IOError: 書けない", files: [])
  end

  it "完了の記録の前に止まった出力は、定期処理が記録する（edc:jobs:exports）" do
    sign_in(dm)
    request_export
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    clear_enqueued_jobs
    job = job_row(number)
    Exports::Build.produce(Exports::Build.worker_ctx(job), job) # 作成とコミットだけ（記録の前に止まった）
    expect(job_row(number)).to include("status" => "done", "audited_at" => nil)
    get exports_path(study.id)
    expect(jobs.sole).to include(status: "recording", files: [])
    expect(Exports::Build.run_pending!).to include(:done)
    expect(job_row(number)["audited_at"]).to be_present
    expect(audit_events(study.id).count { _1.action == "export.complete" }).to eq(1)
  end
end
