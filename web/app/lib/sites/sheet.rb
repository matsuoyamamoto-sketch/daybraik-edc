# frozen_string_literal: true

require "caxlsx"

module Sites
  # 一括取り込みのテンプレートと、現在の施設の書き出し（DS-04 6.4）。列は取り込みと同じ（書き出したものをそのまま取り込める）
  #
  #   Sites::Sheet.csv(rows)                     # UTF-8・BOM 付き・CRLF（CsvText）
  #   Sites::Sheet.xlsx(rows, template: false)   # シート sites（全列を文字列の書式）。テンプレートは説明のシート付き
  #   Sites::Sheet.rows_for(study_sites)         # 試験の施設 → 行
  #
  # 書き出しでは = + - @ で始まる値の先頭に ' を付ける（CSV・数式の注入の対策。取り込みは ' を取り除く）。確認の印は TRUE・FALSE
  module Sheet
    COLUMNS = ImportFile::COLUMNS
    FORMULA = /\A[=+\-@]/

    module_function

    def rows_for(study_sites)
      study_sites.map do |ss|
        [ ss.site_code, ss.institution_code, ss.name_ja, ss.name_en, ss.status,
          *StudySite::CHECKS.map { ss.public_send(_1) ? "TRUE" : "FALSE" }, ss.timezone ]
      end
    end

    def csv(rows) = CsvText.generate([ COLUMNS, *rows ])

    def xlsx(rows, template: false)
      package = Axlsx::Package.new
      package.use_shared_strings = true
      book = package.workbook
      text = book.styles.add_style(format_code: "@")
      head = book.styles.add_style(format_code: "@", b: true, bg_color: "DDEBF7")
      types = Array.new(COLUMNS.size, :string)
      book.add_worksheet(name: "sites") do |ws|
        ws.add_row(COLUMNS, style: head, types:)
        rows.each { |row| ws.add_row(row.map { cell(_1) }, style: text, types:) }
        # 空の行にも文字列の書式（テンプレートに入力したとき 01 が 1 にならないように）
        ws.column_info.each { _1.style = text }
        ws.column_widths(*Array.new(COLUMNS.size, 18))
      end
      add_guide(book, text, head) if template
      package.to_stream.read
    end

    def cell(value)
      s = value.to_s
      FORMULA.match?(s) ? "'#{s}" : s
    end

    # テンプレートの説明のシート（列・必須・内容・例）。データは入れない
    def add_guide(book, text, head)
      book.add_worksheet(name: I18n.t("sites.sheet.guide_name")) do |ws|
        ws.add_row(%w[column required description example].map { I18n.t("sites.sheet.guide_header.#{_1}") }, style: head)
        COLUMNS.each do |c|
          ws.add_row([ c, I18n.t("sites.sheet.required.#{c}"), I18n.t("sites.sheet.description.#{c}"),
                       I18n.t("sites.sheet.example.#{c}") ], style: text, types: Array.new(4, :string))
        end
        ws.add_row([])
        I18n.t("sites.sheet.notes").each { ws.add_row([ _1 ], types: [ :string ]) }
        ws.column_widths(18, 14, 70, 24)
      end
    end
  end
end
