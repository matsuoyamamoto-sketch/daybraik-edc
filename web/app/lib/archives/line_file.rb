# frozen_string_literal: true

require "fileutils"

module Archives
  # DB が返す行の文字列（列 line）を、1 行ずつ（LF）ファイルに書き、要約値（DS-13 7.3）を計算する。盲検の部分・非盲検の部分・追補が使う。
  # 行は DB のカーソルで読み、メモリにためない
  #
  #   LineFile.write(conn, sql, binds, path)   # => [{ "rows" => n, "sha256" => "…" }, 最後の行（なければ nil）]
  module LineFile
    module_function

    def write(conn, sql, binds, path)
      FileUtils.mkdir_p(path.dirname)
      digest = Digest.new
      last = nil
      File.open(path, "wb") do |io|
        Db::Cursor.new(conn, sql, "Archives", binds).each do |row|
          last = row["line"]
          io.write(last, "\n")
          digest << last
        end
      end
      [ digest.result, last ]
    end
  end
end
