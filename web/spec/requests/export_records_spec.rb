# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# 記録の出力（DS-12 4.1・4.7・6.7・12 章。段階 15 の 15-6。2026-12-16 のユーザーの決定）: 監査証跡・アクセスログ・クエリの履歴・
# 逸脱の一覧・署名の記録・版の履歴を CSV（csv/records/）と表の PDF（pdf/。A4 横・人が読む列）にする。依頼できるのは種類ごとに
# 画面で見られる人（施設を限った付与ではその施設のクエリ・逸脱・署名と版の履歴）。監査証跡の画面の「出力」は今の絞り込みのまま
# 依頼し（決定 18）、全体（試験 0）の監査証跡・アクセスログは全体の監査証跡の画面の「出力」のタブで受け取る
RSpec.describe "記録の出力", type: :request do
  include_context "repeatable read"

  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let!(:site2) { enrolling_site!(study, builder, "12") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:crc2) { staff!(study, "CRC", site2.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:office) { staff!(study, "STUDY_OFFICE") }
  let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }
  def jobs = inertia.props[:jobs]
  def kind_values = inertia.props[:kinds].map { _1[:value] }
  def number_of_notice = flash[:notice].to_s[/exp_[0-9A-Z]{26}/]

  def request_record(kind, formats: [ "csv" ], options: {}, identifiable: false, path: exports_path(study.id))
    post path, params: { kind:, formats:, options: { label_lang: "ja" }.merge(options), include_identifiable: identifiable }
  end

  def csv(bytes)
    CSV.parse(bytes.dup.force_encoding(Encoding::UTF_8).delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n").map(&:to_h)
  end

  def csv_header(bytes) = CSV.parse_line(bytes.dup.force_encoding(Encoding::UTF_8).delete_prefix("\u{FEFF}"), row_sep: "\r\n")

  # 依頼した出力を作って zip を受け取る（一覧の画面と zip の URL）
  def built_zip(number, list_path)
    perform_enqueued_jobs
    get list_path
    job = jobs.find { _1[:number] == number }
    expect(job).to include(status: "done")
    files = download_zip(job)
    expect(response.media_type).to eq("application/zip")
    [ job, files ]
  end

  def job_row(number, scope_study = study)
    Db::Scope.read(RequestContext.system(global_read: true), studies: [ scope_study.is_a?(Integer) ? scope_study : scope_study.id ]) do
      ApplicationRecord.lease_connection.select_one("SELECT * FROM export_jobs WHERE number = $1", "spec", [ number ])
    end
  end

  def scr_form(subject, form_oid) = form_instance(study, log_event(study, subject, "SCR"), form_oid)

  # 表の PDF の HTML を受け取る（PDF そのものは Chromium で作る）
  def capture_table_html
    htmls = []
    allow(Exports::TablePdf).to receive(:html).and_wrap_original { |m, **kw| m.call(**kw).tap { htmls << _1 } }
    htmls
  end

  it "監査証跡の画面の「出力」は今の絞り込みのまま依頼し、CSV（すべての列）と表の PDF（人が読む列）を zip にする（決定 18）",
     urs: %w[URS-AUD-005 URS-EXP-001] do
    htmls = capture_table_html
    sign_in(dm)
    get exports_path(study.id)
    kinds = inertia.props[:kinds].index_by { _1[:value] }
    expect(kinds["audit_trail"]).to include(record: true, fields: [ "period" ], identifiable: true, sites: [], formats: [ { value: "csv", label: "CSV" }, { value: "pdf", label: "PDF" } ])
    expect(kinds["access_log"]).to include(fields: [ "period" ], identifiable: false)
    expect(kinds["queries"]).to include(fields: [ "sites" ], identifiable: false)
    expect(kinds["release_history"]).to include(fields: [], sites: [])
    expect(kinds["data"]).to include(record: false, fields: %w[sites cutoff include_in_progress], identifiable: true)
    get audit_trails_path(study.id, subject: s1.subject_no)
    expect(inertia.props[:export]).to include(kind: "audit_trail", url: exports_path(study.id), can_identifiable: true)
    get audit_access_logs_path(study.id)
    expect(inertia.props[:export]).to include(kind: "access_log", can_identifiable: false)
    get audit_verifications_path(study.id)
    expect(inertia.props[:export]).to be_nil

    request_record("audit_trail", formats: %w[csv pdf], options: { encoding: "utf8", subject: s1.subject_no, form: "DM", from: "2026-01-01" })
    number = number_of_notice
    expect(number).to be_present
    expect(audit_events(study.id).find { _1.action == "export.request" && _1.target_ref == number }.new_value["options"])
      .to eq("label_lang" => "ja", "encoding" => "utf8", "subject" => s1.subject_no, "form" => "DM", "from" => "2026-01-01")
    job, files = built_zip(number, exports_path(study.id))
    expect(job[:conditions]).to eq("日本語・UTF-8（BOM 付き）・症例 #{s1.subject_no}・フォーム DM・開始日 2026-01-01")
    expect(job[:files].sole[:name]).to match(/\A#{study.oid}_audit_trail_\d{8}T\d{6}Z\.zip\z/)
    expect(files.keys).to contain_exactly("manifest.json", "README_ja.txt", "EXPORT_RECORD_ja.pdf", "csv/records/AUDIT.csv", "pdf/audit_trail_ja.pdf")

    # CSV: すべての列。絞り込みのとおり（症例・フォーム）。identifiable の値は伏せて MASKED = Y
    expect(csv_header(files["csv/records/AUDIT.csv"])).to eq(Exports::Records::AUDIT_COLS)
    rows = csv(files["csv/records/AUDIT.csv"])
    expect(rows).not_to be_empty
    expect(rows.map { _1["SUBJID"] }.uniq).to eq([ s1.subject_no ])
    expect(rows.map { _1["FORM_OID"] }.uniq).to eq([ "DM" ])
    expect(rows.map { _1["SEQ"].to_i }).to eq(rows.map { _1["SEQ"].to_i }.sort)
    birth = rows.find { _1["ITEM_OID"] == "BRTHDAT" }
    expect(birth).to include("MASKED" => "Y", "NEW_VALUE" => nil, "ACTOR_LOGIN" => crc.login)
    expect(birth["OCCURRED_UTC"]).to match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/)
    expect(birth["OCCURRED_LOCAL"]).to match(/\A\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\z/)
    expect(rows.find { _1["ITEM_OID"] == "SEX" }["NEW_VALUE"]).to include("M")

    manifest = JSON.parse(files["manifest.json"])
    expect(manifest).to include("kind" => "audit_trail", "formats" => %w[csv pdf], "masked_items" => [ "DM.BRTHDAT" ], "sites" => nil)
    expect(manifest["study"]).to include("oid" => study.oid)
    expect(manifest["files"].map { _1["path"] }).to contain_exactly("README_ja.txt", "csv/records/AUDIT.csv", "pdf/audit_trail_ja.pdf")
    expect(files["pdf/audit_trail_ja.pdf"]).to start_with("%PDF-")
    expect(files["EXPORT_RECORD_ja.pdf"]).to start_with("%PDF-")
    readme = files["README_ja.txt"].force_encoding("UTF-8")
    expect(readme).to include("csv/records/AUDIT.csv", "pdf/audit_trail_ja.pdf", "UTC の ISO 8601", "MASKED = Y", "■ 列")
    expect(readme).not_to include("COLUMNS.csv")

    # PDF: 人が読む列（要求 ID・plan は CSV だけ）、条件は表紙、伏せた値は「伏せた値」
    html = htmls.sole
    expect(html).to include("A4 landscape", "症例</th><td>#{s1.subject_no}", "フォーム</th><td>DM", "（伏せた値）", "変更前", "変更後")
    expect(html).not_to include("REQUEST_ID", "要求 ID</th>", "施設</th>")
  end

  it "identifiable の値は export.identifiable を持つ人が試験の監査証跡にだけ含められる（ほかの種類・アクセスログは断る）",
     urs: %w[URS-EXP-002] do
    sign_in(dm)
    request_record("audit_trail", options: { encoding: "utf8", form: "DM" }, identifiable: true)
    _job, files = built_zip(number_of_notice, exports_path(study.id))
    expect(csv(files["csv/records/AUDIT.csv"]).find { _1["ITEM_OID"] == "BRTHDAT" }).to include("MASKED" => nil, "NEW_VALUE" => include("1960-04-01"))
    expect(JSON.parse(files["manifest.json"])).to include("include_identifiable" => true, "masked_items" => [])
    expect(files["README_ja.txt"].force_encoding("UTF-8")).to include("identifiable の項目の値を含みます")

    count = -> { read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") } }
    before = count.call
    request_record("access_log", options: { encoding: "utf8" }, identifiable: true)
    expect(flash[:alert]).to eq(I18n.t("exports.errors.identifiable"))
    request_record("queries", options: { encoding: "utf8" }, identifiable: true)
    expect(flash[:alert]).to eq(I18n.t("exports.errors.identifiable"))
    request_record("audit_trail", options: { encoding: "utf8", event: "login_success" })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.options")) # 出来事はアクセスログの絞り込み
    request_record("audit_trail", options: { encoding: "utf8", from: "2026-12-31", to: "2026-01-01" })
    expect(flash[:alert]).to eq(I18n.t("audit.errors.period"))
    request_record("audit_trail", options: { encoding: "utf8", user: "x" * 101 })
    expect(flash[:alert]).to eq(I18n.t("exports.errors.filter", max: 100))
    request_record("queries", formats: [ "sas" ])
    expect(flash[:alert]).to eq(I18n.t("exports.errors.formats"))
    expect(count.call).to eq(before)
  end

  it "施設を限った付与の人（CRC）は、自分の施設のクエリ・逸脱・署名と版の履歴だけを依頼できる（データ・監査証跡はできない）",
     urs: %w[URS-EXP-001 URS-QRY-001] do
    s2 = ready_subject!(study, site2, crc2, rand_event: false).first
    q1 = call!(Queries::Raise, web_ctx(dm), study:, form_instance: scr_form(s1, "DM"), group: "DM_MAIN", row: 1, item: "SEX",
                                            text: "性別をご確認ください。")
    call!(Queries::Raise, web_ctx(dm), study:, form_instance: scr_form(s2, "DM"), group: "DM_MAIN", row: 1, item: "SEX", text: "施設 12 のクエリ")
    call!(Queries::Respond, web_ctx(crc), study:, query: q1, action: "answer", body: "原資料で男性を確認しました。")

    sign_in(crc)
    get subjects_path(study.id)
    expect(nav_keys).to include("exports")
    get exports_path(study.id)
    expect(kind_values).to eq(%w[queries deviations signatures release_history])
    expect(inertia.props[:kinds].find { _1[:value] == "queries" }[:sites].map { _1[:value] }).to eq([ "11" ])
    expect(inertia.props[:kinds].map { _1[:identifiable] }.uniq).to eq([ false ])
    expect(inertia.props[:key_open]).to be(false)

    count = -> { read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs", "spec") } }
    before = count.call
    request_record("data", options: { encoding: "utf8" })
    expect(flash[:alert]).to be_present
    request_record("audit_trail", options: { encoding: "utf8" })
    expect(flash[:alert]).to be_present
    request_record("queries", options: { encoding: "utf8", sites: [ "12" ] })
    expect(flash[:alert]).to include("権限のない施設")
    expect(count.call).to eq(before)

    request_record("queries", formats: %w[csv pdf], options: { encoding: "utf8" })
    number = number_of_notice
    job, files = built_zip(number, exports_path(study.id))
    expect(job[:conditions]).to eq("日本語・UTF-8（BOM 付き）・施設 11")
    queries = csv(files["csv/records/QUERIES.csv"])
    expect(queries.map { _1.values_at("QUERY_NO", "SITEID", "SUBJID", "ITEM_OID", "TEXT_JA") })
      .to eq([ [ q1.number, "11", s1.subject_no, "SEX", "性別をご確認ください。" ] ])
    messages = csv(files["csv/records/QUERY_MESSAGES.csv"])
    expect(messages.map { _1.values_at("QUERY_NO", "MSG_SEQ", "BODY", "AUTHOR") }).to eq([ [ q1.number, "1", "原資料で男性を確認しました。", crc.login ] ])
    expect(queries.sole["ANSWER_COUNT"]).to eq("1")
    expect(JSON.parse(files["manifest.json"])).to include("sites" => [ "11" ], "masked_items" => [])
    expect(files["pdf/queries_ja.pdf"]).to start_with("%PDF-")

    request_record("release_history")
    _job, files = built_zip(number_of_notice, exports_path(study.id))
    history = csv(files["csv/records/RELEASE_HISTORY.csv"])
    expect(history.map { _1.values_at("KIND", "SEQ") }).to include([ "uat", "1" ])
    expect(csv_header(files["csv/records/RELEASE_HISTORY.csv"])).to eq(Exports::Records::RELEASE_COLS)
  end

  it "逸脱・署名の記録は試験全体の付与なら全施設、PDF だけでも作れる。研究事務局は版の履歴・クエリ・逸脱を依頼できる",
     urs: %w[URS-EXP-001] do
    htmls = capture_table_html
    sign_in(dm)
    request_record("signatures", formats: %w[csv pdf], options: { encoding: "utf8" })
    _job, files = built_zip(number_of_notice, exports_path(study.id))
    expect(csv_header(files["csv/records/SIGNATURES.csv"])).to eq(Exports::Records::SIGNATURE_COLS)
    expect(JSON.parse(files["manifest.json"])["sites"]).to be_nil
    expect(htmls.last).to include(I18n.t("exports.table.empty", locale: :ja), "施設</th><td>#{I18n.t('exports.sites_all', locale: :ja)}")

    request_record("deviations", formats: [ "pdf" ], options: { label_lang: "en", encoding: "cp932" }) # PDF だけなら文字コードは記録しない
    job, files = built_zip(number_of_notice, exports_path(study.id))
    expect(job[:conditions]).to eq("英語・すべての施設")
    expect(files.keys).to contain_exactly("manifest.json", "README_ja.txt", "EXPORT_RECORD_en.pdf", "pdf/deviations_en.pdf")
    expect(JSON.parse(files["manifest.json"])["options"]).to eq("label_lang" => "en")
    expect(files["README_ja.txt"].force_encoding("UTF-8")).not_to include("CSV: 文字コード", "■ 列")
    expect(htmls.last).to include("Deviations", "No matching records.", "Sites</th><td>All sites")

    sign_in(office)
    get exports_path(study.id)
    expect(kind_values).to eq(%w[queries deviations release_history kri]) # KRI は 15-7
  end

  it "署名の記録の表の PDF は、署名者の氏名・日時（依頼した人のタイムゾーン）・意味（画面と同じ DB の文言）を同じ行に出し、CSV は意味のコード（OQ-SIG-03。§11.50）",
     urs: %w[URS-ESG-001] do
    pi = staff!(study, "PI", site.site_id)
    session = UserSession.find_by(token_digest: UserSession.digest(start_session!(pi)))
    call!(Signatures::Sign, web_ctx(pi), session:, study:, target_type: "subject", target_ids: [ s1.id ], password: EdcFactory::PASSWORD,
                                         login: pi.login)
    signed_at = read_scope(study) do
      ApplicationRecord.lease_connection.select_value("SELECT signed_at FROM signatures WHERE study_id = $1", "spec", [ study.id ])
    end
    local = signed_at.in_time_zone("Asia/Tokyo").strftime("%Y-%m-%d %H:%M:%S")
    meaning_ja = "責任: 記録の内容を確認し、責任を持ちます"
    htmls = capture_table_html
    sign_in(dm)
    request_record("signatures", formats: %w[csv pdf], options: { encoding: "utf8" })
    _job, files = built_zip(number_of_notice, exports_path(study.id))
    row = Nokogiri::HTML(htmls.last).css("tbody tr").map { |tr| tr.css("td").map { _1.text.gsub(/\s+/, " ").strip } }.sole
    expect(row.values_at(2, 3, 4)).to eq([ meaning_ja, "#{pi.name_ja} / #{pi.login}", local ]) # 意味・署名者・日時
    expect(row[0]).to include(s1.subject_no)
    expect(csv(files["csv/records/SIGNATURES.csv"]).sole).to include("SUBJID" => s1.subject_no, "MEANING" => "responsibility", "SIGNER_LOGIN" => pi.login,
                                                                    "SIGNER_NAME" => pi.name_ja, "SIGNED_LOCAL" => local)

    request_record("signatures", formats: [ "pdf" ], options: { label_lang: "en" }) # 英語のラベルでは意味も英語
    built_zip(number_of_notice, exports_path(study.id))
    expect(Nokogiri::HTML(htmls.last).css("tbody tr td").map(&:text))
      .to include("Responsibility: I have reviewed this record and take responsibility for its content")
  end

  it "PDF は 5,000 行まで。超えたら作り直さずに失敗にし、理由を画面に出す" do
    stub_const("Exports::Records::PDF_MAX_ROWS", 1)
    builds = 0
    allow(Exports::Records).to receive(:new).and_wrap_original { |m, **kw| builds += 1; m.call(**kw) }
    calls = 0
    allow(Documents::Pdf).to receive(:render).and_wrap_original { |m, *a| calls += 1; m.call(*a) }
    sign_in(dm)
    request_record("audit_trail", formats: [ "pdf" ])
    rows = audit_events(study.id).size
    number = number_of_notice
    perform_enqueued_jobs
    message = "PDF は 1 行まで"
    expect(job_row(number)).to include("status" => "failed")
    expect(job_row(number)["error"]).to start_with(message).and include("#{rows} 行") # 全体の行数を知らせる
    expect(calls).to eq(0) # 表を作る前に断る（Chromium を使わない）
    expect(builds).to eq(1) # 作り直しても同じなので試し直さない
    get exports_path(study.id)
    expect(jobs.sole).to include(status: "failed", error: start_with(message))
    expect(audit_events(study.id).count { _1.action == "export.fail" && _1.target_ref == number }).to eq(1)
  end

  context "全体（試験 0）の監査証跡・アクセスログ" do
    let(:auditor) do
      user = create_user!
      grant!(user, create_global_role!(code: "AUDIT_GLOBAL_#{next_seq(:ag)}", permissions: %w[audit.read_global]), study: nil)
      user
    end

    it "全体の監査証跡の画面の「出力」から今の絞り込みで依頼し、「出力」のタブで受け取る（試験の種類は断る）",
       urs: %w[URS-AUD-005 URS-AUD-007 URS-EXP-001] do
      sync_global_roles!
      htmls = capture_table_html
      sign_in(auditor)
      get admin_audit_access_logs_path(event: "login_success")
      expect(inertia.props[:tabs][:items].map { _1[:key] }).to eq(%w[trail access exports])
      expect(inertia.props[:export]).to include(kind: "access_log", url: admin_audit_exports_path, can_identifiable: false)
      get admin_audit_trails_path
      expect(inertia.props[:export]).to include(kind: "audit_trail", can_identifiable: false)

      request_record("queries", path: admin_audit_exports_path)
      expect(flash[:alert]).to eq(I18n.t("exports.errors.kind_global"))
      request_record("audit_trail", options: { encoding: "utf8" }, identifiable: true, path: admin_audit_exports_path)
      expect(flash[:alert]).to eq(I18n.t("exports.errors.identifiable"))

      request_record("access_log", formats: %w[csv pdf], options: { encoding: "utf8", event: "login_success" }, path: admin_audit_exports_path)
      number = number_of_notice
      expect(response).to redirect_to(admin_audit_exports_path)
      expect(job_row(number, 0)).to include("study_id" => 0, "kind" => "access_log")
      perform_enqueued_jobs
      get admin_audit_exports_path
      expect(inertia.component).to eq("Audit/Exports")
      expect(inertia.props[:tabs][:active]).to eq("exports")
      job = jobs.sole
      expect(job).to include(number:, status: "done", conditions: "日本語・UTF-8（BOM 付き）・出来事 login_success")
      expect(job[:files].sole[:name]).to match(/\AGLOBAL_access_log_\d{8}T\d{6}Z\.zip\z/)
      expect(job[:files].sole[:url]).to start_with("/admin/audit/exports/")
      files = download_zip(job)
      rows = csv(files["csv/records/ACCESS_LOG.csv"])
      expect(rows.map { _1["EVENT"] }.uniq).to eq([ "login_success" ])
      expect(rows.map { _1["ACTOR_LOGIN"] }).to include(auditor.login)
      manifest = JSON.parse(files["manifest.json"])
      expect(manifest).to include("study" => nil, "study_version" => nil, "masked_items" => [])
      expect(files["EXPORT_RECORD_ja.pdf"]).to start_with("%PDF-")
      expect(htmls.last).to include(I18n.t("exports.table.global", locale: :ja), "出来事</th><td>login_success")
      expect(access_logs(study_id: 0).select { _1.event == "export_download" }.map { _1.filters["job"] }).to eq([ number ])

      # 試験の出力の画面の一覧には出ず、ほかの人はダウンロードできない
      sign_in(dm)
      get job[:files].sole[:url]
      expect(response).to have_http_status(:forbidden)
      post job[:password_url], as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end
end
