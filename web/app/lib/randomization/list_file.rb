# frozen_string_literal: true

module Randomization
  # 割付表のファイル（DS-09 7 章。ユーザーの決定 19: CSV と Excel）。列は stratum（層の名前）・seq（層の中の順番）・arm（群のコード）・
  # rand_no（割付番号。任意）。ここでは形式（見出し・順番が整数）だけを確かめ、群・層・水準・重なり・割付番号の決まりは
  # DB の rand_list_upload が確かめる（確認の画面では取り消すトランザクションで同じ関数を呼ぶ）。ファイルは保存しない
  #
  #   result = Randomization::ListFile.read(file_name:, bytes:)
  #   result.rows（[{ "stratum", "seq", "arm", "rand_no"? }]）・result.errors・result.sha256_hex
  class ListFile < TabularFile
    COLUMNS = %w[stratum seq arm rand_no].freeze
    REQUIRED = %w[stratum seq arm].freeze
    MAX_ROWS = 20_000

    private

    def columns = COLUMNS
    def text_columns = %w[stratum arm rand_no]
    def integer_columns = %w[seq]
    def max_rows = MAX_ROWS
    def message_scope = "randomization.lists.import"

    def header_ok?(header)
      ok = super
      missing = REQUIRED - header
      error("header", t(:required_columns, columns: missing.join(", "))) if missing.any?
      ok && missing.empty?
    end

    def to_rows(records)
      return [] unless check_row_count!(records)

      records.filter_map do |line, values|
        v = values.transform_values { _1.to_s.strip.presence }.compact
        seq = v["seq"].to_s
        unless seq.match?(/\A[1-9][0-9]{0,8}\z/)
          error(t(:line_path, line:), t(:seq_format))
          next
        end
        { "stratum" => v["stratum"], "seq" => seq.to_i, "arm" => v["arm"], "rand_no" => v["rand_no"] }.compact
      end
    end
  end
end
