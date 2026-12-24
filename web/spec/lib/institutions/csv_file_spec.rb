# frozen_string_literal: true

require "rails_helper"

# 医療機関の辞書の CSV（DS-04 21.2）の読み取りと、検索の文字のそろえ方（21.3）。データはすべて架空（コードの形だけ本物と同じ）
RSpec.describe Institutions::CsvFile do
  # 定数にしない（describe の中の定数は最上位に入り、ほかの spec の header とぶつかる）
  def header = Institutions::CsvFile::COLUMNS.join(",")

  def line(code: "1311234567", name_ja: "架空大学病院", name_en: "Fictional University Hospital", name_kana: "カクウダイガクビョウイン",
           kind: "hospital", pref: "13", postal: "1000001", address: "架空区架空町１－１", as_of: "2026-12-01", en_as_of: "2026-06-01")
    [ code, name_ja, name_en, name_kana, kind, pref, postal, address, as_of, en_as_of ].join(",")
  end

  def read(*lines, bom: true) = described_class.read((bom ? "\u{FEFF}" : "") + ([ header ] + lines).join("\r\n") + "\r\n")
  def messages(result) = result.errors.map { [ _1[:line], _1[:message] ] }

  it "make_institutions.py の形（BOM・CRLF）を読み、医療機関コードの順に並べ、件数と基準日を返す", urs: "URS-SITE-005" do
    result = read(line(code: "2711234560", pref: "27", name_en: "", name_kana: "", kind: "clinic", postal: ""), line, line(code: "0111234567", pref: "01"))
    expect(result.errors).to eq([])
    expect(result.rows.map(&:code)).to eq(%w[0111234567 1311234567 2711234560])
    expect(result.rows.last).to have_attributes(name_en: nil, name_kana: nil, postal_code: nil, kind: "clinic", prefecture_code: 27)
    expect([ result.hospital_count, result.name_en_count ]).to eq([ 2, 2 ])
    expect([ result.code_as_of, result.name_en_as_of ]).to eq([ Date.new(2026, 12, 1), Date.new(2026, 6, 1) ])
    expect(read(line, bom: false).errors).to eq([])
  end

  it "英語名を使わない辞書（name_en_as_of が空）も読む" do
    result = read(line(name_en: "", name_kana: "", en_as_of: ""))
    expect(result.errors).to eq([])
    expect(result.name_en_as_of).to be_nil
  end

  it "検索の文字: 施設名・フリガナ・英語名・コード・都道府県・所在地を、全角半角・大小・空白・ひらがな・異体字をそろえてつなぐ" do
    row = read(line(name_ja: "医療法人　髙橋ｸﾘﾆｯｸ", name_en: "Takahashi  Clinic")).rows.sole
    expect(row.search_text).to eq("医療法人高橋クリニック カクウダイガクビョウイン takahashiclinic 1311234567 東京都 架空区架空町1-1")
    expect(Institutions::SearchText.terms("　たかはし　ＣＬＩＮＩＣ 髙橋 ")).to eq(%w[タカハシ clinic 高橋])
    expect(Institutions::SearchText.terms("a b c d e f")).to eq(%w[a b c d e])
    expect(Institutions::SearchText.normalize("城ヶ崎")).to eq("城ケ崎")
  end

  it "行の誤りは行番号を付けて返し、1 つでもあれば行を返さない", urs: "URS-SITE-005" do
    result = read(line(code: "1321234567"), line(code: "1411234567"), line(code: "13112345"), line(pref: "48", code: "4811234567"),
                  line(kind: "pharmacy"), line(postal: "100-0001"), line(as_of: "2026/12/01"), line(name_ja: ""),
                  line(name_en: "x" * 201), line(address: "x" * 401), line(en_as_of: ""), "1311234567,架空")
    expect(result.rows).to eq([])
    expect(messages(result)).to eq([
      [ 2, "医療機関コード 1321234567 は、都道府県コードで始まる医科の 10 桁（3 桁目が 1）ではありません。" ],
      [ 3, "医療機関コード 1411234567 は、都道府県コードで始まる医科の 10 桁（3 桁目が 1）ではありません。" ],
      [ 4, "医療機関コード 13112345 は、都道府県コードで始まる医科の 10 桁（3 桁目が 1）ではありません。" ],
      [ 5, "都道府県コード 48 は 01〜47 の 2 桁ではありません。" ],
      [ 6, "種類 pharmacy は hospital（病院）か clinic（診療所）にしてください。" ],
      [ 7, "郵便番号 100-0001 は 7 桁の数字ではありません。" ],
      [ 8, "code_as_of の 2026/12/01 は YYYY-MM-DD の日付ではありません。" ],
      [ 9, "施設名（name_ja）がないか、200 文字を超えています。" ],
      [ 10, "name_en が 200 文字を超えています。" ],
      [ 11, "address が 400 文字を超えています。" ],
      [ 12, "英語名・フリガナのある行には name_en_as_of（医療情報ネットの基準日）が要ります。" ],
      [ 13, "列の数が 2 です（10 列）。" ]
    ])
  end

  it "医療機関コードの重なり・基準日のずれ・ない日付" do
    expect(messages(read(line, line))).to eq([ [ 3, "医療機関コード 1311234567 が 2 行目と重なっています。" ] ])
    expect(messages(read(line, line(code: "1311234568", as_of: "2026-11-01"))))
      .to eq([ [ 0, "code_as_of がそろっていません（2026-11-01・2026-12-01）。すべての行で同じ基準日にしてください。" ] ])
    expect(messages(read(line(as_of: "2026-02-30")))).to eq([ [ 2, "code_as_of の 2026-02-30 は YYYY-MM-DD の日付ではありません。" ] ])
  end

  it "ファイルの誤り: 文字コード・列名・空・CSV の形・大きさ・行の数。誤りは最初の 20 件まで", urs: "URS-SITE-005" do
    expect(messages(described_class.read(([ header, line ].join("\r\n")).encode("CP932"))).sole.last).to include("UTF-8 ではありません")
    expect(messages(described_class.read("code,name\r\n#{line}\r\n")).first)
      .to eq([ 1, "1 行目の列名が違います（#{header} の順）。" ])
    expect(messages(read)).to eq([ [ 0, "辞書の行がありません。" ] ])
    expect(messages(read('1311234567,"架空')).sole.last).to eq("CSV の形が正しくありません（引用符の閉じ忘れなど）。")
    stub_const("Institutions::CsvFile::MAX_BYTES", 100)
    expect(messages(read(line)).sole).to eq([ 0, "ファイルが大きすぎます（0 MB まで）。" ])
    stub_const("Institutions::CsvFile::MAX_BYTES", 50.megabytes)
    expect(read(*Array.new(30) { line(kind: "x", code: format("13%08d", 10_000_000 + _1)) }).errors.size).to eq(20)
    stub_const("Institutions::CsvFile::MAX_ROWS", 2)
    rows = Array.new(3) { line(code: format("13%08d", 10_000_000 + _1)) }
    expect(read(*rows.first(2)).errors).to eq([])
    expect(messages(read(*rows)).sole).to eq([ 4, "行が多すぎます（2 行まで）。" ])
  end
end
