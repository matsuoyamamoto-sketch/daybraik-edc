# frozen_string_literal: true

require "fileutils"

module Archives
  # アーカイブの data/（DS-13 7.1 の 3・7.2）。DS-12 のデータの出力と同じ形（csv/wide・csv/meta・SAS の読込プログラム・README_ja.txt）を、
  # データの出力の書き出し部品（Exports::Package・DataFiles・SasProgram）で書く。行は同じ問い合わせの DB の関数（archive_data_subject_rows・
  # archive_data_item_rows・archive_data_key_open_rows）から、作成のトランザクション（REPEATABLE READ）で読む。
  # 2026-12-18 のユーザーの選択: すべて入れる（すべての施設・入力中の値（FORMSTAT 付き）・identifiable の値）、群はキーオープンの後だけ
  # （データの出力と同じ）、ラベルは日本語だけ、文字コードは UTF-8
  #
  #   DataPackage.new(conn, archive:, study_oid:, version_id:, snapshot:).write_data(dir)   # => [{ path:, rows:, bytes:, sha256: }]（path は dir の中）
  class DataPackage < Exports::Package
    ARCHIVE_SUBJECTS_SQL = "SELECT * FROM archive_data_subject_rows($1)"
    ARCHIVE_ITEMS_SQL = "SELECT * FROM archive_data_item_rows($1, $2)"
    ARCHIVE_KEY_OPEN_ROWS_SQL = <<~SQL.squish
      SELECT site_code, subject_no, allocation_no, arm, array_to_json(levels)::text AS levels, rand_id, stage
        FROM archive_data_key_open_rows($1)
    SQL
    KEY_OPEN_ID_SQL = "SELECT id FROM key_opens WHERE study_id = $1 AND status = 'approved' ORDER BY id DESC LIMIT 1"
    OPTIONS = { "label_lang" => "ja", "encoding" => "utf8", "include_in_progress" => true }.freeze
    FORMATS = %w[csv sas].freeze
    TZ = "Asia/Tokyo"

    attr_reader :warnings

    # 親の初期化（出力の依頼の行を読む）は使わず、依頼の行と同じ形の値を組み立てる
    # rubocop:disable Lint/MissingSuper
    def initialize(conn, archive:, study_oid:, version_id:, snapshot:)
      @conn = conn
      @archive_id = archive["id"]
      study_id = archive["study_id"]
      @job = { "id" => nil, "study_id" => study_id, "number" => archive["number"], "kind" => "data", "formats" => FORMATS.to_json,
               "options" => OPTIONS.to_json, "include_identifiable" => true, "unblinded" => false, "study_version_id" => version_id,
               "object_prefix" => archive["object_prefix"], "key_open_id" => conn.select_value(KEY_OPEN_ID_SQL, "Archives", [ study_id ]),
               "snapshot_iso" => snapshot, "snapshot_stamp" => nil, "sites" => nil, "study_oid" => study_oid }
      @version = nil
      @requester = nil
      @options = OPTIONS.dup
      @encoding = OPTIONS["encoding"]
      @lang = OPTIONS["label_lang"]
      @tz = TZ
      @warnings = []
    end
    # rubocop:enable Lint/MissingSuper

    def write_data(dir)
      dir = Pathname(dir)
      FileUtils.mkdir_p(dir)
      files, warnings, writer = data_files(dir)
      @sas_path = Exports::SasProgram.file_name(@job["study_oid"])
      sas = Exports::SasProgram.new(layout: writer.layout, codelists: writer.codelists, study_oid: @job["study_oid"], folder: "data",
                                    number: @job["number"], snapshot: @job["snapshot_iso"], version: version_label, encoding: @encoding,
                                    lang: @lang, meta: true)
      files += sas.write(dir)
      files << write_readme(dir)
      @warnings = warnings + sas.warnings
      files
    end

    def key_open? = @job["key_open_id"].present?

    private

    def subject_rows = @conn.select_all(ARCHIVE_SUBJECTS_SQL, "Archives", [ @archive_id ]).to_a
    def item_rows(form_oid) = Db::Cursor.new(@conn, ARCHIVE_ITEMS_SQL, "Archives", [ @archive_id, form_oid ])
    def key_open_rows = @conn.select_all(ARCHIVE_KEY_OPEN_ROWS_SQL, "Archives", [ @archive_id ]).to_a
  end
end
