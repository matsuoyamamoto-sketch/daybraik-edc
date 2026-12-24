# frozen_string_literal: true

require "csv"
require "digest"
require "roo"
require "stringio"

# 画面から受け付ける表のファイル（CSV（UTF-8・CP932）と xlsx）の読み取りの共通（施設の一括取り込み DS-04 6.4、割付表 DS-09 7 章）。
# 2026-12-09 に Sites::ImportFile から切り出した。ファイルは保存しない（呼び出し側がファイル名と SHA-256 を残す）
#
#   result = Sites::ImportFile.read(file_name:, bytes:)
#   result.rows・result.errors（Message）・result.file_name・result.sha256_hex・result.format（csv / xlsx）
#
# 子クラスが決めること: columns（見出しに書ける列）・header_ok?（必須の列）・to_rows（列名 => 文字列の行を結果の形に）・
# 文言の名前空間（message_scope）。必要なら text_columns（文字列のセルだけ）・boolean_columns（TRUE・FALSE のセルも
# 受け付け、文字列の TRUE・FALSE にする）・integer_columns（整数の数のセルも受け付ける）・preferred_sheet・max_rows
class TabularFile
  MAX_BYTES = 2 * 1024 * 1024
  XLSX_MAX_EXPANDED = 20 * 1024 * 1024
  XLSX_MAX_ENTRIES = 100
  FORMULA = :formula # 計算結果を持たない数式のセル（roo が空のセルにするもの）の印
  BOM = "\xEF\xBB\xBF".b

  Message = StudyBuild::Plan::Message
  Result = Data.define(:rows, :errors, :file_name, :sha256_hex, :format)

  def self.read(file_name:, bytes:) = new(file_name, bytes).read

  def initialize(file_name, bytes)
    @file_name = File.basename(file_name.to_s.dup.force_encoding(Encoding::UTF_8).scrub).unicode_normalize(:nfc)[0, 255]
    @bytes = bytes.to_s.b
    @errors = []
  end

  def read
    rows = []
    format = File.extname(@file_name).downcase.delete_prefix(".")
    if @bytes.bytesize > MAX_BYTES
      error("file", t(:too_large, max: "2 MB"))
    elsif @bytes.empty?
      error("file", t(:empty))
    else
      case format
      when "csv" then rows = read_csv
      when "xlsx" then rows = read_xlsx
      else error("file", t(:extension))
      end
    end
    rows = [] if @errors.any?
    Result.new(rows:, errors: @errors, file_name: @file_name, sha256_hex: Digest::SHA256.hexdigest(@bytes), format:)
  end

  private

  # ---- 子クラスが決めること
  def columns = raise(NotImplementedError)
  def text_columns = []
  def boolean_columns = []
  def integer_columns = []
  def preferred_sheet = nil
  def max_rows = 5000
  def message_scope = raise(NotImplementedError)
  def to_rows(_records) = raise(NotImplementedError)

  # 見出し（列名。順不同。知らない列・重複はエラー）。必須の列は子クラスが足す
  def header_ok?(header)
    names = header.reject(&:empty?)
    unknown = names - columns
    dups = names.tally.select { _2 > 1 }.keys
    error("header", t(:unknown_columns, columns: unknown.join(", "))) if unknown.any?
    error("header", t(:duplicate_columns, columns: dups.join(", "))) if dups.any?
    unknown.empty? && dups.empty?
  end

  def t(key, **) = I18n.t("#{message_scope}.#{key}", **)
  def error(path, message) = @errors << Message.new(severity: "error", path:, message:)
  def cell_path(line, column) = t(:cell_path, line:, column:)

  def check_row_count!(records)
    return true if records.size <= max_rows

    error("file", t(:too_many_rows, max: max_rows, count: records.size))
    false
  end

  # ---- CSV
  def read_csv
    text = decode_csv
    if text.nil?
      error("file", t(:encoding))
      return []
    end
    table = CSV.parse(text)
    header = (table.shift || []).map { _1.to_s.strip }
    return [] unless header_ok?(header)

    records = []
    table.each_with_index do |cells, idx|
      line = idx + 2
      next if cells.all? { _1.to_s.strip.empty? }

      if cells.each_with_index.any? { |v, j| header[j].to_s.empty? && v.to_s.strip.present? }
        error(t(:line_path, line:), t(:extra_cells))
        next
      end
      records << [ line, header.zip(cells).to_h ]
    end
    to_rows(records)
  rescue CSV::MalformedCSVError => e
    error("file", t(:malformed, detail: e.message.to_s[0, 200]))
    []
  end

  # BOM があれば UTF-8、なければ UTF-8 として読めるか確かめ、読めなければ CP932（Excel の「CSV」保存）
  def decode_csv
    text = if @bytes.start_with?(BOM)
      @bytes.byteslice(BOM.bytesize..).force_encoding(Encoding::UTF_8)
    else
      utf8 = @bytes.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : @bytes.dup.force_encoding(Encoding::Windows_31J).encode(Encoding::UTF_8)
    end
    text.valid_encoding? && !text.include?("\u0000") ? text : nil
  rescue Encoding::InvalidByteSequenceError, Encoding::UndefinedConversionError
    nil
  end

  # ---- xlsx（.xlsx だけ。zip の要素数・展開後の大きさ・マクロを先に確かめる。展開の実際の大きさは rubyzip が申告と比べる）
  def read_xlsx
    return [] unless zip_ok?

    book = Roo::Excelx.new(StringIO.new(@bytes))
    begin
      name = sheet_name(book)
      records = name ? xlsx_records(book.sheet_for(name).cells, formula_cells(book, name)) : error("file", t(:no_sheet)) && nil
      records ? to_rows(records) : []
    ensure
      book.close
    end
  rescue StandardError => e # 壊れた・細工したファイル（roo・rubyzip・Nokogiri の例外）は読めないとだけ返す
    Rails.logger.info { "[#{message_scope}] xlsx: #{e.class}" }
    error("file", t(:not_xlsx))
    []
  end

  def zip_ok?
    Zip::File.open_buffer(StringIO.new(@bytes)) do |zip|
      entries = zip.entries
      return error("file", t(:zip_entries, max: XLSX_MAX_ENTRIES)) && false if entries.size > XLSX_MAX_ENTRIES
      return error("file", t(:zip_expanded, max: "20 MB")) && false if entries.sum(&:size) > XLSX_MAX_EXPANDED
      return error("file", t(:macro)) && false if entries.any? { _1.name.casecmp?("xl/vbaProject.bin") }
      return error("file", t(:not_xlsx)) && false unless entries.any? { _1.name == "xl/workbook.xml" }
    end
    true
  rescue Zip::Error
    error("file", t(:not_xlsx))
    false
  end

  # preferred_sheet（なければ最初のシート）。非表示（hidden・veryHidden）のシートは読まない
  def sheet_name(book)
    visible = book.workbook.sheets.reject { %w[hidden veryHidden].include?(_1["state"]) }.map { _1["name"] }
    preferred_sheet && visible.include?(preferred_sheet) ? preferred_sheet : visible.first
  end

  # 数式のセルの位置（[行, 列]）。roo は計算結果（<v>）を持たない数式のセルを空のセルとして読むため、シートの XML の <c><f> から拾う
  # （Excel 以外のツールで作ったファイルの数式を「空欄」として見落とさないため）
  def formula_cells(book, name)
    doc = Nokogiri::XML(File.read(book.sheet_files[book.sheets.index(name)]), nil, nil, Nokogiri::XML::ParseOptions::NONET)
    doc.remove_namespaces!
    doc.xpath("//c[f]").filter_map { coordinate(_1["r"]) }
  end

  def coordinate(ref)
    m = /\A([A-Z]{1,3})([0-9]+)\z/.match(ref.to_s)
    m && [ m[2].to_i, m[1].each_char.reduce(0) { |n, ch| (n * 26) + ch.ord - 64 } ]
  end

  def formula?(cell) = cell == FORMULA || cell.formula?

  def xlsx_records(cells, formulas)
    by_row = cells.group_by { |(r, _), _| r }
    formulas.each { |r, c| (by_row[r] ||= []) << [ [ r, c ], FORMULA ] unless cells[[ r, c ]]&.formula? }
    header_cells = (by_row.delete(1) || []).sort_by { |(_, c), _| c }
    return error("file", t(:formula_header)) && nil if header_cells.any? { |_, cell| cell && formula?(cell) }

    header = {}
    header_cells.each { |(_, c), cell| (v = cell&.value.to_s.strip).present? && header[c] = v }
    return nil unless header_ok?(header.values)

    by_row.sort.filter_map do |r, list|
      values = xlsx_row(r, list, header)
      values && [ r, values ]
    end
  end

  # 1 行のセル（列名 => 文字列）。セルのエラーがあれば nil
  def xlsx_row(line, list, header)
    ok = true
    values = {}
    list.each do |(_, c), cell|
      # 数式は値（計算結果）の有無にかかわらずエラー（計算結果を持たない数式のセルは値が空になる）
      next if cell.nil? || (!formula?(cell) && cell.value.to_s.strip.empty?)

      column = header[c]
      unless column
        error(cell_path(line, c), t(:extra_cells))
        ok = false
        next
      end
      value = xlsx_value(line, column, cell)
      value.nil? ? ok = false : values[column] = value
    end
    ok && values.any? ? values : nil
  end

  def xlsx_value(line, column, cell)
    path = cell_path(line, column)
    return error(path, t(:formula)) && nil if formula?(cell)
    return (cell.value == true ? "TRUE" : "FALSE") if boolean_columns.include?(column) && cell.type == :boolean
    return cell.value.to_s if %i[string link].include?(cell.type)
    return integer_cell(path, cell) if integer_columns.include?(column) && cell.type == :float

    error(path, text_columns.include?(column) ? t(:text_cell) : t(:string_cell))
    nil
  end

  # 整数の数のセル（小数があればエラー）
  def integer_cell(path, cell)
    v = cell.value
    return v.to_i.to_s if v.is_a?(Numeric) && (v % 1).zero?

    error(path, t(:integer_cell))
    nil
  end
end
