# frozen_string_literal: true

require "rails_helper"
require "roo"

# CRF 仕様書（Excel。EdcSpec::CrfSpecSheet。DS-03 決定 11）の Ruby 版だけの部分。Python 版（spec_to_xlsx.py）と同じ部分は
# spec/tests/test_crf_spec_sheet_diff.py がセルの値・ページ設定まで比べる。ここでは SDTM の列を外すこと、EDC のレビューの結果をレビュー結果の列に
# 入れること、表紙・改訂履歴・ページ設定（xlsx の中身）、提出用（pdf: true）で仕様だけにすることを確かめる
RSpec.describe EdcSpec::CrfSpecSheet do
  let(:spec) { SpecYaml.load(StudyBuildHelpers::SAMPLE.read) }
  let(:at) { Time.zone.parse("2026-12-13 09:30") }
  let(:report) { { errors: [], warnings: [ { "where" => "origin", "msg" => "AI 生成" } ] } }

  def sheet_xml(bytes, pattern)
    out = +""
    Zip::File.open_buffer(StringIO.new(bytes)) { |z| z.glob(pattern).each { out << _1.get_input_stream.read } }
    out.force_encoding("UTF-8")
  end

  # シートの中で AI の行の色（FFF2CC）のセルの数
  def ai_cells(bytes, index)
    styles = Nokogiri::XML(sheet_xml(bytes, "xl/styles.xml")).remove_namespaces!
    fill = styles.xpath("//fills/fill").index { _1.at_xpath(".//fgColor[@rgb='FFFFF2CC']") }
    xfs = styles.xpath("//cellXfs/xf").each_with_index.filter_map { |xf, i| i if xf["fillId"].to_i == fill }
    Nokogiri::XML(sheet_xml(bytes, "xl/worksheets/sheet#{index}.xml")).remove_namespaces!.xpath("//c").count { xfs.include?(_1["s"].to_i) }
  end

  def sheet_rows(bytes, name)
    Tempfile.create([ "crf", ".xlsx" ]) do |f|
      f.binmode
      f.write(bytes)
      f.flush
      s = Roo::Excelx.new(f.path).sheet(name)
      (1..s.last_row).map { s.row(_1) }
    end
  end

  it "sdtm: false で、項目定義の SDTM 注釈とコードリストの提出値の列を外す（AI の行の色は生成元の列で決める）" do
    bytes = described_class.new(spec, report:, generated_at: at, sdtm: false).to_xlsx
    items = sheet_rows(bytes, "項目定義")
    expect(items[0]).not_to include("SDTM 注釈")
    expect(items[0]).to include("CDASH", "ヘルプ", "生成元")
    expect(items[0].size).to eq(26) # 25 列 + レビュー欄 2 列 − SDTM 注釈
    expect(sheet_rows(bytes, "コードリスト")[0]).to eq(%w[Codelist 名称 型 CT\ Code CT\ 版 コード 表示(日) 表示(英) 使用終了 レビュー結果 レビューコメント])
    full = sheet_rows(described_class.new(spec, report:, generated_at: at).to_xlsx, "項目定義")
    expect(full[0]).to include("SDTM 注釈")
    # partial_date のデータ型に不明を許す範囲を添える（allow_unknown。省略時は日だけ。Python 版も同じ）
    dtype = items[0].index("データ型")
    expect(items.find { _1[3] == "CMSTDAT" }[dtype]).to eq("partial_date（月日の不明可）")
    expect(items.find { _1[3] == "BRTHDAT" }[dtype]).to eq("partial_date（日の不明可）")
    expect(items.find { _1[3] == "SEX" }[dtype]).to eq("single_choice")
  end

  it "コードリストのシートの最後に、割付の群のコードリスト（CL.ARM。割付設計から自動）を足す。レビューは割付の要素（2026-12-17 のユーザーの決定）" do
    rows = sheet_rows(described_class.new(spec, report:, generated_at: at, review: { "randomization" => "rejected" }, sdtm: false).to_xlsx, "コードリスト")
    arm = rows.select { _1[0] == "CL.ARM" }
    expect(rows.last(2)).to eq(arm)
    expect(arm.map { _1[0, 10] }).to eq([ [ "CL.ARM", "割付群（割付設計から自動）", "text", nil, nil, "A", "XY-123 群", "XY-123", nil, "要修正" ],
                                          [ "CL.ARM", "割付群（割付設計から自動）", "text", nil, nil, "B", "プラセボ群", "Placebo", nil, "要修正" ] ])
    spec.delete("randomization")
    expect(sheet_rows(described_class.new(spec, report:, generated_at: at).to_xlsx, "コードリスト").map(&:first)).not_to include("CL.ARM")
  end

  it "review: で、表紙に EDC の版とレビューの件数を足し、EDC のレビューの結果を「レビュー結果」の列に入れる（列は足さない）" do
    review = { "item:AE.AEIRR" => "unreviewed", "form:DM" => "approved", "check:EC.DM.001" => "rejected", "randomization" => "rejected" }
    bytes = described_class.new(spec, report:, generated_at: at, review:, review_counts: { unreviewed: 1, rejected: 2 },
                                      version_label: "r3（下書き）", sdtm: false).to_xlsx
    cover = sheet_rows(bytes, "表紙")
    expect(cover.find { _1[0] == "EDC の版" }[1]).to eq("r3（下書き）")
    expect(cover.find { _1[0] == "EDC のレビュー" }[1]).to start_with("AI が変えた要素 4 件（未レビュー 1 件・差し戻し 2 件）")
    items = sheet_rows(bytes, "項目定義")
    expect(items[0]).not_to include("EDC のレビュー")
    expect(items[0].size).to eq(26) # review: のないときと同じ列
    col = items[0].index("レビュー結果")
    expect(items.find { _1[3] == "AEIRR" }[col]).to be_blank # 未レビューは空欄
    expect(items.find { _1[3] == "AGE" }[col]).to be_blank   # AI の変更でない要素
    forms = sheet_rows(bytes, "フォーム一覧")
    expect(forms.find { _1[0] == "DM" }[forms[0].index("レビュー結果")]).to eq("OK")
    checks = sheet_rows(bytes, "エディットチェック")
    expect(checks.find { _1[0] == "EC.DM.001" }[checks[0].index("レビュー結果")]).to eq("要修正")
    # レビュー結果の選択肢に「削除」（2026-12-13 のユーザーの選択。Python 版も同じ。行を消さずに印を付ける）
    sheet_xml = +""
    Zip::File.open_buffer(StringIO.new(bytes)) { |z| z.glob("xl/worksheets/sheet*.xml").each { sheet_xml << _1.get_input_stream.read } }
    expect(sheet_xml.force_encoding("UTF-8")).to include("<formula1>\"OK,要修正,削除,質問\"</formula1>")
    expect(cover.find { _1[0] == "レビュー結果" }[1]).to include("OK / 要修正 / 削除 / 質問", "本番の後は削除でなく使用終了") # 凡例
    rz = sheet_rows(bytes, "割付設計")
    expect(rz[0]).to eq(%w[項目 内容 レビュー結果 レビューコメント])
    expect(rz.drop(1).map { _1[2] }.uniq).to eq([ "要修正" ]) # 割付の要素は 1 つ（すべての行）
  end

  it "表紙: ロゴ・表題・文書の情報・署名欄（作成・承認）・凡例・シートの一覧。改訂履歴（history:）は表紙の次" do
    history = [ { "版" => "r1", "種類" => "下書き", "作成日時" => "2026-12-01 10:00（JST）", "作成者" => "DM（dm）", "経路" => "画面",
                  "基にした版" => "", "プロトコル" => "EX-001 v1.0", "スペック版" => "0.1", "変えた要素" => 76, "変更理由" => "初版" },
                { "版" => "r2", "種類" => "下書き", "作成日時" => "2026-12-02 10:00（JST）", "作成者" => "DM（dm）", "経路" => "MCP",
                  "基にした版" => "r1", "プロトコル" => "EX-001 v1.0", "スペック版" => "0.2", "変えた要素" => 3, "変更理由" => "AE の追加" } ]
    bytes = described_class.new(spec, report:, generated_at: at, history:, version_label: "r2（下書き）", sdtm: false).to_xlsx
    book = Tempfile.create([ "crf", ".xlsx" ]) { |f| f.binmode.write(bytes) && f.flush && Roo::Excelx.new(f.path).sheets }
    expect(book.first(3)).to eq(%w[表紙 改訂履歴 SoA])
    cover = sheet_rows(bytes, "表紙")
    expect(cover.flatten.compact).to include("CRF 仕様書", "文書の情報", "作成・承認", "凡例", "シートの一覧", "作成（DM）", "承認")
    expect(cover.flatten.compact).not_to include("レビュー（DM）", "レビュー（統計）") # レビュー者の署名欄は置かない（2026-12-13 のユーザーの指示）
    expect(cover.find { _1[0] == "EDC の版" }[1]).to eq("r2（下書き）")
    expect(cover.find { _1[0] == "改訂履歴" }[1]).to start_with("EDC の版の記録")
    expect(sheet_xml(bytes, "xl/drawings/drawing*.xml")).to include("<xdr:pic>") # 左上のロゴ
    rows = sheet_rows(bytes, "改訂履歴")
    expect(rows[0]).to eq(%w[版 種類 作成日時 作成者 経路 基にした版 プロトコル スペック版 変えた要素 変更理由])
    expect(rows[2]).to eq([ "r2", "下書き", "2026-12-02 10:00（JST）", "DM（dm）", "MCP", "r1", "EX-001 v1.0", "0.2", 3, "AE の追加" ])
  end

  it "ページ設定: A4。表紙は縦 1 ページ、ほかは横で幅 1 ページ（項目定義・エディットチェックは横 2 ページで左の列を繰り返す）。下の欄に試験・ページ番号・シート名" do
    bytes = described_class.new(spec, report:, generated_at: at, sdtm: false).to_xlsx
    workbook = sheet_xml(bytes, "xl/workbook.xml")
    expect(workbook).to include("'項目定義'!$A:$E,'項目定義'!$1:$1", "'エディットチェック'!$A:$B,'エディットチェック'!$1:$1", "'SoA'!$1:$1")
    expect(workbook).not_to include("'表紙'!$1:$1")
    sheets = (1..9).to_h { [ _1, sheet_xml(bytes, "xl/worksheets/sheet#{_1}.xml") ] }
    expect(sheets[1]).to include('orientation="portrait"', 'fitToHeight="1"', 'horizontalCentered="1"')
    items = sheets.values.find { _1.include?(">Item OID<") || _1.include?("fitToWidth=\"2\"") }
    expect(sheets.values.count { _1.include?('pageOrder="overThenDown"') && _1.include?('fitToWidth="2"') }).to eq(2)
    expect(items).to include('orientation="landscape"', 'paperSize="9"')
    expect(sheets[1]).to include("&amp;P / &amp;N", "EXAMPLE-001  CRF 仕様書  スペック版 0.1")
  end

  it "pdf: true（提出用）: レビュー欄・AI の行の色・入力規則・フィルター・凡例・検証結果のシートを出さない（仕様だけ）" do
    bytes = described_class.new(spec, report:, generated_at: at, review: { "form:DM" => "approved" }, history: [], pdf: true, sdtm: false).to_xlsx
    book = Tempfile.create([ "crf", ".xlsx" ]) { |f| f.binmode.write(bytes) && f.flush && Roo::Excelx.new(f.path).sheets }
    expect(book).not_to include("検証結果")
    expect(sheet_rows(bytes, "項目定義")[0]).not_to include("レビュー結果", "レビューコメント")
    expect(sheet_rows(bytes, "フォーム一覧")[0].last).to eq("SDV")
    cover = sheet_rows(bytes, "表紙").flatten.compact
    expect(cover).not_to include("凡例", "検証結果", "EDC のレビュー")
    xml = sheet_xml(bytes, "xl/worksheets/sheet*.xml")
    expect(xml).not_to include("<dataValidation", "<autoFilter")
    plain = described_class.new(spec, report:, generated_at: at, sdtm: false).to_xlsx
    items = book.index("項目定義") + 1
    expect(ai_cells(plain, items - 1)).to be_positive # 提出用でなければ AI の行に色（改訂履歴がない分シートが 1 つ前）
    expect(ai_cells(bytes, items)).to eq(0)
  end
end
