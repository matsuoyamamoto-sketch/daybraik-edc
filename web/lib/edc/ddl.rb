# frozen_string_literal: true

require "digest"

module Edc
  # 詳細設計の DDL（design/detailed/ddl）を Rails から使う（DS-01 10.1）
  #
  # - 00_bootstrap_roles.sql … DB ロールとデータベースの作成。スーパーユーザーで実行する（edc:db:bootstrap）。
  # - 01〜14 … 表・関数・RLS。基準のマイグレーション（db/migrate/*_baseline_ddl.rb）が edc_migrator で流す。
  #
  # 試作の間は、DDL の変更は design/detailed/ddl に入れ（DDL のテストで確かめる）、DB を作り直す（edc:db:rebuild）。
  # 本番の DB ができた後は、基準の DDL を固定し、変更は新しいマイグレーションに書く。
  # DB を作った時点の DDL の SHA-256 をデータベースのコメントに残し、DDL が変わったのに DB が古いままなら検出する。
  module Ddl
    # 各ファイルの 1 行ずつの制御文。マイグレーションのトランザクションの中で流すため外す
    # （SET ROLE edc_owner は残す。migrator の接続は既に edc_owner で、同じ値を設定するだけ）
    STRIP_LINES = [ "\\set ON_ERROR_STOP on", "BEGIN;", "COMMIT;", "RESET ROLE;" ].freeze
    DIGEST_PREFIX = "edc-ddl-sha256:"

    module_function

    def dir
      Pathname.new(ENV.fetch("EDC_DDL_DIR") { Rails.root.join("..", "design", "detailed", "ddl").to_s }).expand_path
    end

    def bootstrap_file = dir.join("00_bootstrap_roles.sql")

    # 01〜14（番号の順）
    def schema_files
      files = dir.glob("[0-9][0-9]_*.sql").sort.reject { |f| f.basename.to_s.start_with?("00_") }
      raise "DDL が見つかりません: #{dir}" if files.empty?
      files
    end

    # マイグレーションで流す SQL。制御文がちょうど 1 回ずつあることを確かめてから外す（DDL の形が変わったら止める）
    def sql_for_migration(file)
      lines = File.read(file, encoding: "UTF-8").lines
      STRIP_LINES.each do |s|
        n = lines.count { |l| l.chomp == s }
        raise "#{file.basename}: 「#{s}」が #{n} 行あります（1 行を想定）" unless n == 1
      end
      lines.reject { |l| STRIP_LINES.include?(l.chomp) }.join
    end

    # 01〜14 の内容（ファイル名を含む）の SHA-256
    def digest
      sha = Digest::SHA256.new
      schema_files.each do |f|
        sha << f.basename.to_s << "\0" << File.binread(f) << "\0"
      end
      sha.hexdigest
    end

    # DB を作った時点の DDL の SHA-256（データベースのコメントから読む。どのロールでも読める）
    def recorded_digest(connection)
      comment = connection.select_value(<<~SQL.squish, "Edc::Ddl")
        SELECT shobj_description(d.oid, 'pg_database') FROM pg_database d WHERE d.datname = current_database()
      SQL
      comment.to_s[/#{DIGEST_PREFIX}([0-9a-f]{64})/o, 1]
    end

    def record_digest!(connection)
      connection.execute(<<~SQL)
        DO $$ BEGIN
          EXECUTE format('COMMENT ON DATABASE %I IS %L', current_database(), '#{DIGEST_PREFIX}#{digest}');
        END $$;
      SQL
    end

    # DB が今の DDL から作られていなければ、理由の文を返す（一致すれば nil）
    def stale_reason(connection)
      recorded = recorded_digest(connection)
      return "DB に DDL の記録がありません（bin/rails edc:db:rebuild で作り直してください）" if recorded.nil?
      return nil if recorded == digest

      "DDL（#{dir}）が DB を作った後に変わりました（bin/rails edc:db:rebuild で作り直してください）"
    end
  end
end
