# frozen_string_literal: true

require "rails_helper"

# プロトコル原本の登録・検査結果・取り下げ（DS-03 9 章）
RSpec.describe "プロトコル原本" do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:pdf) { "%PDF-1.7\n架空のプロトコル\n%%EOF\n".b }
  let(:docx) { "PK\x03\x04".b + "[Content_Types].xml word/document.xml".b }

  def upload(who: dm, kind: "protocol", version: "1.0", name: "protocol_v1.0.pdf", bytes: pdf, date: "2026-11-01")
    ProtocolDocuments::Upload.call(web_ctx(who), study:, doc_kind: kind, protocol_version: version, file_name: name,
                                                 bytes:, document_date: date)
  end

  def reload(doc) = read_scope(study) { ProtocolDocument.find(doc.id) }

  it "原本を保存し、ハッシュと保存場所を記録する。検査（開発ではスタブ）が済むと使える", urs: %w[URS-PRT-001 URS-AUD-001] do
    result = upload
    expect(result).to be_success
    doc = reload(result.value)
    expect(doc).to have_attributes(doc_kind: "protocol", protocol_version: "1.0", content_type: "application/pdf",
                                   byte_size: pdf.bytesize, sha256: Digest::SHA256.digest(pdf), uploaded_by: dm.id,
                                   document_date: Date.new(2026, 11, 1), scan_status: "clean")
    expect(doc).to be_usable
    expect(FileStore.read(doc.storage_key)).to eq(pdf)
    expect(audit_events(study.id).map(&:action)).to eq(%w[protocol_document.upload protocol_document.scan])
    expect(audit_events(study.id).last).to have_attributes(actor_id: User::SYSTEM_ID)
  end

  it "Word（docx）も登録できる。版ごとに別の行" do
    expect(upload(version: "2.0", name: "p.docx", bytes: docx)).to be_success
    expect(upload(kind: "appendix", version: "2.0", name: "別紙.pdf")).to be_success
  end

  it "形式・拡張子・中身の不一致・版の形・日付は INVALID_INPUT" do
    expect(upload(name: "p.exe").code).to eq(:INVALID_INPUT)
    expect(upload(name: "p.docx").code).to eq(:INVALID_INPUT) # 中身は PDF
    expect(upload(bytes: "".b).code).to eq(:INVALID_INPUT)
    expect(upload(version: "第1版").code).to eq(:INVALID_INPUT)
    expect(upload(kind: "memo").code).to eq(:INVALID_INPUT)
    expect(upload(date: "2026-13-01").code).to eq(:INVALID_INPUT)
  end

  it "同じ種類・版は二重に登録できない。取り下げた後なら登録し直せる" do
    first = upload.value
    expect(upload.code).to eq(:STATE_CONFLICT)
    withdraw = ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: first, reason: "誤った版を登録した")
    expect(withdraw).to be_success
    expect(reload(first)).to have_attributes(withdrawn_by: dm.id, withdraw_reason: "誤った版を登録した")
    expect(reload(first)).not_to be_usable
    expect(upload).to be_success
  end

  it "取り下げは理由が必須で、2 回はできない" do
    doc = upload.value
    expect(ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: doc, reason: "").code).to eq(:REASON_REQUIRED)
    expect(ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: doc, reason: "短い").code).to eq(:INVALID_INPUT)
    expect(ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: doc, reason: "取り下げの理由")).to be_success
    expect(ProtocolDocuments::Withdraw.call(web_ctx(dm), study:, document: doc, reason: "取り下げの理由").code).to eq(:STATE_CONFLICT)
  end

  it "spec.define がなければ登録できない。検査結果はシステムだけが記録でき、2 回目は DB が拒む" do
    expect(upload(who: reviewer!(study)).code).to eq(:PERMISSION_DENIED)
    doc = upload.value
    expect(ProtocolDocuments::Scan.call(web_ctx(dm), document: doc, study:, verdict: "infected").code).to eq(:PERMISSION_DENIED)
    expect(ProtocolDocuments::Scan.call(RequestContext.system, document: doc, study:, verdict: "infected")).not_to be_success
    expect(reload(doc).scan_status).to eq("clean")
  end
end
