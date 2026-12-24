# frozen_string_literal: true

require "rails_helper"

# 画面の一括取り込みのファイル（DS-04 6.4）: CSV の文字コード・見出し・行数・大きさ、xlsx の数値のセル・数式のセル・TRUE・FALSE のセル・
# 非表示のシート・展開後の大きさ・要素数・マクロ、先頭の ' の除去、確認の印（TRUE・FALSE・済・未）
RSpec.describe Sites::ImportFile do
  HEADER = "site,institution_code,name_ja,name_en,status,irb_approved,contract_signed,timezone"

  def read(name, bytes) = described_class.read(file_name: name, bytes:)
  def errors(result) = result.errors.map { "#{_1.path} #{_1.message}" }

  # caxlsx で xlsx を作る。cells は [値, 型] の配列の行
  def xlsx(rows, sheet: "sites", extra_sheets: [], styles: {})
    package = Axlsx::Package.new
    book = package.workbook
    date = book.styles.add_style(format_code: "yyyy-mm-dd")
    datetime = book.styles.add_style(format_code: "yyyy-mm-dd hh:mm")
    extra_sheets.each do |name, state, data|
      book.add_worksheet(name:) do |ws|
        ws.state = state
        data.each { ws.add_row(_1, types: Array.new(_1.size, :string)) }
      end
    end
    book.add_worksheet(name: sheet) do |ws|
      rows.each do |row|
        values = row.map { _1.is_a?(Array) ? _1.first : _1 }
        types = row.map { _1.is_a?(Array) ? _1.last : :string }
        style = row.map { |c| c.is_a?(Array) && c.last == :date ? date : (c.is_a?(Array) && c.last == :time ? datetime : nil) }
        formula_values = row.map { _1.is_a?(Array) && _1.size == 3 ? _1[1] : nil } # [式, 計算結果, :string]（Excel が保存したもの）
        # 数式のセルを作れるように（caxlsx の既定は文字列にする）
        ws.add_row(values, types:, style:, formula_values:, escape_formulas: false)
      end
    end
    package.to_stream.read
  end

  describe "CSV" do
    let(:body) { "#{HEADER}\r\n01,1310000001,架空病院,Example Hospital,準備中,済,,\r\n" }

    it "UTF-8（BOM あり・なし）と CP932 を読み、site_plan の rows の形にする。状態の日本語の表示名を受け付ける", urs: "URS-SITE-003" do
      expected = [ { "site" => "01", "institution_code" => "1310000001", "name" => { "ja" => "架空病院", "en" => "Example Hospital" },
                     "status" => "pending", "irb_approved" => true } ]
      [ "\u{FEFF}#{body}", body, body.encode(Encoding::Windows_31J) ].each do |text|
        result = read("sites.csv", text.b)
        expect(errors(result)).to be_empty
        expect(result.rows).to eq(expected)
        expect(result).to have_attributes(format: "csv", file_name: "sites.csv", sha256_hex: Digest::SHA256.hexdigest(text.b))
      end
    end

    it "どの文字コードでも読めなければエラー（UTF-16 など）", urs: "URS-SITE-003" do
      expect(errors(read("sites.csv", "\xFF\xFE".b + body.encode(Encoding::UTF_16LE).b))).to contain_exactly(a_string_including("文字コード"))
      expect(errors(read("sites.csv", "site\n\x81\x20\xFF\n".b))).to contain_exactly(a_string_including("文字コード"))
    end

    it "見出しの検査: 知らない列・重複・見出しのない列の値はエラー。順不同と site のない見出し（新しい施設で自動の連番）は可", urs: "URS-SITE-003" do
      expect(errors(read("a.csv", "site,colour\n01,red\n".b))).to contain_exactly(a_string_including("colour"))
      expect(errors(read("a.csv", "site,site\n01,02\n".b))).to contain_exactly(a_string_including("重複"))
      expect(read("a.csv", "name_ja\n架空\n".b).rows).to eq([ { "name" => { "ja" => "架空" } } ])
      expect(errors(read("a.csv", "site,name_ja\n01,架空,余り\n".b))).to contain_exactly(a_string_including("2 行目"))
      expect(read("a.csv", "name_ja,site\n架空,01\n".b).rows).to eq([ { "site" => "01", "name" => { "ja" => "架空" } } ])
    end

    it "500 行まで（空の行は数えない）・2 MB まで・拡張子は .csv と .xlsx だけ", urs: "URS-SITE-003" do
      ok = "site\n" + Array.new(500) { format("%03d\n", _1) }.join + "\n\n"
      expect(read("a.csv", ok.b).rows.size).to eq(500)
      expect(errors(read("a.csv", "site\n" + Array.new(501) { format("%03d\n", _1) }.join))).to contain_exactly(a_string_including("500"))
      expect(errors(read("a.csv", "site\n" + ("01\n" * 1_100_000)))).to contain_exactly(a_string_including("2 MB"))
      expect(errors(read("a.xls", "x"))).to contain_exactly(a_string_including(".xlsx"))
      expect(errors(read("a.xlsm", "x"))).to contain_exactly(a_string_including(".xlsx"))
    end

    it "先頭が ' で次が = + - @ の値は ' を取り除く（書き出しの数式注入の対策の印）", urs: "URS-SITE-003" do
      result = read("a.csv", "site,name_ja,name_en\n01,'=架空病院,'Hospital\n".b)
      expect(result.rows).to eq([ { "site" => "01", "name" => { "ja" => "=架空病院", "en" => "'Hospital" } } ])
    end

    it "壊れた CSV（閉じていない引用符）はエラー", urs: "URS-SITE-003" do
      expect(errors(read("a.csv", "site,name_ja\n01,\"架空\n".b))).to contain_exactly(a_string_including("CSV"))
    end
  end

  describe "Excel（.xlsx）" do
    let(:header) { HEADER.split(",") }

    it "シート sites の文字列のセルと TRUE・FALSE のセルを読む（他のシートは読まない）", urs: "URS-SITE-003" do
      bytes = xlsx([ header, [ "01", "1310000001", "架空病院", "", "登録中", [ true, :boolean ], [ false, :boolean ], "" ] ],
                   extra_sheets: [ [ "説明", :visible, [ %w[site], %w[99] ] ] ])
      result = read("sites.xlsx", bytes)
      expect(errors(result)).to be_empty
      expect(result.rows).to eq([ { "site" => "01", "institution_code" => "1310000001", "name" => { "ja" => "架空病院" },
                                    "status" => "enrolling", "irb_approved" => true, "contract_signed" => false } ])
    end

    it "確認の印（2026-12-16 に日付から変えた）は TRUE・FALSE（大文字・小文字を問わない）か 済・未。ほかの値は plan のエラー", urs: "URS-SITE-003" do
      result = read("sites.csv", "site,irb_approved,head_approved,contract_signed\r\n01,true,済,False\r\n02,未,TRUE,\r\n")
      expect(errors(result)).to be_empty
      expect(result.rows).to eq([ { "site" => "01", "irb_approved" => true, "head_approved" => true, "contract_signed" => false },
                                  { "site" => "02", "irb_approved" => false, "head_approved" => true } ])
      result = read("sites.xlsx", xlsx([ %w[site head_approved], [ "03", "済" ], [ "04", "2026-11-05" ] ]))
      expect(result.rows).to eq([ { "site" => "03", "head_approved" => true }, { "site" => "04", "head_approved" => "2026-11-05" } ])
      result = read("sites.xlsx", xlsx([ %w[site head_approved], [ "05", [ Date.new(2026, 11, 5), :date ] ] ]))
      expect(errors(result)).to contain_exactly(a_string_including("2 行目", "head_approved", "文字列"))
      expect(Sites::ImportFile::COLUMNS).to include("irb_approved", "head_approved", "contract_signed")
      expect(Sites::ImportFile::COLUMNS.grep(/_on\z/)).to be_empty
    end

    it "sites がなければ最初の表示されているシート。非表示のシート（hidden・veryHidden）は読まない", urs: "URS-SITE-003" do
      bytes = xlsx([ %w[site], %w[02] ], sheet: "一覧",
                                         extra_sheets: [ [ "sites", :hidden, [ %w[site], %w[98] ] ], [ "隠し", :very_hidden, [ %w[site], %w[97] ] ] ])
      expect(read("a.xlsx", bytes).rows).to eq([ { "site" => "02" } ])
    end

    it "施設番号・医療機関コードの数値のセル・数式のセル・確認の印の列の日時と数値のセルはエラー", urs: "URS-SITE-003" do
      bytes = xlsx([ header,
                     [ [ 1, :integer ], "", "架空", "", "", "", "", "" ],
                     [ "02", [ 1_310_000_002, :integer ], "架空", "", "", "", "", "" ],
                     [ "03", "", [ "=CONCATENATE(\"架\",\"空\")", :string ], "", "", "", "", "" ],
                     [ "04", "", "架空", "", "", [ Time.utc(2026, 11, 1, 9, 30), :time ], "", "" ],
                     [ "05", "", "架空", "", "", "", [ 45_000, :integer ], "" ],
                     [ "06", "", [ "=\"架\"&\"空\"", "架空", :string ], "", "", "", "", "" ] ])
      result = read("a.xlsx", bytes)
      expect(result.rows).to be_empty
      # 数式は計算結果の有無（Excel 以外のツールで作ったファイルは持たない）にかかわらずエラー
      expect(errors(result)).to contain_exactly(a_string_including("2 行目", "文字列のセル"), a_string_including("3 行目", "文字列のセル"),
                                                a_string_including("4 行目", "数式"), a_string_including("5 行目", "irb_approved", "文字列のセル"),
                                                a_string_including("6 行目", "contract_signed", "文字列のセル"), a_string_including("7 行目", "数式"))
      header = xlsx([ [ "site", [ "=\"name\"&\"_ja\"", :string ] ], %w[01 架空] ])
      expect(errors(read("a.xlsx", header))).to contain_exactly(a_string_including("見出し"))
    end

    it "展開後 20 MB・要素 100 個を超える zip、マクロを含むもの、xlsx でないものはエラー", urs: "URS-SITE-003" do
      big = Zip::OutputStream.write_buffer do |z|
        z.put_next_entry("xl/workbook.xml")
        z.write("<workbook/>")
        z.put_next_entry("xl/worksheets/sheet1.xml")
        z.write("0" * (21 * 1024 * 1024))
      end.string
      expect(big.bytesize).to be < Sites::ImportFile::MAX_BYTES
      expect(errors(read("a.xlsx", big))).to contain_exactly(a_string_including("20 MB"))

      many = Zip::OutputStream.write_buffer { |z| 101.times { z.put_next_entry("x#{_1}.xml") } }.string
      expect(errors(read("a.xlsx", many))).to contain_exactly(a_string_including("100"))

      macro = Zip::OutputStream.write_buffer do |z|
        z.put_next_entry("xl/workbook.xml")
        z.put_next_entry("xl/vbaProject.bin")
      end.string
      expect(errors(read("a.xlsx", macro))).to contain_exactly(a_string_including("マクロ"))
      expect(errors(read("a.xlsx", "PK not really"))).to contain_exactly(a_string_including("Excel"))
    end

    it "テンプレートと書き出しはそのまま取り込める（書き出しは = で始まる値に ' を付け、取り込みで取り除く）", urs: "URS-SITE-003" do
      expect(Sites::Sheet.csv([ [ "01", nil, nil, "=架空" ] ])).to include("'=架空")
      result = read("sites_template.xlsx", Sites::Sheet.xlsx([], template: true))
      expect(errors(result)).to be_empty
      expect(result.rows).to be_empty # 行がないことは BulkPlan がエラーにする
      row = [ "01", "1310000001", "=架空病院", "Example", "pending", "TRUE", "TRUE", "FALSE", "Asia/Tokyo" ]
      book = Roo::Excelx.new(StringIO.new(Sites::Sheet.xlsx([ row ])))
      raw = book.sheet_for("sites").cells[[ 2, 3 ]]
      expect([ raw.value, raw.formula? ]).to eq([ "'=架空病院", false ]) # 書き出しのセルは ' 付きの文字列
      book.close
      exported = read("sites.xlsx", Sites::Sheet.xlsx([ row ]))
      expect(exported.rows.first).to include("site" => "01", "name" => { "ja" => "=架空病院", "en" => "Example" },
                                             "irb_approved" => true, "head_approved" => true, "contract_signed" => false,
                                             "timezone" => "Asia/Tokyo")
      csv = read("sites.csv", Sites::Sheet.csv([ row ]).b)
      expect(csv.rows).to eq(exported.rows)
    end
  end
end
