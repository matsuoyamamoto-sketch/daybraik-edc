# frozen_string_literal: true

require "rails_helper"

# DB からの削除の前提と追補（DS-13 9 章。段階 16 の 16-4）。削除そのもの（DETACH … CONCURRENTLY・別の接続）はこのテスト（1 つの
# トランザクション）では動かせないため、確定から削除までの通しは spec/e2e/lifecycle.spec.ts（edc:archives:purge）で確かめる。
# ここでは、画面と管理タスクが同じ形で使う前提の判定と、追補の manifest の形を確かめる
RSpec.describe "DB からの削除の前提と追補（DS-13 9 章）" do
  describe Archives::PurgeReadiness do
    let(:archive) do
      { "study_id" => 5, "audit_through_seq" => 120, "built_at" => "2026-12-18 11:00:00+09", "retain_until" => Date.new(2041, 12, 18),
        "object_lock_until" => Date.new(2041, 12, 18), "object_lock_at" => "2026-12-18 12:00:00+09" }
    end

    def check(row, archive = self.archive)
      conn = instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
      allow(conn).to receive(:select_rows).with(Archives::PurgeReadiness::SQL, "Archives", [ 5, 120, "2026-12-18 11:00:00+09" ]).and_return([ row ])
      Archives::PurgeReadiness.check(conn, archive).to_h { [ _1[:name], _1 ] }
    end

    let(:all_ok) { [ "2026-12-19 02:00", 0, "2026-12-19 01:00", 0, 130, "2026-12-19 03:00" ] }

    it "4 つがそろうと ok。記録の日時・保持期限・外部保管の末尾と、揃えるジョブの名前を返す", urs: %w[URS-REC-002] do
      got = check(all_ok)
      expect(got.values.map { _1[:ok] }).to eq([ true, true, true, true ])
      expect(got["object_lock"]).to include(at: "2026-12-18 12:00:00+09", value: "2041-12-18", job: "edc:jobs:archives")
      expect(got["audit_verify"]).to include(at: "2026-12-19 02:00", job: "edc:jobs:audit_verify")
      expect(got["sig_verify"]).to include(at: "2026-12-19 01:00", job: "edc:jobs:sig_verify")
      expect(got["audit_export"]).to include(at: "2026-12-19 03:00", value: 130, job: "edc:jobs:audit_export")
    end

    it "記録がない・作成の後に不合格や不一致がある・外部保管が範囲に届かない・保持期限が満了日より前は ok でない", urs: %w[URS-REC-002] do
      expect(check([ nil, 0, nil, 0, nil, nil ]).values.map { _1[:ok] }).to eq([ true, false, false, false ])
      expect(check([ "2026-12-19 02:00", 1, "2026-12-19 01:00", 2, 119, "x" ]).values.map { _1[:ok] }).to eq([ true, false, false, false ])
      expect(check(all_ok, archive.merge("object_lock_at" => nil))["object_lock"][:ok]).to be(false)
      expect(check(all_ok, archive.merge("object_lock_until" => Date.new(2041, 12, 17)))["object_lock"][:ok]).to be(false)
      expect(check(all_ok, archive.merge("object_lock_until" => Date.new(2042, 1, 1)))["object_lock"][:ok]).to be(true)
      expect(check(all_ok.dup.tap { _1[4] = 120 })["audit_export"][:ok]).to be(true) # ちょうど範囲の末尾まで
    end
  end

  describe "区画の切り離し（Archives::Purge.detach!）" do
    let(:conn) { instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter, select_rows: [ [ 1, "A" ], [ 2, "B" ] ]) }
    let(:out) { StringIO.new }

    before { stub_const("Archives::Purge::LOCK_PAUSE", 0) }

    it "ほかの処理がロックを持っていて取れなければ、その文だけをやり直す", urs: %w[URS-REC-002] do
      ran = []
      waits = 2
      allow(conn).to receive(:execute) do |sql|
        ran << sql
        raise ActiveRecord::LockWaitTimeout, "55P03" if sql == "B" && (waits -= 1) >= 0
      end
      Archives::Purge.detach!(conn, { "id" => 1 }, out)
      expect(ran).to eq(%w[A B B B])
      expect(out.string).to include("（2 文、ほかの処理を待ってやり直し 2 回）")
    end

    it "決まった回数で取れなければ、続きから進められることを書いて止まる。ほかの誤りはやり直さない" do
      stub_const("Archives::Purge::LOCK_TRIES", 3)
      allow(conn).to receive(:execute).and_raise(ActiveRecord::LockWaitTimeout, "55P03")
      expect { Archives::Purge.detach!(conn, { "id" => 1 }, out) }.to raise_error(Archives::Purge::Error, /同じコマンドで続きから/)
      expect(conn).to have_received(:execute).exactly(3).times
      allow(conn).to receive(:execute).and_raise(ActiveRecord::StatementInvalid, "x")
      expect { Archives::Purge.detach!(conn, { "id" => 1 }, out) }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end

  describe "追補の manifest（Archives::Purge.finish_addendum）" do
    it "5 つのファイルの行数・大きさ・SHA-256、表の要約値、監査証跡の続き（最初と最後の連番・最後の hash）を JCS で書く",
       urs: %w[URS-REC-002] do
      Dir.mktmpdir do |tmp|
        dir = Pathname(tmp)
        lines = { "audit_events" => [ "{\"seq\":121}", "{\"seq\":122}" ], "access_logs" => [ "{\"id\":1}" ],
                  "audit_chain" => [ "#{'aa' * 32}\t{\"seq\":121}", "#{'bb' * 32}\t{\"seq\":122}" ], "role_assignments" => [],
                  "users" => [ "{\"id\":9}" ] }
        written = Archives::Purge::TAILS.to_h do |kind, name|
          FileUtils.mkdir_p(dir.join(name).dirname)
          File.binwrite(dir.join(name), lines[kind].map { "#{_1}\n" }.join)
          digest = Archives::Digest.new
          lines[kind].each { digest << _1 }
          [ kind, digest.result.merge("file" => name, "last" => lines[kind].last) ]
        end
        pack = Archives::Purge.finish_addendum({ "number" => "arc_01", "audit_through_seq" => "120" }, dir, written)
        text = File.binread(dir.join("addendum/manifest.json"))
        manifest = JSON.parse(text)
        expect(text).to eq(EdcSpec::Jcs.dump(manifest))
        expect(manifest).to include("format" => "edc-archive-addendum/1", "archive" => "arc_01")
        expect(manifest["tables"].keys).to eq(%w[access_logs audit_events role_assignments users]) # JCS はキーの順
        expect(manifest["tables"]["audit_events"]).to eq("rows" => 2, "sha256" => written["audit_events"]["sha256"], "file" => "addendum/audit_events.jsonl")
        expect(manifest["audit_chain"]).to include("rows" => 2, "first_seq" => 121, "last_seq" => 122, "last_hash" => "bb" * 32,
                                                   "file" => "addendum/audit_chain.tsv")
        expect(manifest["files"].map { _1["name"] }).to eq(Archives::Purge::TAILS.values)
        users = manifest["files"].last
        expect(users).to eq("name" => "addendum/users.jsonl", "rows" => 1, "bytes" => 9,
                            "sha256" => Digest::SHA256.hexdigest("{\"id\":9}\n"))
        expect(pack[:manifest_sha256]).to eq(Digest::SHA256.hexdigest(text))
        expect(pack[:files].last).to eq("name" => "addendum/manifest.json", "rows" => 0, "bytes" => text.bytesize, "sha256" => pack[:manifest_sha256])
        expect(pack[:digests].keys).to eq(Archives::Purge::TAILS.keys)
        expect(pack[:digests]["role_assignments"]).to eq("rows" => 0, "sha256" => written["role_assignments"]["sha256"])
      end
    end
  end
end
