# frozen_string_literal: true

require "digest"

module Exports
  # 出力の CSV の 1 ファイル（DS-12 4.4）。RFC 4180（カンマ・引用符・改行を含む値だけを引用符で囲む）、改行は CRLF、1 行目は列名。
  # 文字コードは依頼の encoding（決定 21）: utf8 は BOM 付き、cp932（Shift_JIS）は BOM なし。Shift_JIS にない文字は ? に置き換え、
  # 列ごとの数を unmappable に数える（manifest の警告 csv_unmappable）。JIS と CP932 で違う字（〜 − ‖ ¢ £ ¬ —）は CP932 の字にする。
  # 解析用のデータは入力したとおりに書く（= + - @ で始まる値に ' を付けない。2026-12-14 のユーザーの決定。README に Excel の注意）
  #
  #   w = CsvWriter.new(path, %w[STUDYID SUBJID], encoding: "cp932")
  #   w << ["EX-001", "001"]
  #   w.close   # => { rows: 1, bytes: 30, sha256: "…" }
  class CsvWriter
    BOM = "\u{FEFF}"
    QUOTE = /[",\r\n]/
    CP932_FIXES = { "〜" => "～", "−" => "－", "‖" => "∥", "¢" => "￠", "£" => "￡",
                    "¬" => "￢", "—" => "―" }.freeze
    CP932_FIX_RE = Regexp.union(CP932_FIXES.keys)

    attr_reader :header, :rows, :unmappable

    # 文字を依頼の文字コードのバイト列にする（SAS の読込プログラム・長さの計算も使う）。cp932 は JIS と違う字を CP932 の字に直し、
    # ない字は ? にしてブロックを呼ぶ
    def self.encoded(text, encoding, &on_unmappable)
      return text.to_s.encode(Encoding::UTF_8).b unless encoding == "cp932"

      text.to_s.gsub(CP932_FIX_RE, CP932_FIXES).encode(Encoding::Windows_31J, invalid: :replace, replace: "?", fallback: lambda { |_c|
        on_unmappable&.call
        "?"
      }).b
    end

    def initialize(path, header, encoding:)
      raise ArgumentError, "encoding は #{Settings::ENCODINGS.join('・')} です" unless Settings::ENCODINGS.include?(encoding)

      @header = header
      @cp932 = encoding == "cp932"
      @rows = 0
      @unmappable = Hash.new(0)
      @digest = Digest::SHA256.new
      @bytes = 0
      @io = File.open(path, "wb")
      emit(BOM.b) unless @cp932
      emit(line(header))
    end

    def <<(row)
      raise ArgumentError, "列の数が違います（#{row.size} / #{@header.size}）" unless row.size == @header.size

      emit(line(row))
      @rows += 1
      self
    end

    def close
      @io.close
      { rows: @rows, bytes: @bytes, sha256: @digest.hexdigest }
    end

    private

    def emit(bytes)
      @io.write(bytes)
      @digest.update(bytes)
      @bytes += bytes.bytesize
    end

    def line(row)
      text = row.each_with_index.map { |v, i| cell(v, i) }.join(",") << "\r\n"
      @cp932 ? text : text.b
    end

    def cell(value, index)
      s = value.nil? ? +"" : value.to_s.dup
      s = encode_cp932(s, index) if @cp932
      return s unless s.match?(QUOTE)

      "\"#{s.gsub('"', '""')}\""
    end

    def encode_cp932(s, index)
      self.class.encoded(s, "cp932") { @unmappable[@header[index]] += 1 }.force_encoding(Encoding::Windows_31J)
    end
  end
end
