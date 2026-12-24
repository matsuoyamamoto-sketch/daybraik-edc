# frozen_string_literal: true

module Institutions
  # 医療機関の辞書の取り込み（DS-04 21.2。管理者権限 institution.manage、画面だけ）。CSV を読み（Institutions::CsvFile）、
  # 入れ替え待ち（staged）の取り込みの記録と辞書の行を作る。今の辞書はまだ変えない（入れ替えは Institutions::Apply）
  #
  #   Institutions::Stage.call(ctx, file_name: "institutions.csv", bytes: "...")
  #   # => Result(value: InstitutionImport) / 誤りのあるファイルは INVALID_INPUT（details[:errors] に行番号と文）
  class Stage < ApplicationService
    COPY_SQL = "COPY institutions (import_id, code, name_ja, name_en, name_kana, kind, prefecture_code, postal_code, address, " \
               "search_text) FROM STDIN"

    def initialize(ctx, file_name:, bytes:)
      super(ctx)
      @file_name = File.basename(file_name.to_s).strip.first(255)
      @bytes = bytes.to_s.b
    end

    private

    def target_study_ids = []
    def authorize! = Access::Policy.authorize!(ctx, "institution.manage")

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("institutions.admin.no_file")) if @file_name.empty? || @bytes.empty?

      @read = CsvFile.read(@bytes)
      return if @read.errors.empty?

      raise ServiceError.new(:INVALID_INPUT, I18n.t("institutions.admin.file_errors"), { errors: @read.errors })
    end

    # 入れ替え待ちは 1 つだけ（DB の一意の索引 institution_imports_one_staged が断る）
    def perform
      record = InstitutionImport.create!(file_name: @file_name, file_sha256: Digest::SHA256.digest(@bytes), row_count: @read.rows.size,
                                         hospital_count: @read.hospital_count, name_en_count: @read.name_en_count,
                                         code_as_of: @read.code_as_of, name_en_as_of: @read.name_en_as_of).reload # 取り込んだ人・日時は DB が入れる
      copy_rows(record.id)
      Audit.record(action: "institution_import.stage", study: :global, target: record, target_ref: record.file_name,
                   new_value: { file_name: record.file_name, file_sha256: record.file_sha256_hex, row_count: record.row_count,
                                hospital_count: record.hospital_count, name_en_count: record.name_en_count,
                                code_as_of: record.code_as_of.iso8601, name_en_as_of: record.name_en_as_of&.iso8601 })
      record
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("institutions.admin.staged_exists"))
    end

    # 約 10 万行を 1 回の COPY で入れる（DB のトリガは文ごとに確かめる）。DB の誤りは ActiveRecord の誤りにして
    # ApplicationService の変換（Db::Errors）に渡す
    def copy_rows(import_id)
      raw = ApplicationRecord.lease_connection.raw_connection
      raw.copy_data(COPY_SQL, PG::TextEncoder::CopyRow.new) do
        @read.rows.each do |r|
          raw.put_copy_data([ import_id, r.code, r.name_ja, r.name_en, r.name_kana, r.kind, r.prefecture_code, r.postal_code, r.address,
                              r.search_text ])
        end
      end
    rescue PG::Error => e
      raise ActiveRecord::StatementInvalid, e.message
    end
  end
end
