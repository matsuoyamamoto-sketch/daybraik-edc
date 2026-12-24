# frozen_string_literal: true

module Db
  # 大きな問い合わせの行を、DB のカーソルで少しずつ読む（出力・アーカイブのワーカー。DS-12 5 章・DS-13 7.1。2026-12-23）。
  # 全件をメモリに置かないため、行が何件あっても使うメモリはほぼ同じ。並び・抽出時点は 1 回の問い合わせと同じ（途中の書き込みは見えない）。
  #
  #   Db::Cursor.new(conn, "SELECT * FROM export_item_rows($1, $2)", "Exports", [ job_id, form_oid ]).each { |row| ... }
  #
  # - Db::Scope の中で使う（カーソルはトランザクションの中だけ）。行は select_all と同じ形（列名 → 型を直した値の Hash）
  # - each を呼ぶたびに問い合わせる。行のブロックの中で、同じ接続のほかの問い合わせもできる
  # - 上限時間（statement_timeout）は 1 回の読み取りごとにかかる
  class Cursor
    include Enumerable

    BATCH = 2_000

    def initialize(conn, sql, name = "Cursor", binds = [], batch: BATCH)
      @conn = conn
      @sql = sql
      @name = name
      @binds = binds
      @batch = batch
    end

    def each(&block)
      return enum_for(:each) unless block

      cursor = "edc_cursor_#{SecureRandom.hex(6)}"
      failed = false
      @conn.exec_query("DECLARE #{cursor} NO SCROLL CURSOR FOR #{@sql}", @name, @binds)
      begin
        loop do
          # 毎回同じ文なので、クエリキャッシュから前の行が返らないようにする
          rows = @conn.uncached { @conn.select_all("FETCH FORWARD #{@batch} FROM #{cursor}", @name) }
          rows.each(&block)
          break if rows.length < @batch
        end
      rescue StandardError
        failed = true # DB の誤りの後は CLOSE も失敗し、元の誤りを隠す。カーソルはトランザクションの終わりに消える
        raise
      ensure
        @conn.exec_query("CLOSE #{cursor}", @name) unless failed
      end
      self
    end
  end
end
