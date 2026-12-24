# frozen_string_literal: true

require "rails_helper"
require "open3"
require "zlib"

# 監査証跡の毎日の連鎖の検証（DS-01 7.6）と外部保管（DS-01 7.7、URS-REC-005）。段階 16 の 16-4（2026-12-18 のユーザーの選択
# 「16-4 で 2 つとも作る」）。DB からの削除（DS-13 9.1）は、アーカイブの後のこの 2 つの記録を前提にする
RSpec.describe "監査証跡の毎日の検証と外部保管（DS-01 7.6・7.7）" do
  let!(:study) { create_study! }
  let(:user) { create_user! }
  let(:global) { RequestContext.system(global_read: true) }

  before { grant!(user, create_role!(study, code: "DM", permissions: %w[study.read])) }
  after { FileUtils.rm_rf(Archives::Settings.root.join("audit", study.oid)) }

  def write_events!(count)
    Db::Scope.write(web_ctx(user), studies: [ study.id ]) do
      count.times { |i| Audit.record(action: "study.update", study:, new_value: { i: }) }
      Audit.flush!
    end
  end

  def table(sql, id = study.id)
    Db::Scope.read(global, studies: [ id ]) { ApplicationRecord.lease_connection.select_all(sql, "spec", [ id ]).to_a }
  end

  def verifications(id = study.id)
    table("SELECT from_seq, through_seq, ok, full_scan, problem, first_bad_seq FROM audit_verifications WHERE study_id = $1 ORDER BY id", id)
  end

  def exports(id = study.id)
    table(<<~SQL.squish, id)
      SELECT from_seq, to_seq, encode(prev_hash, 'hex') AS prev, encode(last_hash, 'hex') AS last, object_key, object_version_id,
             object_sha256, retain_until::date AS retain FROM audit_exports WHERE study_id = $1 ORDER BY id
    SQL
  end

  # 末尾の行の hash（AuditEvent は hash 列を属性にしない）
  def last_hash = table("SELECT encode(hash, 'hex') AS h FROM audit_events WHERE study_id = $1 ORDER BY seq DESC LIMIT 1").first["h"]

  describe "連鎖の検証（Audit::ChainVerify）" do
    it "初回は先頭から全件、次からは前回の合格の次から、30 日たつと全件。合格は監査証跡に書かない", urs: %w[URS-AUD-003] do
      write_events!(3)
      top = audit_events(study.id).last.seq
      first = Audit::ChainVerify.run(study.id)
      expect(first).to eq(ok: true, checked: top, from: 1, through: top, full_scan: true)
      write_events!(2)
      second = Audit::ChainVerify.run(study.id)
      expect(second).to eq(ok: true, checked: 2, from: top + 1, through: top + 2, full_scan: false)
      expect(Audit::ChainVerify.run(study.id, now: 29.days.from_now)).to include(from: top + 3, checked: 0, full_scan: false)
      expect(Audit::ChainVerify.run(study.id, now: 31.days.from_now)).to include(from: 1, through: top + 2, full_scan: true)
      expect(verifications.map { _1.values_at("from_seq", "through_seq", "ok", "full_scan") }).to eq(
        [ [ 1, top, true, true ], [ top + 1, top + 2, true, false ], [ top + 3, top + 2, true, false ], [ 1, top + 2, true, true ] ],
      )
      expect(audit_events(study.id).map(&:action)).not_to include("audit.verify")
    end

    it "検証の間だけ 1 文の上限時間を 30 分に延ばし、終わったら戻す（大きな試験の全件の検証が 30 秒で止まらない）", urs: %w[URS-AUD-003] do
      stub_const("Audit::ChainVerify::VERIFY_SQL",
                 "SELECT true, 0, 0, NULL, NULL, current_setting('statement_timeout') WHERE $1::bigint > 0 AND $2::bigint > 0 AND $3::text IS NOT NULL")
      limits = Db::Scope.write(RequestContext.system, studies: [ study.id ]) do
        conn = ApplicationRecord.lease_connection
        before = conn.select_value("SELECT current_setting('statement_timeout')")
        [ before, Audit::ChainVerify.verify_chain(conn, study.id, 1, "00").last, conn.select_value("SELECT current_setting('statement_timeout')") ]
      end
      expect(limits).to eq([ "30s", "30min", "30s" ])
    end

    it "全体の区画（試験 0）も確かめ、すべての試験をまとめて回す", urs: %w[URS-AUD-003] do
      expect(Audit::ChainVerify.run(0)).to include(ok: true, full_scan: true)
      expect(verifications(0).last).to include("ok" => true, "full_scan" => true)
      expect(Audit::ChainVerify.study_ids).to include(study.id)
      result = Audit::ChainVerify.run_all!
      expect(result).to include(studies: Audit::ChainVerify.study_ids.size + 1, mismatches: 0, failed: 0)
      expect(verifications.size).to eq(1)
    end

    it "不一致は記録して監査証跡 audit.verify を残し、試験の QA（audit.read）とシステム管理者にメールで知らせる", urs: %w[URS-AUD-003] do
      write_events!(2)
      qa = create_user!
      grant!(qa, create_role!(study, code: "QA", permissions: %w[study.read audit.read]))
      admin = create_admin!
      allow(Audit::ChainVerify).to receive(:verify_chain).and_return([ false, 1, 1, "ab" * 32, 2, "hash_mismatch" ])
      expect(Audit::ChainVerify.run(study.id)).to include(ok: false, from: 1, through: 1)
      expect(verifications.last).to include("ok" => false, "first_bad_seq" => 2, "problem" => "hash_mismatch", "full_scan" => true)
      event = audit_events(study.id).find { _1.action == "audit.verify" }
      expect(event.new_value).to eq("ok" => false, "from_seq" => 1, "through_seq" => 1, "first_bad_seq" => 2, "problem" => "hash_mismatch",
                                    "full_scan" => true)
      mails = sent_mails.select { _1[:subject].include?(study.oid) }
      expect(mails.map { _1[:to] }).to include(qa.email, admin.email)
      expect(mails.map { _1[:to] }.count(qa.email)).to eq(1)
      body = mails.find { _1[:to] == qa.email }[:body]
      expect(body).to include("最初の不一致の連番: 2（行のハッシュの不一致）").and include("/studies/#{study.id}/audit")
    end

    it "検証できなかった試験があれば、残りを続け、システム管理者に 1 通で知らせる（誤りの文は書かない）", urs: %w[URS-AUD-003] do
      other = create_study!
      admin = create_admin!
      allow(Audit::ChainVerify).to receive(:study_ids).and_return([ study.id, other.id ])
      allow(Audit::ChainVerify).to receive(:run).and_call_original
      allow(Audit::ChainVerify).to receive(:run).with(study.id).and_raise(ActiveRecord::QueryCanceled, "secret 値")
      expect(Audit::ChainVerify.run_all!).to eq(studies: 3, ok: 2, mismatches: 0, failed: 1)
      expect(verifications(other.id).size).to eq(1)
      mail = sent_mails.select { _1[:to] == admin.email && _1[:subject].include?("毎日の処理が終わりませんでした") }.sole
      expect(mail[:body]).to include("- #{study.oid} (ActiveRecord::QueryCanceled)", "edc:jobs:audit_verify", "不一致が見つかったという知らせではありません")
      expect(mail[:body]).not_to include("secret")
      expect(mail[:body]).not_to include(other.oid)
    end

    it "外部保管・署名の検証・割付の検証が止まったときも知らせる。すべて済めば何も送らない", urs: %w[URS-AUD-003 URS-REC-005 URS-ESG-002] do
      admin = create_admin!
      titles = -> { sent_mails.select { _1[:to] == admin.email }.map { _1[:subject] } }
      allow(Audit::ExternalExport).to receive(:run).and_return(0)
      Audit::ExternalExport.run_all!
      Signatures::VerifyJob.perform_now(study.id)
      expect(titles.call).to be_empty

      allow(Audit::ExternalExport).to receive(:run).with(0).and_raise(Errno::ENOSPC)
      expect(Audit::ExternalExport.run_all!).to include(failed: 1)
      expect(sent_mails.last[:body]).to include("- 全体（試験に属さない記録） (Errno::ENOSPC)")
      allow(Signatures::Verify).to receive(:run).and_raise(ActiveRecord::QueryCanceled)
      expect { Signatures::VerifyJob.perform_now(study.id) }.to raise_error(ActiveRecord::QueryCanceled)
      allow(Randomization::Verify).to receive(:run).and_raise(ActiveRecord::QueryCanceled)
      expect { Randomization::VerifyJob.perform_now(study.id) }.to raise_error(ActiveRecord::QueryCanceled)
      expect(titles.call).to match([ /監査証跡の外部保管/, /署名の検証/, /割付のリプレイ検証/ ])
    end

    it "DB から削除している途中の試験は、連鎖の検証も外部保管も飛ばす（区画を切り離している間は行が見えない）" do
      write_events!(1)
      conn = ApplicationRecord.lease_connection
      allow(conn).to receive(:select_value).and_call_original
      allow(conn).to receive(:select_value).with(Audit::ExternalExport::PURGING_SQL, "Audit", [ study.id ]).and_return(1)
      expect(Audit::ChainVerify.run(study.id)).to eq(:skipped)
      expect(Audit::ExternalExport.run(study.id)).to eq(0)
      expect(verifications).to be_empty
      expect(exports).to be_empty
    end
  end

  describe "外部保管（Audit::ExternalExport）" do
    it "前回の続きから末尾までを jsonl.gz と manifest に書き、記録する。独立した検証ツールが DB なしで連鎖を確かめる", urs: %w[URS-REC-005] do
      write_events!(3)
      top = audit_events(study.id).last.seq
      today = Date.new(2026, 12, 18)
      expect(Audit::ExternalExport.run(study.id, today:)).to eq(1)
      key = "audit/#{study.oid}/2026/12/18_1-#{top}.jsonl.gz"
      root = Archives::Settings.root
      bytes = File.binread(root.join(key))
      first = exports.sole
      expect(first).to include("from_seq" => 1, "to_seq" => top, "prev" => "0" * 64, "last" => last_hash, "object_key" => key,
                               "object_sha256" => Digest::SHA256.hexdigest(bytes), "object_version_id" => "local-#{Digest::SHA256.hexdigest(bytes)[0, 16]}")
      years = table("SELECT retention_years FROM studies WHERE id = $1").first["retention_years"]
      expect(first["retain"]).to eq(today + years.years) # 終了前は今日 + 保存期間
      lines = Zlib.gunzip(bytes).split("\n")
      expect(lines.size).to eq(top)
      expect(lines.map { JSON.parse(_1.split("\t", 2).last)["seq"] }).to eq((1..top).to_a) # canonical の文字列のまま
      manifest = JSON.parse(File.read(root.join(key.sub(".jsonl.gz", ".manifest.json"))))
      expect(manifest).to include("study_oid" => study.oid, "study_id" => study.id, "from_seq" => 1, "to_seq" => top, "rows" => top,
                                  "prev_hash" => "0" * 64, "last_hash" => last_hash, "object_sha256" => first["object_sha256"])
      expect(File.stat(root.join(key)).mode & 0o222).to eq(0) # 置いたものは読むだけ（/mnt/c では 0555 に見える）

      # 2 回目: 続きだけ。何も増えていなければ書かない
      expect(Audit::ExternalExport.run(study.id, today:)).to eq(0)
      write_events!(2)
      expect(Audit::ExternalExport.run(study.id, today: today + 1)).to eq(1)
      second = exports.last
      expect(second).to include("from_seq" => top + 1, "to_seq" => top + 2, "prev" => first["last"], "last" => last_hash)
      expect(audit_events(study.id).map(&:action)).not_to include("audit.export") # 書くたびに連鎖が増えるため書かない

      report = root.join("audit_report_#{study.id}.json").to_s
      log, status = Open3.capture2e(Archives::Settings.python, "-I", Rails.root.join("lib/audit/audit_verify.py").to_s,
                                    root.join("audit", study.oid).to_s, "--report", report)
      expect(status).to be_success, log
      result = JSON.parse(File.read(report))
      expect(result).to include("objects_checked" => 2, "rows_checked" => top + 2, "first_seq" => 1, "last_seq" => top + 2,
                                "last_hash" => last_hash, "gaps" => [], "problems" => [])
    ensure
      FileUtils.rm_f(report) if report
    end

    it "独立した検証ツールは、行の書き換え・オブジェクトの差し替え・manifest のないファイルを問題として返す", urs: %w[URS-REC-005] do
      write_events!(2)
      Audit::ExternalExport.run(study.id, today: Date.new(2026, 12, 18))
      dir = Archives::Settings.root.join("audit", study.oid)
      object = dir.glob("**/*.jsonl.gz").sole
      manifest = Pathname(object.to_s.sub(".jsonl.gz", ".manifest.json"))
      tool = ->(folder) { Open3.capture2e(Archives::Settings.python, "-I", Rails.root.join("lib/audit/audit_verify.py").to_s, folder.to_s) }
      expect(tool.call(dir).last).to be_success
      File.chmod(0o640, object, manifest)
      original = [ object.binread, manifest.read ]
      reseal = lambda do |text|
        gz = Audit::ExternalExport.gzip(text)
        object.binwrite(gz)
        manifest.write(JSON.generate(JSON.parse(original[1]).merge("object_sha256" => Digest::SHA256.hexdigest(gz))))
        gz
      end

      # 末尾の行を消して SHA-256 だけ合わせ直した（残った行の連鎖は正しい）ものは、行数・最後の連番・最後の hash で見つける
      reseal.call(Zlib.gunzip(original[0]).lines[0...-1].join)
      log, status = tool.call(dir)
      expect(status).not_to be_success
      expect(log).to include("行数・最後の連番・最後の hash が manifest と違う")
      object.binwrite(original[0])
      manifest.write(original[1])

      # 行を書き換え、SHA-256 も合わせた manifest（DB の外で両方を書き換えた）は、連鎖のハッシュで見つける
      gz = reseal.call(Zlib.gunzip(original[0]).sub("study.update", "study.updatX"))
      log, status = tool.call(dir)
      expect(status).not_to be_success
      expect(log).to include("ハッシュが一致しない")

      # オブジェクトだけの差し替えは SHA-256 で、一覧にないファイルはそれとして見つける
      object.binwrite(gz + "x")
      dir.join("2026/12/stray.jsonl.gz").binwrite("x")
      log, = tool.call(dir)
      expect(log).to include("SHA-256 が manifest と違う").and include("一覧にないファイルがある")
    end

    it "全体の区画（試験 0）は audit/_global に 25 年の保持期限で書く", urs: %w[URS-REC-005] do
      Db::Scope.write(RequestContext.system(global_read: true), studies: []) do
        Audit.record(action: "user.update", study: :global, new_value: { x: 1 })
        Audit.flush!
      end
      today = Date.new(2026, 12, 18)
      expect(Audit::ExternalExport.run(0, today:)).to be >= 1
      last = exports(0).last
      expect(last["object_key"]).to start_with("audit/_global/2026/12/18_")
      expect(last["retain"]).to eq(today + 25.years)
      expect(Archives::Settings.root.join(last["object_key"])).to be_file
    ensure
      exports(0).each do |row|
        Audit::ExternalStore.remove(row["object_key"])
        Audit::ExternalStore.remove(Audit::ExternalStore.manifest_key(row["object_key"]))
      end
    end

    it "連鎖が続かない行は書き出さない（連鎖の検証が知らせる）" do
      rows = [ [ 1, "0" * 64, "aa" * 32, "{}" ], [ 3, "aa" * 32, "bb" * 32, "{}" ] ]
      expect { Audit::ExternalExport.check_chain!(rows, 0, "0" * 64) }.to raise_error(Audit::ExternalExport::Error, /連番 3/)
      expect { Audit::ExternalExport.check_chain!(rows.first(1), 0, "cc" * 32) }.to raise_error(Audit::ExternalExport::Error, /連番 1/)
      expect(Audit::ExternalExport.check_chain!(rows.first(1), 0, "0" * 64)).to be_truthy
    end
  end
end
