# frozen_string_literal: true

require "rails_helper"

# UAT の手動の OQ の場面を作る管理タスク（Oq::Scenes。段階 27-2）。書き換えは管理の接続（edc_migrator。SET LOCAL ROLE edc_owner）で
# 行うため、このテスト（edc_app の 1 つのトランザクション）では DB に書けない。ここでは、本番環境で断ること・引数・群の選び方・流す SQL の順を
# 接続の代わりのダブルで確かめる。DB での書き換えは、通しのテストの DB（edc_e2e）で管理タスクを流して確かめた（DS-14 8.2）
RSpec.describe Oq::Scenes do
  let(:conn) { instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) }
  let(:sqls) { [] }

  def connect(db_env: "uat", study: [ 5, "closed", Date.new(2041, 12, 18) ], archive: nil, allocation: nil)
    allow(conn).to receive(:transaction).and_yield
    allow(conn).to receive(:execute) { sqls << _1 }
    allow(conn).to receive(:select_value) do |sql, *_rest|
      sqls << sql
      case sql
      when "SELECT edc_env()" then db_env
      when Archives::Purge::LAST_ID_SQL then 7
      else 1
      end
    end
    allow(conn).to receive(:select_rows).with(described_class::STUDY_SQL, "Oq", anything).and_return([ study ].compact)
    allow(conn).to receive(:select_rows).with(described_class::ALLOCATION_SQL, "Oq", anything).and_return([ allocation ].compact)
    allow(conn).to receive(:select_all).with(described_class::ARCHIVE_SQL, "Oq", [ 5 ]).and_return([ archive ].compact)
  end

  let(:single) { { "randomization" => { "method" => "minimization", "arms" => [ { "code" => "A" }, { "code" => "B" } ] } } }

  describe "本番環境では断る" do
    it "環境の設定か DB の edc_env() のどちらかが production なら、書き換えの前に Refused" do
      allow(Mcp::Settings).to receive(:env).and_return("production")
      connect(allocation: [ 5, 11, "R1", "A", single.to_json ])
      expect { described_class.tamper_allocation(conn, oid: "EX-001", seq: 2) }.to raise_error(described_class::Refused, /本番環境では使えません/)
      expect(sqls).to eq([ "SET LOCAL ROLE edc_owner", "SELECT edc_env()" ])

      allow(Mcp::Settings).to receive(:env).and_return("uat")
      sqls.clear
      connect(db_env: "production")
      expect { described_class.retain_until(conn, oid: "EX-001", date: "2027-01-31") }.to raise_error(described_class::Refused, /DB production/)
      expect(sqls).to eq([ "SET LOCAL ROLE edc_owner", "SELECT edc_env()" ])
    end

    it "UAT と開発は通す" do
      %w[uat dev].each do |env|
        allow(Mcp::Settings).to receive(:env).and_return(env)
        connect(db_env: env)
        expect { described_class.guard!(conn) }.not_to raise_error
      end
    end
  end

  describe ".tamper_allocation（OQ-RND-10）" do
    before { allow(Mcp::Settings).to receive(:env).and_return("uat") }

    it "割付順の群を spec のほかの群に書き換え、追記だけのトリガは書き換えの間だけ止める", urs: %w[URS-RND-007] do
      connect(allocation: [ 5, 11, "R1", "B", single.to_json ])
      text = described_class.tamper_allocation(conn, oid: "EX-001", seq: "2")
      expect(text).to eq("試験 EX-001 の割付順 2（割付 R1）の群を B から A に書き換えました（UAT・開発の OQ 用。監査証跡には残りません）")
      expect(conn).to have_received(:select_rows).with(described_class::ALLOCATION_SQL, "Oq", [ "EX-001", 2 ])
      expect(conn).to have_received(:select_value).with(described_class::CONTEXT_SQL, "Oq", [ "{1,2,3,4,5,6,7}" ])
      expect(conn).to have_received(:select_value).with(described_class::TAMPER_SQL, "Oq", [ "A", 5, 11 ])
      expect(sqls.grep(/TRIGGER|allocation_arms SET/)).to eq([
        "ALTER TABLE unblinded.allocation_arms DISABLE TRIGGER allocation_arms_append_only", described_class::TAMPER_SQL,
        "ALTER TABLE unblinded.allocation_arms ENABLE TRIGGER allocation_arms_append_only"
      ])
    end

    it "群ごとの割付は、その割付の群から選ぶ。割付がない・ほかの群がない・割付順が数でないときは書き換えない", urs: %w[URS-RND-007] do
      groups = { "randomizations" => { "cohort_item" => "DM.COHORT", "list" => [
        { "id" => "RA", "cohorts" => [ "A" ], "method" => "block", "arms" => [ { "code" => "X" }, { "code" => "Y" } ] },
        { "id" => "RB", "cohorts" => [ "B" ], "method" => "block", "arms" => [ { "code" => "P" } ] }
      ] } }
      connect(allocation: [ 5, 11, "RA", "X", groups.to_json ])
      expect(described_class.tamper_allocation(conn, oid: "EX-002", seq: 1)).to include("（割付 RA）の群を X から Y に")

      sqls.clear
      connect(allocation: [ 5, 12, "RB", "P", groups.to_json ])
      expect { described_class.tamper_allocation(conn, oid: "EX-002", seq: 2) }.to raise_error(ArgumentError, /割付 RB の spec にほかの群がありません/)
      connect(allocation: nil)
      expect { described_class.tamper_allocation(conn, oid: "EX-002", seq: 9) }.to raise_error(ArgumentError, /割付順 9 の割付がありません/)
      expect { described_class.tamper_allocation(conn, oid: "EX-002", seq: "二") }.to raise_error(ArgumentError)
      expect(sqls.grep(/TRIGGER|allocation_arms SET/)).to be_empty
    end
  end

  describe ".retain_until（OQ-ARC-04・06）" do
    before { allow(Mcp::Settings).to receive(:env).and_return("uat") }

    let(:archive) do
      { "id" => 3, "number" => "arc_01MABMR9YEHSM6FCC4TV1GTPKN", "status" => "verified", "retain_until" => Date.new(2041, 12, 18),
        "object_lock_until" => nil }
    end

    it "試験と今のアーカイブの満了日をずらし、保持期限の記録は変えない。試験のトリガは書き換えの間だけ止める", urs: %w[URS-REC-003 URS-REC-005] do
      connect(archive:)
      text = described_class.retain_until(conn, oid: "EX-001", date: "2027-01-31")
      expect(text).to eq("試験 EX-001 の保存期間の満了日を 2041-12-18 から 2027-01-31 にしました（アーカイブ arc_01MABMR9YEHSM6FCC4TV1GTPKN（verified）" \
                         "の満了日 2041-12-18 も。Object Lock の保持期限の記録 なし は変えません）。UAT・開発の OQ 用。監査証跡には残りません")
      expect(sqls.grep(/TRIGGER|SET retain_until/)).to eq([
        "ALTER TABLE studies DISABLE TRIGGER studies_lifecycle_guard", described_class::STUDY_UPDATE_SQL,
        "ALTER TABLE studies ENABLE TRIGGER studies_lifecycle_guard", described_class::ARCHIVE_UPDATE_SQL
      ])
      expect(conn).to have_received(:select_value).with(described_class::STUDY_UPDATE_SQL, "Oq", [ "2027-01-31", 5 ])
      expect(conn).to have_received(:select_value).with(described_class::ARCHIVE_UPDATE_SQL, "Oq", [ "2027-01-31", 3 ])
    end

    it "終了していない試験・廃棄の承認の後のアーカイブ・ない試験・日付でない値は書き換えない", urs: %w[URS-REC-003] do
      connect(study: [ 5, "active", nil ])
      expect { described_class.retain_until(conn, oid: "EX-001", date: "2027-01-31") }.to raise_error(ArgumentError, /終了していません（active）/)
      connect(archive: archive.merge("status" => "disposing"))
      expect { described_class.retain_until(conn, oid: "EX-001", date: "2027-01-31") }.to raise_error(ArgumentError, /廃棄の承認の後です（disposing）/)
      connect(study: nil)
      expect { described_class.retain_until(conn, oid: "NONE", date: "2027-01-31") }.to raise_error(ArgumentError, /試験 NONE がありません/)
      expect { described_class.retain_until(conn, oid: "EX-001", date: "2027/01/31") }.to raise_error(Date::Error)
      expect(sqls.grep(/TRIGGER|SET retain_until/)).to be_empty
    end
  end
end
