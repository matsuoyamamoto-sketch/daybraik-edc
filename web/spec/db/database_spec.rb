# frozen_string_literal: true

require "rails_helper"

# DB の接続と、DDL から作った DB の前提（DS-01 4.1・4.2・10.1）
RSpec.describe "データベース" do
  it "アプリは edc_app（RLS を回避できない）で接続する", urs: "URS-SEC-006" do
    expect(sql_value("SELECT current_user")).to eq("edc_app")
    expect(sql_value("SELECT rolbypassrls OR rolsuper FROM pg_roles WHERE rolname = current_user")).to be(false)
  end

  it "DB は今の DDL（design/detailed/ddl の 01〜14）から作られている" do
    expect(Edc::Ddl.stale_reason(ApplicationRecord.lease_connection)).to be_nil
    expect(Edc::Ddl.schema_files.map { _1.basename.to_s.first(2) }).to eq(%w[01 02 03 04 05 06 07 08 09 10 11 12 13 14])
  end

  it "表と関数の所有者は edc_owner（マイグレーションは edc_migrator が SET ROLE edc_owner で流した）" do
    owners = sql_value(<<~SQL.squish)
      SELECT array_agg(DISTINCT r.rolname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_roles r ON r.oid = c.relowner WHERE n.nspname IN ('public', 'unblinded', 'archive') AND c.relkind IN ('r', 'p', 'v')
    SQL
    expect(owners).to eq("{edc_owner}")
  end

  it "Rails からも監査証跡の表には直接書けない（書き込みは audit_append だけ）", urs: "URS-AUD-003" do
    expect {
      ApplicationRecord.transaction(requires_new: true) do
        sql_value("INSERT INTO audit_events (study_id, seq) VALUES (0, 999999)")
      end
    }.to raise_error(ActiveRecord::StatementInvalid, /permission denied/)
  end

  it "DDL の制御文（BEGIN・COMMIT など）は各ファイルに 1 行ずつで、マイグレーションの SQL からは外す" do
    sql = Edc::Ddl.sql_for_migration(Edc::Ddl.schema_files.first)
    expect(sql.lines.map(&:chomp)).not_to include("BEGIN;", "COMMIT;", "RESET ROLE;")
    expect(sql).to include("SET ROLE edc_owner;")
  end
end
