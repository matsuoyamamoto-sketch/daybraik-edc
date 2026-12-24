# frozen_string_literal: true

require "digest"

module ProtocolDocuments
  # 公開パッケージのプロトコルの原本を本番に登録する（DS-03 9 章・DS-11 6 章。2026-12-14）。Release::ImportPackage が
  # release_import と同じトランザクション（システムの処理の Db::Scope）の中で呼ぶ。原本は manifest の protocol_document.documents
  # （署名済み）と、パッケージの protocol/<SHA-256> の中身（Release::Package が名前と中身の SHA-256 を照らす）で受け取る。
  #
  # - 同じ版・形式の使用中の原本が同じ SHA-256 なら何もしない（前の公開で受け取った）。違えば取り下げてから登録する
  #   （UAT で取り下げて登録し直した原本。理由に パッケージ番号）。
  # - 登録は検査待ち。開発・テストはコミットの後に検査済みにする（Release::ImportPackage。Upload と同じ）。本番は GuardDuty。
  # - 監査証跡 protocol_document.receive（取り下げは protocol_document.withdraw）。Audit.flush! は呼ぶ側の Db::Scope で行う。
  #
  #   ProtocolDocuments::Receive.register(study_id:, manifest:, protocols:)   # => 登録した ProtocolDocument の配列
  #   # manifest の形・ファイルが合わなければ Release::Package::Invalid
  module Receive
    module_function

    def register(study_id:, manifest:, protocols:)
      pd = manifest["protocol_document"].is_a?(Hash) ? manifest["protocol_document"] : {}
      version = pd["version"].to_s
      docs = Array(pd["documents"])
      check!(version, docs, protocols)
      package = manifest["package"].to_s
      docs.filter_map { register_one(study_id, version, _1, protocols.fetch(_1["sha256"]), package) }
    end

    def check!(version, docs, protocols)
      invalid = ->(why) { raise Release::Package::Invalid, I18n.t("release.import.protocol_invalid", reason: why) }
      invalid.call("version") if docs.any? && !Upload::VERSION_FORMAT.match?(version)
      docs.each do |d|
        invalid.call("document") unless d.is_a?(Hash) && d["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/) &&
                                        ProtocolDocument::TYPES.value?(d["content_type"]) && d["file_name"].is_a?(String) &&
                                        d["file_name"].length.between?(1, 255) && valid_date?(d["document_date"])
        invalid.call("missing #{d['sha256']}") unless protocols.key?(d["sha256"])
      end
      extra = protocols.keys - docs.map { _1["sha256"] }
      invalid.call("extra #{extra.join(',')}") if extra.any?
      invalid.call("duplicate") if docs.map { _1["content_type"] }.uniq.size != docs.size
    end

    def valid_date?(value)
      value.nil? || (value.is_a?(String) && Date.iso8601(value) && true)
    rescue Date::Error
      false
    end

    def register_one(study_id, version, d, bytes, package)
      current = ProtocolDocument.current.find_by(study_id:, doc_kind: "protocol", protocol_version: version, content_type: d["content_type"])
      return nil if current&.sha256_hex == d["sha256"]

      withdraw(current, package) if current
      key = FileStore.put("protocol_documents/#{study_id}", bytes)
      doc = ProtocolDocument.create!(study_id:, doc_kind: "protocol", protocol_version: version, document_date: d["document_date"],
                                     file_name: d["file_name"], content_type: d["content_type"], byte_size: bytes.bytesize,
                                     sha256: Digest::SHA256.digest(bytes), storage_key: key).reload
      Audit.record(action: "protocol_document.receive", study: study_id, target: doc, target_ref: "protocol/#{version}", reason: package,
                   new_value: { package:, doc_kind: "protocol", protocol_version: version, file_name: doc.file_name, content_type: doc.content_type,
                                byte_size: doc.byte_size, sha256: doc.sha256_hex, document_date: doc.document_date&.iso8601 })
      doc
    end

    def withdraw(doc, package)
      reason = I18n.t("release.import.protocol_replaced", package:)
      doc.update!(withdrawn_at: Time.current, withdraw_reason: reason) # 取り下げた人・日時は DB のトリガが入れる
      Audit.record(action: "protocol_document.withdraw", study: doc.study_id, target: doc, target_ref: "protocol/#{doc.protocol_version}",
                   old_value: { withdrawn: false }, new_value: { withdrawn: true, file_name: doc.file_name, sha256: doc.sha256_hex }, reason:)
    end
  end
end
