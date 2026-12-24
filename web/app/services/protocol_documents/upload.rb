# frozen_string_literal: true

require "digest"

module ProtocolDocuments
  # プロトコル原本の登録（DS-03 9 章、URS-PRT-001）
  #
  #   ProtocolDocuments::Upload.call(ctx, study:, doc_kind:, protocol_version:, document_date: nil, file_name:, bytes:)
  #   # => Result(value: ProtocolDocument)
  #
  # - 権限: 試験の spec.define。Word（.docx）又は PDF、100 MB まで。
  # - 拡張子と中身の形式が合うこと（PDF は %PDF- で始まる。docx は ZIP で [Content_Types].xml と word/document.xml を含む）。
  # - ファイルは FileStore に置き、DB には名前・形式・大きさ・SHA-256・保存場所だけを記録する。状態は検査待ち（pending）。
  #   マルウェアの検査は本番では GuardDuty（AWS の構成）。開発・テストは config.x.malware_scan = :stub で、
  #   コミットの後に検査済み（clean）にする（ProtocolDocuments::Scan）。
  class Upload < ApplicationService
    VERSION_FORMAT = /\A[0-9A-Za-z][0-9A-Za-z._-]{0,19}\z/

    def initialize(ctx, study:, doc_kind:, protocol_version:, file_name:, bytes:, document_date: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @kind = doc_kind.to_s
      @version = protocol_version.to_s.strip
      @date = document_date.presence
      @file_name = File.basename(file_name.to_s).strip
      @bytes = bytes.to_s.b
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "spec.define", study: @study_id)

    def validate!
      fail_input(:kind_invalid) unless ProtocolDocument::KINDS.include?(@kind)
      fail_input(:version_format) unless VERSION_FORMAT.match?(@version)
      fail_input(:name_invalid) if @file_name.empty? || @file_name.length > 255
      @content_type = ProtocolDocument::TYPES[File.extname(@file_name).downcase] or fail_input(:type_invalid)
      fail_input(:empty) if @bytes.empty?
      fail_input(:too_large) if @bytes.bytesize > ProtocolDocument::MAX_BYTES
      fail_input(:content_mismatch) unless content_matches?
      @date &&= Date.iso8601(@date.to_s)
    rescue Date::Error
      fail_input(:date_invalid)
    end

    def fail_input(key) = raise(ServiceError.new(:INVALID_INPUT, I18n.t("protocol_documents.upload.#{key}")))

    def content_matches?
      return @bytes.start_with?("%PDF-") if @content_type == "application/pdf"

      @bytes.start_with?("PK\x03\x04".b) && @bytes.include?("[Content_Types].xml".b) && @bytes.include?("word/document.xml".b)
    end

    def perform
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("protocol_documents.upload.study_closed")) if study.closed?

      sha = Digest::SHA256.digest(@bytes)
      key = FileStore.put("protocol_documents/#{study.id}", @bytes)
      doc = ApplicationRecord.transaction(requires_new: true) do
        ProtocolDocument.create!(study_id: study.id, doc_kind: @kind, protocol_version: @version, document_date: @date,
                                 file_name: @file_name, content_type: @content_type, byte_size: @bytes.bytesize,
                                 sha256: sha, storage_key: key).reload # 登録者・日時は DB のトリガが入れる
      end
      Audit.record(action: "protocol_document.upload", study:, target: doc, target_ref: "#{study.oid}/#{@kind}/#{@version}",
                   new_value: { doc_kind: @kind, protocol_version: @version, document_date: @date&.iso8601, file_name: @file_name,
                                content_type: @content_type, byte_size: @bytes.bytesize, sha256: sha.unpack1("H*") })
      doc
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("protocol_documents.upload.duplicate"))
    end

    def after_commit(doc)
      return unless Rails.configuration.x.malware_scan == :stub

      Scan.call(RequestContext.system(request_id: ctx.request_id, channel: ctx.channel), document: doc, study: @study_id,
                                                                                        verdict: "clean")
    end
  end
end
