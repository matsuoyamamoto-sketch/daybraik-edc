# frozen_string_literal: true

require "digest"
require "fileutils"

module Exports
  # SAS の読込プログラム（DS-12 4.6・決定 3。2026-12-14 のユーザーの決定で XPORT をやめ、読込プログラムだけにした）。
  # 形式に SAS を選ぶと、zip の sas/ に read_<試験 OID>.sas と formats.sas を置く。read_ を SAS で実行すると、zip を展開した
  # フォルダの sasdata/ に、横持ちの各データセットと SUBJECTS の sas7bdat と、コードリストの書式のカタログ（formats.sas7bcat）ができる。
  # - 文字コードは出力と同じ: UTF-8 の出力は UTF-8 の SAS、Shift_JIS の出力は日本語の SAS（SYSENCODING が shift-jis）で動かす。
  #   違えば最初に止める（%abort cancel）。CSV は INFILE の encoding= で読む（2026-12-14 に SAS 9.4 で両方を確かめた）
  # - 変数の名前・型・長さ（バイト）は COLUMNS.csv と同じ。ラベルは 256 バイトまで（超えれば文字の境界で切り、警告 sas_label_truncated）。
  #   選択肢（単一選択）の項目に書式を付ける。日付・日時は文字のまま。縦持ちはない。メタデータの CSV は読まない（プログラムに書き込む）
  # - プログラムのファイルも出力の文字コードで書く（BOM なし。Shift_JIS にない字は ? にして警告 sas_unmappable）。
  #   文字列は一重引用符で囲む（マクロの & % を解かない）
  #
  # - 割付群の出力（15-8）は meta: false（csv/meta/ がない。列の説明は README_ja.txt。選択肢の書式もない）
  #
  #   SasProgram.new(layout:, codelists:, study_oid:, folder:, number:, snapshot:, version:, encoding:, lang:).write(dir)
  #   # => [{ path: "sas/read_EX-001.sas", rows: 0, bytes:, sha256: }, { path: "sas/formats.sas", ... }]、警告は #warnings
  class SasProgram
    LABEL_MAX = 256
    LIBRARY = "edcdata"
    SESSION = { "utf8" => "UTF-8", "cp932" => "SHIFT-JIS" }.freeze
    INFILE = { "utf8" => "utf-8", "cp932" => "shift-jis" }.freeze
    LRECL = 10_000_000

    attr_reader :warnings

    def initialize(layout:, codelists:, study_oid:, folder:, number:, snapshot:, version:, encoding:, lang:, meta: true)
      @layout = layout
      @meta = meta
      @codelists = Array(codelists)
      @study_oid = study_oid
      @folder = folder
      @number = number
      @snapshot = snapshot
      @version = version
      @encoding = encoding
      @lang = lang
      @warnings = []
    end

    def self.file_name(study_oid) = "sas/read_#{study_oid.to_s.gsub(/[^A-Za-z0-9_.-]/, '_')}.sas"

    def write(dir)
      [ put(dir, self.class.file_name(@study_oid), read_program), put(dir, "sas/formats.sas", formats_program) ]
    end

    private

    def put(dir, path, text)
      unmappable = 0
      bytes = CsvWriter.encoded(text.gsub("\n", "\r\n"), @encoding) { unmappable += 1 }
      @warnings << { "kind" => "sas_unmappable", "file" => path, "count" => unmappable } if unmappable.positive?
      full = Pathname(dir).join(path)
      FileUtils.mkdir_p(full.dirname)
      File.binwrite(full, bytes)
      { path:, rows: 0, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes) }
    end

    def session = SESSION.fetch(@encoding)
    def encoding_name = @encoding == "cp932" ? "Shift_JIS" : "UTF-8"

    def read_program
      <<~SAS
        /* ====================================================================
           EDC の出力の読込プログラム（DS-12 4.6）
           試験: #{@study_oid}   出力番号: #{@number}   使った spec の版: #{@version}
           データの抽出時点（UTC）: #{@snapshot}
           文字コード: #{encoding_name}。#{encoding_name == 'UTF-8' ? 'SAS を UTF-8（Unicode サポート）で起動して' : '日本語の SAS（文字コード shift-jis）で'}実行してください。
           使い方:
             1. zip を展開する。
             2. 下の %let path= を、展開したフォルダ（csv と sas のフォルダがある所）に書き換える。
             3. このプログラムを実行すると、path の下の sasdata フォルダ（なければ作る）に、
                データセットの sas7bdat と、選択肢の書式のカタログ formats.sas7bcat ができる。
           データセット: #{@layout.map { _1[:name] }.join(' ')}
           #{@meta ? '変数の名前・型・長さ・ラベルは csv/meta/COLUMNS.csv と同じです（ラベルは 256 バイトまで）。' : '変数の名前とラベルは README_ja.txt の「■ 列」と同じです（ラベルは 256 バイトまで）。'}
           #{@meta ? '日付・日時は文字のままです（部分日付 2026-05 なども入力したとおり）。選択肢の項目には書式を付けています。' : '日付は文字のままです。'}
           ==================================================================== */
        %let path = C:\\EDC\\#{@folder};

        %macro edc_check_encoding;
          %if %qupcase(&sysencoding.) ne %str(#{session}) %then %do;
            %put ERROR: This export is #{encoding_name}. Run this program in a SAS session with the #{session.downcase} encoding (current: &sysencoding.).;
            %put ERROR: この出力の文字コードは #{encoding_name} です。SAS の文字コードが #{session.downcase} のセッションで実行してください（今: &sysencoding.）。;
            %abort cancel;
          %end;
        %mend edc_check_encoding;
        %edc_check_encoding

        options dlcreatedir;
        libname #{LIBRARY} "&path/sasdata";
        %include "&path/sas/formats.sas";
        options fmtsearch=(#{LIBRARY}.formats work library);

        #{@layout.map { dataset_step(_1) }.join("\n")}
        libname #{LIBRARY} clear;
      SAS
    end

    def dataset_step(ds)
      cols = ds[:columns]
      formats = cols.select { _1[:format] }
      lines = []
      lines << "data #{LIBRARY}.#{ds[:name]} (label=#{quote(label(ds[:label], ds[:name]))});"
      lines << "  infile \"&path/#{ds[:path]}\" encoding=\"#{INFILE.fetch(@encoding)}\" dsd firstobs=2 termstr=crlf truncover lrecl=#{LRECL};"
      lines << "  length"
      cols.each { |c| lines << "    #{c[:name]} #{c[:type] == 'num' ? '8' : "$#{[ c[:length], 1 ].max}"}" }
      lines << "  ;"
      if formats.any?
        lines << "  format"
        formats.each { |c| lines << "    #{c[:name]} #{c[:format]}." }
        lines << "  ;"
      end
      lines << "  label"
      cols.each { |c| lines << "    #{c[:name]} = #{quote(label(c[:label], "#{ds[:name]}.#{c[:name]}"))}" }
      lines << "  ;"
      lines << "  input"
      cols.each { |c| lines << "    #{c[:name]}#{c[:type] == 'num' ? '' : ' $'}" }
      lines << "  ;"
      lines << "run;"
      "#{lines.join("\n")}\n"
    end

    def formats_program
      values = @codelists.filter_map do |cl|
        items = Array(cl["items"])
        next if items.empty?

        numeric = cl["data_type"] == "integer"
        name = format_name(cl["oid"], numeric)
        body = items.map { |it| "    #{numeric ? it['code'].to_s : quote(it['code'].to_s)} = #{quote(text(it['decode']))}" }
        "  value #{name}\n#{body.join("\n")}\n  ;"
      end
      <<~SAS
        /* EDC の出力の書式（DS-12 4.6）。read_ のプログラムが %include し、選択肢の項目に付ける。ラベルの言語: #{@lang == 'en' ? '英語' : '日本語'} */
        proc format library=#{LIBRARY};
        #{values.join("\n")}
        run;
      SAS
    end

    # export_columns の sas_format と同じ名前（6.4）。文字のコードリストは $ を付ける
    def format_name(oid, numeric)
      base = oid.to_s.delete_prefix("CL.")
      name = "CL#{base}#{base.match?(/[0-9]\z/) ? 'F' : ''}"
      numeric ? name : "$#{name}"
    end

    # ラベルは出力の文字コードで 256 バイトまで（文字の境界で切る）
    def label(text, where)
      s = text.to_s
      return s if CsvWriter.encoded(s, @encoding).bytesize <= LABEL_MAX

      out = +""
      s.each_char do |ch|
        break if CsvWriter.encoded(out + ch, @encoding).bytesize > LABEL_MAX

        out << ch
      end
      @warnings << { "kind" => "sas_label_truncated", "column" => where, "count" => 1 }
      out
    end

    def quote(s) = "'#{s.to_s.gsub("'", "''").gsub(/[\r\n]+/, ' ')}'"

    def text(value)
      return value if value.is_a?(String)
      return Localized.first_text(value, @lang) if value.is_a?(Hash)

      value.to_s
    end
  end
end
