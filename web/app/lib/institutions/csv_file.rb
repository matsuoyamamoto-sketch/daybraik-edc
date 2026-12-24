# frozen_string_literal: true

require "csv"

module Institutions
  # 医療機関の辞書の CSV（tools/institutions/make_institutions.py が作る形。DS-04 21.2）を読む。
  # 1 行目は列名（COLUMNS のとおりの順）、文字コードは UTF-8（BOM はあってもよい）。基準日はすべての行で同じ。
  # 誤りは行番号を付けて最初の 20 件まで返す（誤りが 1 つでもあれば取り込まない）
  #
  #   read = Institutions::CsvFile.read(bytes)
  #   read.errors   # => [{ line: 3, message: "…" }]
  #   read.rows     # => [Institutions::CsvFile::Row, …]（医療機関コードの順）
  class CsvFile
    COLUMNS = %w[institution_code name_ja name_en name_kana kind prefecture_code postal_code address code_as_of name_en_as_of].freeze
    KINDS = %w[hospital clinic].freeze
    MAX_BYTES = 50.megabytes
    MAX_ROWS = 200_000
    MAX_ERRORS = 20

    Row = Data.define(:code, :name_ja, :name_en, :name_kana, :kind, :prefecture_code, :postal_code, :address) do
      def search_text = SearchText.build(code:, name_ja:, name_en:, name_kana:, prefecture_code:, address:)
    end
    Result = Data.define(:rows, :errors, :code_as_of, :name_en_as_of) do
      def hospital_count = rows.count { _1.kind == "hospital" }
      def name_en_count = rows.count(&:name_en)
    end

    def self.read(bytes) = new(bytes).read

    def initialize(bytes)
      @bytes = bytes.to_s.b
      @errors = []
      @rows = []
      @dates = { "code_as_of" => Set.new, "name_en_as_of" => Set.new }
    end

    def read
      text = decode
      parse(text) if text
      finish
    end

    private

    def decode
      return error(0, :too_large, max: MAX_BYTES / 1.megabyte) if @bytes.bytesize > MAX_BYTES

      text = @bytes.sub(/\A\xEF\xBB\xBF/n, "").force_encoding(Encoding::UTF_8)
      return error(0, :not_utf8) unless text.valid_encoding?

      text
    end

    def parse(text)
      seen = {}
      CSV.parse(text, headers: false, liberal_parsing: false).each_with_index do |cells, i|
        line = i + 1
        next check_header(cells) if line == 1
        break error(line, :too_many_rows, max: MAX_ROWS) if @rows.size >= MAX_ROWS
        next if cells.all?(&:blank?)

        row = row_of(cells, line) or next
        if (first = seen[row.code])
          next error(line, :duplicate_code, code: row.code, first:)
        end
        seen[row.code] = line
        @rows << row
      end
    rescue CSV::MalformedCSVError => e
      error(e.line_number.to_i, :malformed)
    end

    def check_header(cells)
      error(1, :header, columns: COLUMNS.join(",")) unless cells.map { _1.to_s.strip } == COLUMNS
    end

    def row_of(cells, line)
      return error(line, :column_count, count: cells.size, expected: COLUMNS.size) unless cells.size == COLUMNS.size

      v = COLUMNS.zip(cells.map { _1.to_s.strip }).to_h
      before = @errors.size
      check(line, v)
      dates(line, v)
      return if @errors.size > before

      Row.new(code: v["institution_code"], name_ja: v["name_ja"], name_en: v["name_en"].presence, name_kana: v["name_kana"].presence,
              kind: v["kind"], prefecture_code: v["prefecture_code"].to_i, postal_code: v["postal_code"].presence, address: v["address"])
    end

    def check(line, v)
      pref = v["prefecture_code"]
      error(line, :prefecture, value: pref) unless pref.match?(/\A[0-9]{2}\z/) && pref.to_i.between?(1, 47)
      unless v["institution_code"].match?(/\A[0-9]{2}1[0-9]{7}\z/) && v["institution_code"][0, 2] == pref
        error(line, :code, value: v["institution_code"])
      end
      error(line, :name_ja) unless v["name_ja"].length.between?(1, 200)
      %w[name_en name_kana].each { |k| error(line, :too_long, column: k, max: 200) if v[k].length > 200 }
      error(line, :too_long, column: "address", max: 400) if v["address"].length > 400
      error(line, :kind, value: v["kind"]) unless KINDS.include?(v["kind"])
      error(line, :postal_code, value: v["postal_code"]) unless v["postal_code"].empty? || v["postal_code"].match?(/\A[0-9]{7}\z/)
    end

    def dates(line, v)
      @dates.each_key do |k|
        next if v[k].empty? && k == "name_en_as_of"

        date = Date.strptime(v[k], "%Y-%m-%d") if v[k].match?(/\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/)
        date ? @dates[k] << date : error(line, :date, column: k, value: v[k])
      rescue Date::Error
        error(line, :date, column: k, value: v[k])
      end
      error(line, :name_en_as_of_required) if v["name_en_as_of"].empty? && (v["name_en"].present? || v["name_kana"].present?)
    end

    def finish
      if @errors.empty?
        error(0, :no_rows) if @rows.empty?
        @dates.each { |k, set| error(0, :mixed_dates, column: k, dates: ListText.join(set.sort.map(&:iso8601))) if set.size > 1 }
      end
      return Result.new(rows: [], errors: @errors, code_as_of: nil, name_en_as_of: nil) if @errors.any?

      Result.new(rows: @rows.sort_by(&:code), errors: [], code_as_of: @dates["code_as_of"].first, name_en_as_of: @dates["name_en_as_of"].first)
    end

    def error(line, key, **args)
      @errors << { line:, message: I18n.t("institutions.file.#{key}", **args) } if @errors.size < MAX_ERRORS
      nil
    end
  end
end
