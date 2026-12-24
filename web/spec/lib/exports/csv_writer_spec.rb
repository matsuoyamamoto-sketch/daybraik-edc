# frozen_string_literal: true

require "rails_helper"

# 出力の CSV の 1 ファイル（DS-12 4.4・決定 21）: RFC 4180 の引用符、CRLF、UTF-8 は BOM 付き、Shift_JIS（cp932）は BOM なしで
# ない字を ? にして列ごとに数える、JIS と CP932 で違う字の置き換え、= で始まる値をそのまま書く、行数・大きさ・ハッシュ
RSpec.describe Exports::CsvWriter do
  let(:dir) { Pathname(Dir.mktmpdir("csv-writer-")) }
  let(:path) { dir.join("x.csv") }

  after { FileUtils.rm_rf(dir) }

  def write(encoding, rows, header: %w[A B])
    w = described_class.new(path, header, encoding:)
    rows.each { w << _1 }
    [ w.close, w, File.binread(path) ]
  end

  it "UTF-8 は BOM 付き・CRLF。カンマ・引用符・改行を含む値だけを引用符で囲み、= で始まる値はそのまま書く" do
    out, _w, bytes = write("utf8", [ [ "a,b", "say \"hi\"" ], [ "1\n2", nil ], [ "=SUM(A1)", "頭痛" ] ])
    expect(bytes).to start_with("\u{FEFF}".b)
    expect(bytes.force_encoding("UTF-8").delete_prefix("\u{FEFF}"))
      .to eq("A,B\r\n\"a,b\",\"say \"\"hi\"\"\"\r\n\"1\n2\",\r\n=SUM(A1),頭痛\r\n")
    expect(out).to eq(rows: 3, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
  end

  it "Shift_JIS は BOM なしで、JIS と CP932 で違う字を CP932 の字にし、ない字は ? にして列ごとに数える" do
    out, w, bytes = write("cp932", [ [ "1〜2", "😀" ], [ "髙橋−①", "a😀b😀" ] ])
    expect(bytes).not_to start_with("\u{FEFF}".b)
    expect(bytes.force_encoding(Encoding::Windows_31J).encode("UTF-8")).to eq("A,B\r\n1～2,?\r\n髙橋－①,a?b?\r\n")
    expect(w.unmappable).to eq("B" => 3)
    expect(out[:rows]).to eq(2)
  end

  it "列の数が違う行と、知らない文字コードは受け付けない" do
    w = described_class.new(path, %w[A B], encoding: "utf8")
    expect { w << [ "1" ] }.to raise_error(ArgumentError, /列の数/)
    w.close
    expect { described_class.new(path, %w[A], encoding: "latin1") }.to raise_error(ArgumentError)
  end
end
