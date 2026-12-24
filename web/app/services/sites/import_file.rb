# frozen_string_literal: true

module Sites
  # 画面の一括取り込みのファイル（DS-04 6.4）。CSV（UTF-8・CP932）と xlsx を読み、MCP の site_plan の rows の形にする。
  # ファイルは保存しない（plan と監査証跡にファイル名と SHA-256 を残す）。値の検査（形式・照合）は BulkPlan が行う。
  # 読み取りは TabularFile（2026-12-09 に割付表の取り込みと共通にした）
  #
  #   result = Sites::ImportFile.read(file_name:, bytes:)
  #   result.rows（site_plan の rows）・result.errors（Message）・result.file_name・result.sha256_hex・result.format（csv / xlsx）
  class ImportFile < TabularFile
    MAX_ROWS = BulkPlan::MAX_ROWS
    COLUMNS = (%w[site institution_code name_ja name_en status] + StudySite::CHECKS + %w[timezone]).freeze
    TEXT_COLUMNS = %w[site institution_code].freeze # 文字列のセルだけ（01 が 1 になるのを防ぐ）
    # 画面の取り込みでは状態の日本語の表示名も受け付ける（DS-04 6.2）
    STATUS_LABELS = { "準備中" => "pending", "登録中" => "enrolling", "登録終了" => "enrollment_closed", "終了" => "closed",
                      "中止" => "cancelled" }.freeze
    # 確認の印（DS-04 6.2）: TRUE・FALSE（大文字・小文字を問わない。Excel の TRUE・FALSE のセルも）と 済・未。
    # ほかの値はそのまま渡し、BulkPlan が形式のエラーにする
    CHECK_VALUES = { "true" => true, "false" => false, "済" => true, "未" => false }.freeze

    private

    def columns = COLUMNS
    def text_columns = TEXT_COLUMNS
    def boolean_columns = StudySite::CHECKS
    def preferred_sheet = "sites"
    def max_rows = MAX_ROWS
    def message_scope = "sites.import"

    # 列名 => 値の行を site_plan の rows の形に。先頭の ' （書き出しの数式注入の対策の印）は取り除く
    def to_rows(records)
      return [] unless check_row_count!(records)

      records.map do |_, values|
        v = values.transform_values { _1.to_s.strip.sub(/\A'(?=[=+\-@])/, "").presence }.compact
        row = { "site" => v["site"], "institution_code" => v["institution_code"],
                "status" => v["status"] && (STATUS_LABELS[v["status"]] || v["status"]), "timezone" => v["timezone"] }
        StudySite::CHECKS.each { |k| row[k] = CHECK_VALUES.fetch(v[k].downcase, v[k]) if v[k] }
        name = { "ja" => v["name_ja"], "en" => v["name_en"] }.compact
        row["name"] = name if name.any?
        row.compact
      end
    end
  end
end
