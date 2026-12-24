# frozen_string_literal: true

require Rails.root.join("lib/edc/ddl").to_s

# 基準のマイグレーション: 詳細設計の DDL 01〜14 を番号の順に流す（DS-01 10.1）
# edc_migrator で接続し、SET ROLE edc_owner の下で実行する（config/database.yml の migrator）。
# 流した DDL の SHA-256 をデータベースのコメントに残す（Edc::Ddl.stale_reason で古い DB を検出する）。
class BaselineDdl < ActiveRecord::Migration[8.1]
  def up
    Edc::Ddl.schema_files.each do |file|
      say_with_time(file.basename.to_s) do
        connection.execute(Edc::Ddl.sql_for_migration(file)) # SQL の全文を画面に出さない（migration の execute は出す）
      end
    end
    Edc::Ddl.record_digest!(connection)
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "DB を作り直してください（bin/rails edc:db:rebuild）"
  end
end
