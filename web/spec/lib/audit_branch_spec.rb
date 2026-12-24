# frozen_string_literal: true

require "rails_helper"
require "open3"
require "rake"
require "zlib"

# 復元で外れた外部保管の登録（DS-01 7.7、OP-02 4.2。OI-B28）。DB を前の時刻に戻すことは、テストの中の savepoint を取り消して作る
# （DB の行だけがなくなり、置いたファイルは残る）
RSpec.describe "復元で外れた外部保管（Audit::ExternalBranch・audit_verify.py）" do
  let!(:study) { create_study! }
  let(:user) { create_user! }
  let(:today) { Date.new(2026, 12, 22) }
  let(:people) { { performed_by: "admin1", confirmed_by: "qa1", reason: "復元の訓練のため" } }
  let(:root) { Archives::Settings.root }
  let(:dir) { root.join("audit", study.oid) }

  before do
    grant!(user, create_role!(study, code: "DM", permissions: %w[study.read]))
    # ほかの試験・前の実行の残りを見ないよう、この試験だけを対象にする
    allow(Audit::ChainVerify).to receive(:study_ids).and_return([ study.id ])
    allow(Audit::ExternalStore).to receive(:object_keys).and_call_original
    allow(Audit::ExternalStore).to receive(:object_keys).with(nil).and_return([])
    allow(Audit::ExternalStore).to receive(:branch_keys).and_call_original
    allow(Audit::ExternalStore).to receive(:branch_keys).with(nil).and_return([])
  end

  after { FileUtils.rm_rf(dir) }

  def write_events!(count)
    Db::Scope.write(web_ctx(user), studies: [ study.id ]) do
      count.times { |i| Audit.record(action: "study.update", study:, new_value: { i: }) }
      Audit.flush!
    end
  end

  def last_seq = audit_events(study.id).map(&:seq).max
  def export!(day = today) = Audit::ExternalExport.run(study.id, today: day)
  def objects = dir.glob("[0-9]*/**/*.jsonl.gz").map { _1.relative_path_from(dir).to_s }.sort

  # 中で書いた DB の行だけを取り消す
  def rolled_back
    ApplicationRecord.transaction(requires_new: true) do
      yield
      raise ActiveRecord::Rollback
    end
  end

  def verify
    report = root.join("branch_report_#{study.id}.json")
    log, status = Open3.capture2e(Archives::Settings.python, "-I", Rails.root.join("lib/audit/audit_verify.py").to_s, dir.to_s, "--report", report.to_s)
    [ status.success?, log, JSON.parse(report.read) ]
  ensure
    FileUtils.rm_f(report)
  end

  # 1〜base を保管 → 1 行（戻した DB にも残る）→ 2 行を足して保管 → その 2 行と保管の記録だけを戻す。=> [base, 外れたオブジェクト]
  def restored!
    write_events!(2)
    export!
    base = last_seq
    write_events!(1)
    rolled_back do
      write_events!(2)
      export!
    end
    [ base, "2026/12/22_#{base + 1}-#{base + 3}.jsonl.gz" ]
  end

  it "DB の記録にないオブジェクトを、DB と同じ最後の連番とともに探す。登録すると、検証ツールが本線と分けて確かめる", urs: %w[URS-REC-005] do
    base, lost = restored!
    expect(last_seq).to eq(base + 1)

    found = Audit::ExternalBranch.run(**people)
    expect(found).to include(applied: false)
    expect(found[:studies].sole).to include(oid: study.oid, branch_seq: base + 1, db_last_seq: base + 1, reinstated: [])
    expect(found[:studies].sole[:objects].map { _1["object"] }).to eq([ lost ])
    expect(dir.join("_restore")).not_to exist
    expect { Audit::ExternalBranch.run(**people, sha256: "0" * 64) }.to raise_error(Audit::ExternalBranch::Refused, /探したときと違います/)

    expect(Audit::ExternalBranch.run(**people, sha256: found[:sha256])).to include(applied: true)
    file = dir.glob("_restore/*.json").sole
    record = JSON.parse(file.read)
    expect(record).to include("study_oid" => study.oid, "branch_seq" => base + 1, "performed_by" => "admin1", "confirmed_by" => "qa1",
                              "reason" => "復元の訓練のため", "reinstated" => [])
    event = audit_events(study.id).max_by(&:seq)
    expect(event).to have_attributes(action: "audit.export_branch", origin: "system", reason: "復元の訓練のため")
    expect(event.new_value).to include("sha256" => Digest::SHA256.hexdigest(file.binread), "branch_seq" => base + 1, "objects" => 1)
    expect(Audit::ExternalBranch.run(**people)[:studies]).to be_empty # 2 回目は残っていない

    # 続きを同じ日・同じ範囲で書いても、外れたオブジェクトを上書きしない
    before = dir.join(lost).binread
    write_events!(1)
    export!
    expect(objects).to eq([ "2026/12/22_1-#{base}.jsonl.gz", lost, lost.sub(".jsonl.gz", "_2.jsonl.gz") ].sort)
    expect(dir.join(lost).binread).to eq(before)

    ok, log, report = verify
    expect(ok).to be(true), log
    expect(report).to include("objects_checked" => 2, "first_seq" => 1, "last_seq" => base + 3, "gaps" => [], "problems" => [])
    expect(report["branches"].sole).to include("branch_seq" => base + 1, "objects" => [ lost ], "performed_by" => "admin1", "confirmed_by" => "qa1")
  end

  it "登録がなければ、検証ツールは連番の重なりを問題にする。登録や外れたオブジェクトの書き換えも見つける", urs: %w[URS-REC-005] do
    base, lost = restored!
    found = Audit::ExternalBranch.run(**people)
    write_events!(1)
    export!
    ok, log, = verify
    expect(ok).to be(false)
    expect(log).to include("連番が重なる")

    # 続きを書いた後でも探せる（今の DB の末尾は進んでいるが、同じ最後の連番は変わらない）
    late = Audit::ExternalBranch.run(**people)
    expect(late[:sha256]).to eq(found[:sha256])
    expect(late[:studies].sole).to include(branch_seq: base + 1, db_last_seq: base + 2)
    Audit::ExternalBranch.run(**people, sha256: late[:sha256])
    expect(verify.first).to be(true)

    file = dir.glob("_restore/*.json").sole
    original = file.read
    tamper = lambda do |changes|
      File.chmod(0o640, file)
      file.write(JSON.generate(JSON.parse(original).merge(changes)))
      verify
    end
    expect(tamper.call("branch_hash" => "ab" * 32)[1]).to include("分かれた時点（連番 #{base + 1}）の行が、ほかのオブジェクトと違う")
    entry = JSON.parse(original)["objects"].sole
    expect(tamper.call("objects" => [ entry.merge("object_sha256" => "0" * 64) ])[1]).to include("SHA-256 が外れたオブジェクトの登録と違う")
    # 本線のオブジェクトを「外れた」と書いて隠すと、残りがつながらない（切れ目になり、外れたものと重なる）
    main = "2026/12/22_1-#{base}.jsonl.gz"
    sha = Digest::SHA256.hexdigest(dir.join(main).binread)
    hidden = tamper.call("objects" => [ entry, { "object" => main, "object_sha256" => sha } ])
    expect(hidden[2]["branches"].sole["objects"]).to include(main)
    expect(hidden[2]["first_seq"]).to eq(base + 1)
    tamper.call({})
    dir.join(lost).delete
    expect(verify[1]).to include("#{lost}: オブジェクトがない")
  end

  it "後の時刻に戻し直して DB の記録に戻ったものは、登録を取り消す", urs: %w[URS-REC-005] do
    write_events!(2)
    export!
    write_events!(1)
    export!
    lost = objects.last
    real = Audit::ExternalStore.object_keys(study.oid).to_h { [ _1, Digest::SHA256.hexdigest(Audit::ExternalStore.read(_1)) ] }
    # 前の復元で外れたと登録した形を置く
    m = JSON.parse(Audit::ExternalStore.read(Audit::ExternalStore.manifest_key("audit/#{study.oid}/#{lost}")))
    body = { "branch_seq" => m["from_seq"] - 1, "branch_hash" => m["prev_hash"], "reinstated" => [], "reason" => "前の復元", "performed_by" => "a",
             "confirmed_by" => "b", "registered_at" => "2026-12-22T00:00:00Z",
             "objects" => [ m.merge("object" => lost).slice(*Audit::ExternalBranch::OBJECT_KEYS) ] }
    Audit::ExternalStore.put(Audit::ExternalStore.branch_key(study.oid, Time.utc(2026, 12, 22)), JSON.generate(body))
    expect(real.size).to eq(2)

    found = Audit::ExternalBranch.run(**people)
    expect(found[:studies].sole).to include(objects: [], reinstated: [ lost ])
    Audit::ExternalBranch.run(**people, sha256: found[:sha256])
    ok, log, report = verify
    expect(ok).to be(true), log
    expect(report).to include("objects_checked" => 2, "problems" => [])
    expect(Audit::ExternalBranch.run(**people)[:studies]).to be_empty
  end

  it "中身が manifest と合わない・DB とつながらないオブジェクトは登録しない。同じ人・短い理由も断る", urs: %w[URS-REC-005] do
    _, lost = restored!
    object = dir.join(lost)
    manifest = Pathname(object.to_s.sub(".jsonl.gz", ".manifest.json"))
    original = [ object.binread, manifest.read ]
    File.chmod(0o640, object, manifest)
    object.binwrite(Audit::ExternalExport.gzip(Zlib.gunzip(original[0]).sub("study.update", "study.updatX")))
    expect { Audit::ExternalBranch.run(**people) }.to raise_error(Audit::ExternalBranch::Refused, /中身が manifest と合いません/)

    # 前の行（prev_hash）から作り直した別の連鎖
    prev = "cd" * 32
    lines = Zlib.gunzip(original[0]).split("\n").map do |line|
      canonical = line.split("\t", 2).last
      prev = Digest::SHA256.hexdigest([ prev ].pack("H*") + canonical.b)
      "#{prev}\t#{canonical}\n"
    end
    bytes = Audit::ExternalExport.gzip(lines.join)
    object.binwrite(bytes)
    manifest.write(JSON.generate(JSON.parse(original[1]).merge("prev_hash" => "cd" * 32, "last_hash" => prev, "object_sha256" => Digest::SHA256.hexdigest(bytes))))
    expect { Audit::ExternalBranch.run(**people) }.to raise_error(Audit::ExternalBranch::Refused, /DB とつながりません/)

    expect { Audit::ExternalBranch.run(**people, confirmed_by: "admin1") }.to raise_error(Audit::ExternalBranch::Refused, /別の人/)
    expect { Audit::ExternalBranch.run(**people, reason: "短い") }.to raise_error(Audit::ExternalBranch::Refused, /5〜1000 文字/)
  end

  it "管理タスク edc:audit:branch は、足りない指定を断り、探した結果と次に付ける値を出す" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("edc:audit:branch")
    task = Rake::Task["edc:audit:branch"]
    run = lambda do |env|
      stub_const("ENV", ENV.to_h.merge(env))
      task.reenable
      task.invoke
    end
    expect { expect { run.call("REASON" => "復元の訓練") }.to raise_error(SystemExit) }.to output(/PERFORMED_BY・CONFIRMED_BY を指定/).to_stderr
    base, lost = restored!
    env = { "PERFORMED_BY" => "admin1", "CONFIRMED_BY" => "qa1", "REASON" => "復元の訓練" }
    expect { run.call(env) }.to output(/#{study.oid}: DB と同じ最後の連番 #{base + 1}.*外れた    #{Regexp.escape(lost)}.*SHA256=[0-9a-f]{64}/m).to_stdout
    expect(dir.join("_restore")).not_to exist
  end
end
