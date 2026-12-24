# frozen_string_literal: true

require "rails_helper"

# 出力の記録（DS-12 4.8。2026-12-14 のユーザーの決定）: manifest.json を人が読める形にした PDF。言語は依頼のラベルの言語で、
# 中身は manifest のすべて（概要・条件・ファイルのハッシュ・警告の意味・値を空にした項目・カットオフ）と manifest.json の SHA-256・確かめ方
RSpec.describe Exports::RecordPdf do
  let(:spec) { JSON.parse(EdcSpec::Loader.load(sample_yaml("REC-T")).first.to_json) }
  let(:sha) { "ab" * 32 }
  let(:manifest) do
    {
      "export_number" => "exp_01JREC0000000000000000000", "study" => { "oid" => "REC-T", "protocol_version" => "1.0" }, "kind" => "data",
      "formats" => [ "csv" ], "options" => { "label_lang" => "ja", "encoding" => "cp932", "cutoff" => "2026-06-30" },
      "include_identifiable" => false, "unblinded" => false, "sites" => [ "11", "12" ],
      "study_version" => { "label" => "v1.1", "spec_sha256" => "cd" * 32 },
      "snapshot_at" => "2026-12-04T01:23:45.678901Z", "generated_at" => "2026-12-04T01:24:10Z", "time_zone" => "Asia/Tokyo",
      "exporter" => { "login" => "dm.yamada", "name" => "山田 <花子>" },
      "files" => [ { "path" => "csv/wide/AE.csv", "rows" => 1234, "bytes" => 56_789, "sha256" => "ef" * 32 },
                   { "path" => "README_ja.txt", "rows" => 0, "bytes" => 900, "sha256" => "01" * 32 } ],
      "masked_items" => [ "DM.BRTHDAT" ],
      "warnings" => [ { "kind" => "csv_unmappable", "file" => "csv/wide/AE.csv", "column" => "AETERM", "count" => 2 },
                      { "kind" => "cutoff_no_date", "dataset" => "CM", "count" => 3 },
                      { "kind" => "cutoff_partial", "dataset" => "AE", "count" => 1 },
                      { "kind" => "cutoff_unmarked", "count" => 0 },
                      { "kind" => "future_kind", "count" => 5 } ],
      "tool" => { "name" => "Exports::Build", "version" => "1.0.0" },
      "cutoff" => { "date" => "2026-06-30", "subjects_excluded" => 1, "subjects_rolled_back" => 2,
                    "datasets" => [ { "dataset" => "AE", "rows_excluded" => 3, "values_blanked" => 4, "rows_ongoing" => 5, "values_replaced" => 6 } ] }
    }
  end

  def html(m = manifest, lang: "ja") = described_class.html(manifest: m, manifest_sha256: sha, lang:, spec:)
  def text(m = manifest, lang: "ja") = Nokogiri::HTML(html(m, lang:)).at("body").xpath(".//text()").map(&:text).join(" ").gsub(/\s+/, " ")
  def rows(m, section, lang: "ja")
    doc = Nokogiri::HTML(html(m, lang:))
    table = doc.xpath("//h2[normalize-space(.)='#{section}']/following-sibling::*[1][self::table]").first
    table.css("tbody tr, tr").uniq.map { |tr| tr.css("th, td").map { _1.text.gsub(/\s+/, " ").strip } }
  end

  it "manifest のすべてを日本語で読める形にし、日時は出力者のタイムゾーンと UTC を並べる" do
    t = text
    expect(t).to include("出力の記録", "この記録は、同じ出力の manifest.json の中身")
    summary = rows(manifest, "出力の概要").to_h
    expect(summary).to include("出力番号" => "exp_01JREC0000000000000000000", "試験" => "REC-T", "プロトコルの版" => "1.0", "種類" => "データ",
                               "使った spec の版" => "v1.1", "spec の SHA-256" => "cd" * 32,
                               "データの抽出時点" => "2026-12-04 10:23:45（Asia/Tokyo）／ 2026-12-04T01:23:45.678901Z（UTC）",
                               "出力日時" => "2026-12-04 10:24:10（Asia/Tokyo）／ 2026-12-04T01:24:10Z（UTC）",
                               "出力者" => "山田 <花子>（dm.yamada）", "作成したプログラム" => "Exports::Build 1.0.0")
    conditions = rows(manifest, "条件").to_h
    expect(conditions).to include("形式" => "CSV", "ラベルの言語" => "日本語", "文字コード" => "Shift_JIS（cp932）", "施設" => "11, 12",
                                  "カットオフ日" => "2026-06-30", "identifiable の項目の値" => "含まない（列を残して値を空にした）",
                                  "割付群" => "含まない")
    expect(rows(manifest, "ファイル")).to eq([ %w[ファイル 行数 バイト数 SHA-256], [ "csv/wide/AE.csv", "1,234", "56,789", "ef" * 32 ],
                                              [ "README_ja.txt", "0", "900", "01" * 32 ] ])
    warnings = rows(manifest, "警告").drop(1)
    expect(warnings.map { _1[0..2] }).to eq([ [ "csv_unmappable", "csv/wide/AE.csv AETERM", "2" ], [ "cutoff_no_date", "CM", "3" ],
                                              [ "cutoff_partial", "AE", "1" ], [ "cutoff_unmarked", "—", "—" ], [ "future_kind", "—", "5" ] ])
    expect(warnings.map(&:last)).to eq([ "文字コード（Shift_JIS）で書けない字を「?」に置き換えた値の数です。元の値は EDC で確かめてください。",
                                         "日付がないため、カットオフで外さずに含めた行の数です。",
                                         "部分日付で、カットオフの日の前か後か決められないため含めた行の数です。",
                                         "使った spec に基準の日付（cutoff_date）がないため、日付では切っていません。",
                                         "警告の種類 future_kind" ])
    expect(rows(manifest, "値を空にした項目（identifiable）")).to eq([ %w[項目 ラベル], %w[DM.BRTHDAT 生年月日] ])
    expect(rows(manifest, "カットオフ").to_h).to include("カットオフ日" => "2026-06-30", "外した症例（登録日がカットオフの日より後）" => "1",
                                                        "カットオフの時点に戻した症例" => "2")
    expect(t).to include("AE 3 4 5 6")
    expect(rows(manifest, "確かめ方")).to eq([ [ "manifest.json の SHA-256", sha ] ])
    expect(Nokogiri::HTML(html).css("td.cmd").map(&:text)).to eq([ "certutil -hashfile manifest.json SHA256", "shasum -a 256 manifest.json" ])
    expect(t).to include("certutil -hashfile manifest.json SHA256", "shasum -a 256 manifest.json")
    expect(t).not_to include("translation missing")
  end

  it "ラベルの言語が英語なら英語で書く（項目のラベルも英語）" do
    m = manifest.deep_merge("options" => { "label_lang" => "en" })
    t = text(m, lang: "en")
    expect(t).to include("Export record", "How to verify", "SHA-256 of manifest.json")
    expect(rows(m, "Summary", lang: "en").to_h).to include("Kind" => "Data", "Exported by" => "山田 <花子> (dm.yamada)",
                                                           "Data snapshot" => "2026-12-04 10:23:45 (Asia/Tokyo) / 2026-12-04T01:23:45.678901Z (UTC)")
    expect(rows(m, "Conditions", lang: "en").to_h).to include("Label language" => "English", "Sites" => "11, 12", "Cutoff date" => "2026-06-30")
    expect(rows(m, "Items left blank (identifiable)", lang: "en")).to eq([ %w[Item Label], [ "DM.BRTHDAT", "Date of Birth" ] ])
    expect(t).not_to include("translation missing", "出力の記録")
    expect(described_class.file_name("en")).to eq("EXPORT_RECORD_en.pdf")
    expect(described_class.file_name("ja")).to eq("EXPORT_RECORD_ja.pdf")
  end

  it "ダミーデータは条件に症例数・施設数・欠測の割合・シード値を出し、値は伏せていないと書く。値を含めた出力・カットオフのない出力も読める" do
    dummy = manifest.merge("kind" => "dummy", "options" => { "label_lang" => "ja", "encoding" => "utf8", "subjects" => 20, "site_count" => 2,
                                                             "missing_rate" => 5, "seed" => 12_345 },
                           "sites" => nil, "masked_items" => [], "warnings" => []).except("cutoff")
    expect(rows(dummy, "条件").to_h).to include("症例数" => "20", "施設数" => "2", "欠測の割合" => "5%", "シード値" => "12345",
                                               "identifiable の項目の値" => "作り物の値（ダミーデータのため伏せていない）",
                                               "割付群" => "ダミーの群（本当の割付ではない）")
    expect(rows(dummy, "条件").to_h.keys).not_to include("施設", "カットオフ日")
    t = text(dummy)
    expect(t).to include("警告はありません。", "種類 ダミーデータ")
    expect(t).not_to include("外した症例")

    full = manifest.merge("include_identifiable" => true, "masked_items" => [], "sites" => nil,
                          "options" => manifest["options"].except("cutoff")).except("cutoff")
    expect(rows(full, "条件").to_h).to include("施設" => "すべての施設", "カットオフ日" => "なし", "identifiable の項目の値" => "含む（取り扱いに注意）")
    expect(text(full)).to include("この出力は identifiable の項目の値を含みます。")
  end

  it "キーオープン（DS-09 8.1）の後のデータの出力は、割付群を含むと書き、申請と承認の人と日時を出す" do
    ko = manifest.merge("key_open" => { "id" => 3, "requested" => { "login" => "dm.sato", "name" => "佐藤 一郎", "at" => "2026-12-10T00:00:00Z" },
                                        "approved" => { "login" => "lead.ito", "name" => "伊藤 <二郎>", "at" => "2026-12-11T03:04:05Z" } })
    conditions = rows(ko, "条件").to_h
    expect(conditions).to include("割付群" => "含む（キーオープンの後。症例の CSV の ARMCD・ARM・RANDNO・STRAT）",
                                  "キーオープン" => "申請 佐藤 一郎（dm.sato）（2026-12-10 09:00:00（Asia/Tokyo）／ 2026-12-10T00:00:00Z（UTC））・" \
                                                    "承認 伊藤 <二郎>（lead.ito）（2026-12-11 12:04:05（Asia/Tokyo）／ 2026-12-11T03:04:05Z（UTC））")
    expect(html(ko)).not_to include("伊藤 <二郎>")
    expect(rows(manifest, "条件").to_h.keys).not_to include("キーオープン")
    en = ko.deep_merge("options" => { "label_lang" => "en" })
    expect(rows(en, "Conditions", lang: "en").to_h["Key opening"]).to start_with("Requested by 佐藤 一郎 (dm.sato)")
  end

  it "値はすべてエスケープし、ページの上の欄（CSS の文字列）にも引用符・山括弧をそのまま入れない" do
    m = manifest.deep_merge("study" => { "oid" => %(A"B</style><b>) }, "export_number" => "exp_<x>")
    doc = html(m)
    expect(doc).not_to include("<花子>", "<b>", "exp_<x>")
    expect(doc).to include("山田 &lt;花子&gt;")
    style = doc[%r{<style>.*?</style>}m]
    expect(style.scan("</style>").size).to eq(1)
    expect(style[/@top-left \{ content: "([^"]*)"/, 1]).to eq('A\\22 B\\3C /style\\3E \\3C b\\3E ・出力 exp_\\3C x\\3E ')
  end

  it "PDF にする（同梱のフォントで描く）" do
    pdf = described_class.render(manifest:, manifest_sha256: sha, lang: "ja", spec:)
    expect(pdf).to start_with("%PDF-")
    expect(pdf.bytesize).to be > 5_000
  end
  # 記録の出力（15-6）: 条件は種類ごと（施設は施設を選べる種類だけ、絞り込みは監査証跡・アクセスログだけ）、identifiable は
  # 項目の値を出さない種類では「該当なし」。全体（試験 0）は試験・版がない
  it "記録の出力は種類ごとの条件を出し、全体の出力は試験の代わりに「全体」と書く" do
    queries = manifest.merge("kind" => "queries", "options" => { "label_lang" => "ja", "encoding" => "utf8" }, "sites" => [ "11" ],
                             "masked_items" => [], "warnings" => [], "cutoff" => nil).compact
    conditions = rows(queries, "条件").to_h
    expect(conditions).to include("施設" => "11", "identifiable の項目の値" => "該当なし（項目の値を出さない種類）")
    expect(conditions.keys).not_to include("カットオフ日", "入力中のデータ", "絞り込み")

    audit = queries.merge("kind" => "audit_trail", "sites" => nil, "include_identifiable" => true,
                          "options" => { "label_lang" => "ja", "encoding" => "utf8", "subject" => "11-001", "from" => "2026-12-01" })
    conditions = rows(audit, "条件").to_h
    expect(conditions).to include("症例" => "11-001", "開始日" => "2026-12-01", "identifiable の項目の値" => "含む（取り扱いに注意）")
    expect(conditions.keys).not_to include("施設", "カットオフ日")
    expect(rows(audit.merge("options" => { "label_lang" => "ja" }), "条件").to_h).to include("絞り込み" => "なし（すべて）")

    global = audit.merge("kind" => "access_log", "study" => nil, "study_version" => nil, "include_identifiable" => false,
                         "options" => { "label_lang" => "ja", "event" => "login_success" })
    summary = rows(global, "出力の概要").to_h
    expect(summary).to include("試験" => "全体（試験に属さない記録）", "使った spec の版" => "—", "spec の SHA-256" => "—")
    expect(rows(global, "条件").to_h).to include("出来事" => "login_success", "identifiable の項目の値" => "該当なし（項目の値を出さない種類）")
    expect(html(global)).to include('@top-left { content: "全体\\FF08 試験に属さない記録\\FF09 ・出力 exp_01JREC0000000000000000000"') # ページの上（CSS の文字）
  end

  # KRI（15-7）: 条件は施設と、基準日・猶予日数（manifest の kri）。項目の値は出さない
  it "KRI の出力は施設と基準日・猶予日数を条件に出す" do
    kri = manifest.merge("kind" => "kri", "options" => { "label_lang" => "ja", "encoding" => "utf8" }, "sites" => nil, "masked_items" => [],
                         "warnings" => [], "cutoff" => nil, "kri" => { "ref_date" => "2026-12-17", "grace_days" => 7 }).compact
    conditions = rows(kri, "条件").to_h
    expect(conditions).to include("施設" => "すべての施設", "基準日・猶予日数" => "2026-12-17（抽出時点の出力者のタイムゾーンの日付）・7 日",
                                  "identifiable の項目の値" => "該当なし（項目の値を出さない種類）")
    expect(conditions.keys).not_to include("カットオフ日", "入力中のデータ", "絞り込み")
    expect(rows(kri.merge("label_lang" => "en", "options" => { "label_lang" => "en" }), "Conditions", lang: "en").to_h)
      .to include("Reference date and grace period" => "2026-12-17 (the date at the snapshot in the exporter's time zone), 7 days")
  end

  it "割付群の出力（15-8）は施設をすべてと書き、カットオフ・入力中の行を出さず、割付群を含むと書く" do
    rand = manifest.merge("kind" => "rand_assignments", "formats" => %w[csv sas], "options" => { "encoding" => "utf8" }, "sites" => nil,
                          "unblinded" => true, "masked_items" => [], "warnings" => [], "cutoff" => nil).compact
    conditions = rows(rand, "条件").to_h
    expect(conditions).to include("施設" => "すべての施設", "文字コード" => "UTF-8（BOM 付き）", "割付群" => I18n.t("exports.record.unblinded_yes", locale: :ja))
    expect(conditions.keys).not_to include("カットオフ日", "入力中のデータ", "ラベルの言語")
  end
end
