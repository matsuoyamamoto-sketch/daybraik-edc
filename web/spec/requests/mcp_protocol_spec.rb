# frozen_string_literal: true

require "rails_helper"

# プロトコル原本を MCP で渡す（protocol_get と 5 分・1 回かぎりの URL /protocol_files/<トークン>。DS-03 9 章・MCP 設計書 4 章 B。
# 2026-12-14 のユーザーの決定: 原本を渡したことはアクセスログだけに残す・URL は 5 分・1 回かぎり・本番でも使える）
RSpec.describe "MCP のプロトコル原本（protocol_get）", type: :request do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:token) { issue_mcp_token!(dm) }
  let(:pdf) { "%PDF-1.7\n架空のプロトコル 2.0\n%%EOF\n".b }
  let(:docx) { "PK\x03\x04".b + "[Content_Types].xml word/document.xml 2.0".b }

  before { https! }

  def upload(kind: "protocol", version: "2.0", name: "protocol_v2.0.pdf", bytes: pdf)
    result = ProtocolDocuments::Upload.call(web_ctx(dm), study:, doc_kind: kind, protocol_version: version, file_name: name, bytes:,
                                                         document_date: "2026-11-01")
    expect(result).to be_success, result.inspect
    result.value
  end

  def protocol_get(args = {}) = mcp_call(token, "protocol_get", { study: study.oid }.merge(args))
  def downloads = access_logs(study_id: study.id).select { _1.event == "protocol_download" }
  def fetch(url) = get(URI(url).path)

  it "使用可の原本の版・SHA-256 と原本ごとの URL を返し、URL はログインなしで 1 回だけ使える。取り出しはアクセスログに残る",
     urs: %w[URS-PRT-001 URS-MCP-006 URS-AUD-006 URS-PRT-007] do
    upload(version: "1.0", name: "protocol_v1.0.pdf", bytes: "%PDF-1.7 v1".b)
    upload
    upload(name: "protocol_v2.0.docx", bytes: docx)
    upload(kind: "appendix", name: "appendix_v2.0.pdf", bytes: "%PDF-1.7 appendix".b)
    old = upload(version: "3.0", name: "protocol_v3.0.pdf", bytes: "%PDF-1.7 v3".b)
    expect(ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: old, reason: "誤った版を登録した")).to be_success

    got = protocol_get["structuredContent"]
    expect(got["version"]).to eq("2.0") # 版を省くと、いちばん新しく登録した使用可の本文の版（3.0 は取り下げ）
    expect(got["documents"].map { _1.values_at("kind", "file_name") })
      .to eq([ %w[protocol protocol_v2.0.docx], %w[protocol protocol_v2.0.pdf], %w[appendix appendix_v2.0.pdf] ])
    doc = got["documents"].find { _1["file_name"] == "protocol_v2.0.pdf" }
    expect(doc).to include("version" => "2.0", "content_type" => "application/pdf", "bytes" => pdf.bytesize, "date" => "2026-11-01",
                           "sha256" => Digest::SHA256.hexdigest(pdf))
    expect(doc["download_url"]).to match(%r{\Ahttps://www\.example\.com/protocol_files/[A-Za-z0-9_-]{43}\z})
    expect(Time.zone.parse(doc["expires_at"])).to be_within(5.seconds).of(5.minutes.from_now)
    expect(got["versions"].map { _1.values_at("version", "kinds") }).to eq([ [ "2.0", %w[protocol appendix] ], [ "1.0", %w[protocol] ] ])
    expect(downloads).to be_empty # URL を返しただけでは記録しない

    fetch(doc["download_url"])
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(pdf)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Content-Disposition"]).to include("attachment", "protocol_v2.0.pdf")
    expect(response.headers["X-Content-SHA256"]).to eq(Digest::SHA256.hexdigest(pdf))
    expect(downloads.size).to eq(1)
    expect(downloads.first).to have_attributes(actor_id: dm.id, channel: "mcp", tool: "protocol_get")
    expect(downloads.first.filters).to include("protocol_version" => "2.0", "kind" => "protocol")
    expect(downloads.first.returned).to include("file_name" => "protocol_v2.0.pdf", "sha256" => Digest::SHA256.hexdigest(pdf))

    fetch(doc["download_url"]) # 2 回目
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "message")).to include("protocol_get")
    expect(downloads.size).to eq(1)
    # 監査証跡には残さない（原本は変わらないため。ユーザーの決定）
    expect(audit_events(study.id).map(&:action)).not_to include(a_string_matching(/download/))
  end

  # 5 分の期限は DB の時刻（clock_timestamp()）で確かめるため、DDL のテスト（09_mcp_test.sql）で確かめる
  it "取り出す前に原本を取り下げたりロールを外したりすると取り出せない。知らない URL も 404", urs: "URS-PRT-007" do
    upload
    upload(name: "protocol_v2.0.docx", bytes: docx)

    pdf_doc = read_scope(study) { ProtocolDocument.find_by(study_id: study.id, content_type: "application/pdf") }
    url = protocol_get["structuredContent"]["documents"].find { _1["file_name"].end_with?(".pdf") }["download_url"]
    expect(ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: pdf_doc, reason: "誤った版を登録した")).to be_success
    fetch(url)
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "message")).to include("使用可")

    url = protocol_get["structuredContent"]["documents"].first["download_url"]
    assignment = setup_scope([ study.id ]) { RoleAssignment.find_by!(user_id: dm.id, study_id: study.id) }
    revoke!(assignment)
    fetch(url)
    expect(response).to have_http_status(:not_found)
    expect(downloads).to be_empty
    expect(get("/protocol_files/#{'A' * 43}")).to eq(404)
    expect(response.parsed_body.dig("error", "message")).to include("protocol_get")
  end

  it "原本がなければ NOT_FOUND、知らない版も NOT_FOUND。検査待ちの原本は返さない", urs: "URS-PRT-007" do
    expect(protocol_get.dig("structuredContent", "error", "code")).to eq("NOT_FOUND")
    upload
    expect(error_code(protocol_get(version: "9.9"))).to eq("NOT_FOUND")
    expect(protocol_get(version: "2.0").dig("structuredContent", "documents").size).to eq(1)
    allow(Rails.configuration.x).to receive(:malware_scan).and_return(:off) # 検査の結果が来ない（本番の GuardDuty の前）
    upload(version: "2.1", name: "protocol_v2.1.pdf", bytes: "%PDF-1.7 v2.1".b)
    got = protocol_get["structuredContent"]
    expect(got["version"]).to eq("2.0")
    expect(got["versions"].map { _1["version"] }).to eq(%w[2.0])
    expect(error_code(protocol_get(version: "2.1"))).to eq("NOT_FOUND")
  end

  it "本番でも使える（公開パッケージで受け取った原本。権限は画面の取り出しと同じ study.read）", urs: "URS-PRT-007" do
    upload
    with_edc_env("production") do
      url = protocol_get.dig("structuredContent", "documents", 0, "download_url")
      fetch(url)
      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(pdf)
    end
  end

  it "URL を作れるのは MCP の経路だけ（DB の protocol_download_issue が画面の文脈を断る）", urs: "URS-PRT-007" do
    doc = upload
    expect do
      Db::Scope.write(web_ctx(dm), studies: [ study.id ]) do
        ApplicationRecord.lease_connection.select_value("SELECT protocol_download_issue($1, decode($2, 'hex'))", "spec",
                                                        [ doc.id, Digest::SHA256.hexdigest("x") ])
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /PROTOCOL_DOWNLOAD_CHANNEL/)
  end
end
