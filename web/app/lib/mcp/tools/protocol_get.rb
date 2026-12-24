# frozen_string_literal: true

require "digest"
require "securerandom"

module Mcp
  module Tools
    # 登録済みのプロトコル原本（DS-03 9 章。2026-12-14）。使用可（検査済み・取り下げなし）の原本の版・種類・SHA-256 と、原本ごとに
    # 5 分・1 回かぎりの URL（/protocol_files/<トークン>。取り出しでアクセスログに残る）を返す。版を省くと、いちばん新しく登録した
    # 本文の版。UAT と本番（本番は公開パッケージで受け取った原本）・画面の取り出しと同じ study.read（tools.yaml）
    module ProtocolGet
      KIND_ORDER = { "protocol" => 0, "appendix" => 1 }.freeze
      ISSUE_SQL = "SELECT protocol_download_issue($1, decode($2, 'hex'))"

      module_function

      def call(call)
        docs = Tools.read(call) do
          ProtocolDocument.current.where(study_id: call.study.id, scan_status: "clean").order(uploaded_at: :desc, id: :desc).to_a
        end
        raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.protocol_none", study: call.study.oid)) if docs.empty?

        version = call.args["version"] || (docs.find { _1.doc_kind == "protocol" } || docs.first).protocol_version
        chosen = docs.select { _1.protocol_version == version }.sort_by { [ KIND_ORDER.fetch(_1.doc_kind), _1.file_name, _1.id ] }
        raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.protocol_version_not_found", version:)) if chosen.empty?

        documents = issue(call, chosen)
        body = { "study" => call.study.oid, "version" => version, "documents" => documents, "versions" => versions(docs) }
        [ body, I18n.t("mcp.tools.protocol_get", version:, count: documents.size) ]
      end

      # 原本ごとにトークンを作り、DB には SHA-256 だけを入れる（protocol_download_issue が経路・環境・権限・原本の状態を確かめる）
      def issue(call, docs)
        Db::Scope.write(call.ctx, studies: [ call.study.id ]) do
          conn = ApplicationRecord.lease_connection
          docs.map do |d|
            token = SecureRandom.urlsafe_base64(32)
            expires_at = conn.select_value(ISSUE_SQL, "ProtocolGet", [ d.id, Digest::SHA256.hexdigest(token) ])
            { "id" => d.id, "version" => d.protocol_version, "kind" => d.doc_kind, "date" => d.document_date&.iso8601,
              "file_name" => d.file_name, "content_type" => d.content_type, "bytes" => d.byte_size, "sha256" => d.sha256_hex,
              "uploaded_at" => d.uploaded_at.utc.iso8601, "download_url" => "#{Settings.base_url}/protocol_files/#{token}",
              "expires_at" => Time.zone.parse(expires_at.to_s).utc.iso8601 }.compact
          end
        end
      end

      # 登録済みの版の一覧（新しく登録した順）。URL は付けない
      def versions(docs)
        docs.group_by(&:protocol_version).map do |v, ds|
          { "version" => v, "kinds" => ds.map(&:doc_kind).uniq.sort_by { KIND_ORDER.fetch(_1) },
            "uploaded_at" => ds.map(&:uploaded_at).max.utc.iso8601 }
        end
      end
    end
  end
end
