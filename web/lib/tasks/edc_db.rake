# frozen_string_literal: true

# ローカル（開発・テスト）の DB の準備（DS-01 4.1、10.1）
#
#   bin/rails edc:db:setup      … 下の 2 つを development と test に行う（最初に 1 回）
#   bin/rails edc:db:bootstrap  … DB ロールを作り、ローカル用のランダムなパスワードを ~/.pgpass に書く。
#                                  RSpec 用に edc_app へ edc_unblinded を INHERIT FALSE・SET TRUE で付与する（ローカルだけ。下の LOCAL_ROLE_GRANT）
#   bin/rails edc:db:rebuild    … RAILS_ENV の DB を消して作り直し、DDL 01〜14 を edc_migrator で流す
#   bin/rails edc:db:check      … DB が今の DDL から作られているか確かめる
#
# スーパーユーザーの接続は EDC_DB_ADMIN（libpq の接続文字列。既定は "dbname=postgres"＝Unix ソケットで OS の利用者）。
# 本番（RAILS_ENV=production）では動かない。本番の DB ロールとデータベースは 00_bootstrap_roles.sql を手順に沿って流す。

require "pg"
require "securerandom"
require Rails.root.join("lib/edc/ddl").to_s

module EdcDbTasks
  LOGIN_ROLES = %w[edc_migrator edc_app edc_unblinded edc_queue].freeze
  PGPASS_HOSTS = %w[127.0.0.1 localhost].freeze
  # RSpec は非盲検の処理を主の接続の SET LOCAL ROLE edc_unblinded で試す（テストのトランザクションの中のデータを見るため。
  # config/database.yml の unblinded）。INHERIT FALSE なので、SET ROLE しなければ edc_app は非盲検の表を読めない（DDL のとおり）。
  # 本番の 00_bootstrap_roles.sql には入れない（IQ で edc_app が edc_unblinded のメンバーでないことを確かめる。DS-14）
  LOCAL_ROLE_GRANT = "GRANT edc_unblinded TO edc_app WITH INHERIT FALSE, SET TRUE"

  module_function

  def refuse_production!
    abort "本番では使えません（00_bootstrap_roles.sql を手順に沿って流してください）" if Rails.env.production?
  end

  def admin
    @admin ||= PG.connect(ENV.fetch("EDC_DB_ADMIN", "dbname=postgres")).tap do |c|
      c.set_notice_processor { |_| } # 「既にメンバーです」などの NOTICE を出さない
      su = c.exec("SELECT rolsuper FROM pg_roles WHERE rolname = current_user").getvalue(0, 0)
      abort "EDC_DB_ADMIN はスーパーユーザーで接続してください" unless su == "t"
    end
  end

  # 00_bootstrap_roles.sql を文に分ける（コメント行を除き ; で区切る。関数の本体を含まない単純なファイル）
  def bootstrap_statements
    body = File.read(Edc::Ddl.bootstrap_file, encoding: "UTF-8").lines.reject { |l| l.lstrip.start_with?("--") }.join
    body.split(";").map(&:strip).reject(&:empty?)
  end

  def database_statement?(sql) = sql.match?(/\bDATABASE edc\b/)

  def role_exists?(name)
    admin.exec_params("SELECT 1 FROM pg_roles WHERE rolname = $1", [ name ]).ntuples.positive?
  end

  def pgpass_path = File.join(Dir.home, ".pgpass")

  def pgpass_lines = File.exist?(pgpass_path) ? File.readlines(pgpass_path, chomp: true) : []

  def pgpass_password(role)
    line = pgpass_lines.find { |l| l.start_with?("127.0.0.1:") && l.split(":")[3] == role }
    line&.split(":", 5)&.last
  end

  def bootstrap!
    refuse_production!
    bootstrap_statements.each do |sql|
      next if database_statement?(sql)
      if (m = sql.match(/\ACREATE ROLE (\w+)/))
        next if role_exists?(m[1])
      end
      admin.exec(sql)
    end
    admin.exec(LOCAL_ROLE_GRANT)
    port = ENV.fetch("EDC_DB_PORT", "5432")
    passwords = LOGIN_ROLES.to_h { |r| [ r, pgpass_password(r) || SecureRandom.alphanumeric(32) ] }
    passwords.each { |role, pw| admin.exec("ALTER ROLE #{admin.quote_ident(role)} PASSWORD #{admin.escape_literal(pw)}") }
    kept = pgpass_lines.reject { |l| PGPASS_HOSTS.any? { |h| l.start_with?("#{h}:") } && LOGIN_ROLES.include?(l.split(":")[3]) }
    added = passwords.flat_map { |role, pw| PGPASS_HOSTS.map { |h| "#{h}:#{port}:*:#{role}:#{pw}" } }
    File.write(pgpass_path, (kept + added).join("\n") + "\n", perm: 0o600)
    File.chmod(0o600, pgpass_path)
    puts "DB ロール: #{(%w[edc_owner] + LOGIN_ROLES).join('・')}。パスワードは #{pgpass_path} に書きました"
  end

  def database_name
    ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: "primary", include_hidden: true).database
  end

  def rebuild!
    refuse_production!
    name = database_name
    qi = admin.quote_ident(name)
    admin.exec("DROP DATABASE IF EXISTS #{qi} WITH (FORCE)")
    stmts = bootstrap_statements.select { |s| database_statement?(s) }
    abort "00_bootstrap_roles.sql のデータベースの文が想定（4 文）と違います: #{stmts.size} 文" unless stmts.size == 4
    stmts.each { |s| admin.exec(s.gsub(/\bDATABASE edc\b/, "DATABASE #{qi}")) }
    puts "データベース #{name} を作りました（所有者 edc_owner、照合順序 C）。DDL を流します"
  end
end

namespace :edc do
  namespace :db do
    desc "DB ロールを作り、ローカル用のパスワードを ~/.pgpass に書く（ローカル専用）"
    task bootstrap: :environment do
      EdcDbTasks.bootstrap!
    end

    desc "RAILS_ENV の DB を作り直し、DDL 01〜14 を edc_migrator で流す（ローカル専用）"
    task rebuild: :environment do
      EdcDbTasks.rebuild!
      Rake::Task["db:migrate"].invoke
      Rake::Task["edc:db:check"].invoke
    end

    desc "DB が今の DDL から作られているか確かめる"
    task check: :environment do
      reason = Edc::Ddl.stale_reason(ActiveRecord::Base.connection)
      abort reason if reason
      puts "DB #{EdcDbTasks.database_name} は今の DDL（SHA-256 #{Edc::Ddl.digest[0, 12]}…）から作られています"
    end

    desc "development と test の DB を準備する（bootstrap と rebuild）"
    task setup: :environment do
      EdcDbTasks.bootstrap!
      %w[development test].each do |env|
        sh({ "RAILS_ENV" => env }, "bin/rails", "edc:db:rebuild")
      end
    end
  end
end
