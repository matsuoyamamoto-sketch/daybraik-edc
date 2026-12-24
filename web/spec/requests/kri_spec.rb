# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# KRI（DS-12 10 章、URS-AI-007。段階 15 の 15-7。2026-12-17 のユーザーの決定。決定 31）: サイドバーの「KRI」の画面（すべての指標と
# 試験の中央値。色は付けない）、出力の画面の種類「KRI」の CSV（csv/kri/）、MCP の kri_get。値はすべて DB の kri_site_stats・
# kri_study_median（基準日は今日・猶予日数 7 日で固定）。試験全体の kri.read が要る（施設を限った付与は見られない）
RSpec.describe "KRI", type: :request, urs: %w[URS-AI-007] do
  include_context "repeatable read"

  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let!(:site2) { enrolling_site!(study, builder, "12") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:crc2) { staff!(study, "CRC", site2.site_id) }
  let(:dm) { staff!(study, "DM") }
  # 施設 11 に 2 例、施設 12 に 1 例。施設 11 の 1 例目に手動クエリ（回答あり）
  let!(:subjects) do
    s1 = ready_subject!(study, site, crc, rand_event: false).first
    s2 = ready_subject!(study, site, crc, rand_event: false).first
    s3 = ready_subject!(study, site2, crc2, rand_event: false).first
    q = call!(Queries::Raise, web_ctx(dm), study:, form_instance: form_instance(study, log_event(study, s1, "SCR"), "DM"), group: "DM_MAIN",
                                           row: 1, item: "SEX", text: "性別をご確認ください。")
    call!(Queries::Respond, web_ctx(crc), study:, query: q, action: "answer", body: "原資料で確認しました。")
    [ s1, s2, s3 ]
  end

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  # DB の関数の値（経路 system。権限を問わない）
  def db_rows
    read_scope(study) do
      ApplicationRecord.lease_connection.select_all("SELECT * FROM kri_site_stats($1)", "spec", [ study.id ]).to_a.index_by { _1["site_code"] }
    end
  end

  def db_median = JSON.parse(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT kri_study_median($1)::text", "spec", [ study.id ]) })

  def num(value) = value.nil? ? nil : (value.to_s.include?(".") ? value.to_f : value.to_i)

  def csv(bytes)
    CSV.parse(bytes.dup.force_encoding(Encoding::UTF_8).delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n").map(&:to_h)
  end

  it "サイドバーの「KRI」の画面に、施設ごとのすべての指標と試験の中央値を DB の kri_site_stats と同じ値で出す（基準日は今日・猶予 7 日）" do
    sign_in(dm)
    get kri_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("Kri/Index")
    expect(nav_keys).to include("kri")
    props = inertia.props
    expect(props[:ref_date]).to eq(Time.current.in_time_zone("Asia/Tokyo").to_date.iso8601)
    expect(props[:grace_days]).to eq(7)
    expect(props[:metrics].map { _1[:key] }).to eq(Kri::Stats::METRICS.keys)
    expect(props[:metrics].select { _1[:median] }.map { _1[:key] }).to eq(Kri::Stats::MEDIAN)
    expect(props[:metrics].find { _1[:key] == "expected_forms" }[:help]).to include("7 日")
    rows = props[:rows].index_by { _1[:site_code] }
    expect(rows.keys).to eq(db_rows.keys) # 施設番号の順
    expect(rows["11"][:name]).to eq("架空病院 11")
    db_rows.each do |code, r|
      expected = Kri::Stats::METRICS.keys.to_h { [ _1, num(r[_1]) ] }
      expect(rows[code][:values].transform_keys(&:to_s)).to eq(expected), code
    end
    expect(rows["11"][:values]).to include(subjects: 2, queries: 1, answered_queries: 1)
    expect(rows["12"][:values]).to include(subjects: 1, queries: 0)
    expect(props[:median].transform_keys(&:to_s)).to eq(db_median)
    expect(props[:exports_url]).to eq(exports_path(study.id))
  end

  it "kri.read のない人・施設を限った付与の人には、画面・サイドバー・出力の種類に出さない（施設を限った付与は MCP も断る）" do
    sign_in(crc)
    get kri_path(study.id)
    expect(response).to have_http_status(:forbidden)
    get study_path(study.id)
    expect(nav_keys).not_to include("kri")

    site_dm = staff!(study, "DM", site.site_id) # 施設 11 に限った付与（kri.read を持つが試験全体ではない）
    sign_in(site_dm)
    get kri_path(study.id)
    expect(response).to have_http_status(:forbidden)
    get exports_path(study.id)
    expect(nav_keys).not_to include("kri")
    expect(inertia.props[:kinds].map { _1[:value] }).not_to include("kri")
    expect(inertia.props[:kinds].map { _1[:value] }).to include("queries")
    post exports_path(study.id), params: { kind: "kri", formats: [ "csv" ], options: { label_lang: "ja" } }
    expect(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM export_jobs WHERE kind = 'kri'") }).to eq(0)

    result = mcp_call(issue_mcp_token!(site_dm, scopes: "edc.data"), "kri_get", { study: study.oid })
    expect(error_code(result)).to eq("PERMISSION_DENIED")
    expect(result.dig("structuredContent", "error", "message"))
      .to eq(I18n.t("mcp.errors.study_wide_required", study: study.oid, permission: "kri.read")) # DB が断る前にアプリが断る
  end

  it "CSV は出力の画面の種類「KRI」で依頼し、依頼の施設の行（csv/kri/KRI.csv）と試験全体の中央値（KRI_STUDY_MEDIAN.csv）を出す" do
    sign_in(dm)
    get exports_path(study.id)
    kind = inertia.props[:kinds].find { _1[:value] == "kri" }
    expect(kind).to include(required: "csv", fields: [ "sites" ], identifiable: false)
    expect(kind[:formats].map { _1[:value] }).to eq([ "csv" ])

    post exports_path(study.id), params: { kind: "kri", formats: [ "pdf" ], options: { label_lang: "ja" } } # PDF はない
    expect(flash[:alert]).to eq(I18n.t("exports.errors.formats"))

    post exports_path(study.id), params: { kind: "kri", formats: [ "csv" ], options: { label_lang: "en", sites: [ "11" ] } }
    number = flash[:notice].to_s[/exp_[0-9A-Z]{26}/]
    expect(number).to be_present
    perform_enqueued_jobs
    get exports_path(study.id)
    job = inertia.props[:jobs].find { _1[:number] == number }
    expect(job).to include(status: "done")
    expect(job[:conditions]).to include("11")
    entries = download_zip(job)
    expect(entries.keys).to include("csv/kri/KRI.csv", "csv/kri/KRI_STUDY_MEDIAN.csv", "README_ja.txt", "manifest.json")
    expect(entries.keys.grep(%r{\Acsv/records/|\Apdf/})).to be_empty

    today = Time.current.in_time_zone("Asia/Tokyo").to_date.iso8601
    rows = csv(entries["csv/kri/KRI.csv"])
    expect(rows.map { _1["SITEID"] }).to eq([ "11" ]) # 依頼の施設だけ
    r = db_rows["11"]
    expect(rows.sole).to include("SITE_NAME" => "架空病院 11", "REF_DATE" => today, "GRACE_DAYS" => "7", "SUBJECTS" => "2", "QUERIES" => "1",
                                 "ANSWERED_QUERIES" => "1")
    Kri::Stats::METRICS.each_key { |key| expect(num(rows.sole[key.upcase])).to eq(num(r[key])), key }
    expect(rows.sole["QUERIES_PER_100"]).to match(/\A\d+\.\d{2}\z/) # DB と同じ桁（値 100 件あたり。小数 2 桁）
    expect(rows.sole.keys).to eq(Exports::Records::KRI_COLS)
    median = csv(entries["csv/kri/KRI_STUDY_MEDIAN.csv"]).sole
    expect(median.keys).to eq(Exports::Records::KRI_MEDIAN_COLS)
    expect(median).to include("REF_DATE" => today, "GRACE_DAYS" => "7")
    db_median.each { |key, value| expect(num(median[key.upcase])).to eq(value), key } # 施設で絞っても試験全体の中央値

    manifest = JSON.parse(entries["manifest.json"])
    expect(manifest).to include("kind" => "kri", "sites" => [ "11" ], "kri" => { "ref_date" => today, "grace_days" => 7 }, "masked_items" => [])
    readme = entries["README_ja.txt"].force_encoding(Encoding::UTF_8)
    expect(readme).to include("csv/kri/KRI.csv", "■ 数え方", "猶予日数は 7 日", "OVERDUE_VISITS 期限超過の Visit の数")
    expect(readme).not_to include("変更前後の値", "COLUMNS.csv")
  end

  describe "MCP の kri_get" do
    let(:token) { issue_mcp_token!(dm, scopes: "edc.data") }

    it "施設ごとの集計値（値のない指標は返さない）と試験の中央値を返し、sites で絞って施設番号の順に区切る。症例単位の値は返さない" do
      result = mcp_call(token, "kri_get", { study: study.oid })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      expect(body["study_median"]).to eq(db_median)
      expect(body["next_cursor"]).to be_nil
      expect(body["items"].map { _1["site"] }).to eq(db_rows.keys)
      body["items"].each do |item|
        r = db_rows[item["site"]]
        expected = Mcp::Tools::KriGet::FIELDS.to_h { [ _1, num(r[_1]) ] }.compact
        expect(item.except("site")).to eq(expected), item["site"]
      end
      expect(body["items"].flat_map(&:keys).uniq - %w[site] - Mcp::Tools::KriGet::FIELDS).to be_empty
      expect(body["items"].find { _1["site"] == "11" }).to include("subjects" => 2)
      expect(result["content"].first["text"]).to include("基準日", "猶予日数 7 日")

      only = mcp_call(token, "kri_get", { study: study.oid, sites: [ "12" ] })["structuredContent"]
      expect(only["items"].map { _1["site"] }).to eq([ "12" ])
      expect(only["study_median"]).to eq(db_median)

      first = mcp_call(token, "kri_get", { study: study.oid, page_size: 1 })["structuredContent"]
      expect(first["items"].map { _1["site"] }).to eq([ db_rows.keys.first ])
      second = mcp_call(token, "kri_get", { study: study.oid, page_size: 1, cursor: first["next_cursor"] })["structuredContent"]
      expect(second["items"].map { _1["site"] }).to eq([ db_rows.keys.second ])
    end
  end
end
