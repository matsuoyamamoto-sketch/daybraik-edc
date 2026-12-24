# frozen_string_literal: true

require "rails_helper"

# SAS の読込プログラム（DS-12 4.6・決定 3。2026-12-14 のユーザーの決定で XPORT をやめて読込プログラムだけにした）:
# 出力の文字コードの SAS で、横持ちの各データセットと SUBJECTS を sas7bdat にし、選択肢の書式を作って付ける。日付は文字のまま
RSpec.describe Exports::SasProgram do
  let(:layout) do
    [
      { name: "DM", path: "csv/wide/DM.csv", label: "人口統計",
        columns: [ { name: "STUDYID", label: "試験 ID", type: "char", length: 6, format: nil },
                   { name: "VISITNUM", label: "Visit 番号", type: "num", length: 8, format: nil },
                   { name: "BRTHDAT", label: "生年月日", type: "char", length: 10, format: nil },
                   { name: "SEX", label: "性別", type: "char", length: 1, format: "$CLSEX" },
                   { name: "ECOG", label: "O'Brien の PS", type: "num", length: 8, format: "CLECOG" },
                   { name: "NOTE", label: "備考 &x %y", type: "char", length: 300, format: nil } ] },
      { name: "SUBJECTS", path: "csv/wide/SUBJECTS.csv", label: "症例",
        columns: [ { name: "SUBJID", label: "症例番号", type: "char", length: 20, format: nil } ] }
    ]
  end
  let(:codelists) do
    [ { "oid" => "CL.SEX", "data_type" => "text", "items" => [ { "code" => "M", "decode" => { "ja" => "男性", "en" => "Male" } },
                                                              { "code" => "F", "decode" => { "ja" => "女性", "en" => "Female" } } ] },
      { "oid" => "CL.ECOG", "data_type" => "integer", "items" => [ { "code" => 0, "decode" => "症状なし" }, { "code" => 1, "decode" => "軽い症状" } ] },
      { "oid" => "CL.NY2", "data_type" => "text", "items" => [ { "code" => "Y", "decode" => "はい" } ] } ]
  end

  def program(encoding: "utf8", lang: "ja", layout: self.layout)
    described_class.new(layout:, codelists:, study_oid: "EX-001", folder: "EX-001_data_20261214T010003Z", number: "exp_01JX",
                        snapshot: "2026-12-14T01:00:03.123456Z", version: "v1.1", encoding:, lang:)
  end

  def files(prog)
    Dir.mktmpdir do |dir|
      entries = prog.write(dir)
      [ entries, entries.to_h { [ _1[:path], File.binread(File.join(dir, _1[:path])) ] } ]
    end
  end

  it "UTF-8 の出力: 文字コードを確かめ、sasdata に各データセットを INFILE で読み、長さ・書式・ラベル・型をそろえる" do
    prog = program
    entries, out = files(prog)
    expect(entries.map { _1[:path] }).to eq([ "sas/read_EX-001.sas", "sas/formats.sas" ])
    entries.each { |e| expect(e).to include(rows: 0, bytes: out[e[:path]].bytesize, sha256: Digest::SHA256.hexdigest(out[e[:path]])) }
    read = out["sas/read_EX-001.sas"]
    expect(read).not_to start_with("\u{FEFF}".b) # BOM なし
    expect(read.scan("\r\n").size).to eq(read.scan("\n").size) # 改行は CRLF
    text = read.force_encoding("UTF-8")
    expect(text).to include("試験: EX-001   出力番号: exp_01JX   使った spec の版: v1.1", "%let path = C:\\EDC\\EX-001_data_20261214T010003Z;",
                            "%if %qupcase(&sysencoding.) ne %str(UTF-8) %then %do;", "%abort cancel;",
                            "(current: &sysencoding.).;", "（今: &sysencoding.）。;", # 点で終える（全角の括弧を名前に読まない）
                            "libname edcdata \"&path/sasdata\";", "%include \"&path/sas/formats.sas\";",
                            "options fmtsearch=(edcdata.formats work library);", "データセット: DM SUBJECTS")
    dm = text[/data edcdata\.DM .*?run;/m]
    expect(dm).to start_with("data edcdata.DM (label='人口統計');")
    expect(dm).to include("infile \"&path/csv/wide/DM.csv\" encoding=\"utf-8\" dsd firstobs=2 termstr=crlf truncover lrecl=10000000;")
    expect(dm[/length\r\n(.*?)\r\n  ;/m, 1].split("\r\n").map(&:strip))
      .to eq([ "STUDYID $6", "VISITNUM 8", "BRTHDAT $10", "SEX $1", "ECOG 8", "NOTE $300" ]) # 日付は文字のまま
    expect(dm[/format\r\n(.*?)\r\n  ;/m, 1].split("\r\n").map(&:strip)).to eq([ "SEX $CLSEX.", "ECOG CLECOG." ])
    expect(dm).to include("ECOG = 'O''Brien の PS'", "NOTE = '備考 &x %y'") # 一重引用符（& % を解かない）
    expect(dm[/input\r\n(.*?)\r\n  ;/m, 1].split("\r\n").map(&:strip)).to eq([ "STUDYID $", "VISITNUM", "BRTHDAT $", "SEX $", "ECOG", "NOTE $" ])
    expect(text).to include("data edcdata.SUBJECTS (label='症例');", "infile \"&path/csv/wide/SUBJECTS.csv\"")
    expect(text).to end_with("libname edcdata clear;\r\n")

    fmt = out["sas/formats.sas"].force_encoding("UTF-8")
    expect(fmt).to include("proc format library=edcdata;", "  value $CLSEX\r\n    'M' = '男性'\r\n    'F' = '女性'\r\n  ;",
                           "  value CLECOG\r\n    0 = '症状なし'\r\n    1 = '軽い症状'\r\n  ;", "  value $CLNY2F\r\n    'Y' = 'はい'", "run;")
    expect(prog.warnings).to eq([])
  end

  it "Shift_JIS の出力: プログラムも Shift_JIS で書き、日本語の SAS（shift-jis）で読む。書けない字は ? にして警告する。英語のラベル" do
    lay = layout.deep_dup.tap { _1[0][:columns][2][:label] = "生年月日 🙂" }
    prog = program(encoding: "cp932", lang: "en", layout: lay)
    _entries, out = files(prog)
    text = out["sas/read_EX-001.sas"].force_encoding(Encoding::Windows_31J)
    expect(text).to be_valid_encoding
    text = text.encode("UTF-8")
    expect(text).to include("%if %qupcase(&sysencoding.) ne %str(SHIFT-JIS) %then %do;", "encoding=\"shift-jis\"", "日本語の SAS（文字コード shift-jis）",
                            "BRTHDAT = '生年月日 ?'")
    expect(out["sas/formats.sas"].force_encoding(Encoding::Windows_31J).encode("UTF-8")).to include("'M' = 'Male'", "'F' = 'Female'", "0 = '症状なし'")
    expect(prog.warnings).to eq([ { "kind" => "sas_unmappable", "file" => "sas/read_EX-001.sas", "count" => 1 } ])
  end

  it "ラベルは出力の文字コードで 256 バイトまで（文字の境界で切る）にし、切った数を警告する" do
    lay = layout.deep_dup.tap { _1[0][:columns][5][:label] = "あ" * 100 } # UTF-8 は 300 バイト、Shift_JIS は 200 バイト
    prog = program(layout: lay)
    _e, out = files(prog)
    label = out["sas/read_EX-001.sas"].force_encoding("UTF-8")[/NOTE = '(.*?)'/, 1]
    expect(label).to eq("あ" * 85) # 255 バイト
    expect(prog.warnings).to eq([ { "kind" => "sas_label_truncated", "column" => "DM.NOTE", "count" => 1 } ])

    sj = program(encoding: "cp932", layout: lay)
    files(sj)
    expect(sj.warnings).to eq([])
  end
end
