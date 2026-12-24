# frozen_string_literal: true

require "rails_helper"

# 展開・再起動で止まった処理の拾い直し（OI-B22）。移行の続きは spec/services/release_spec.rb
RSpec.describe StalledWork do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:later) { 1.hour.from_now }

  def runs
    read_scope(study) do
      ApplicationRecord.lease_connection.select_all("SELECT id, kind, status, error FROM check_runs WHERE study_id = $1 ORDER BY id", "spec", [ study.id ]).to_a
    end
  end

  def request!(kind = "nightly") = Checks::Batch.request!(kind:, study_id: study.id)

  # 依頼して「実行中」にしたまま、ワーカーが落ちた
  def stopped!(kind = "nightly")
    request!(kind).tap do |id|
      Db::Scope.write(RequestContext.system, studies: [ study.id ]) { Checks::Batch.start!(study.id, id) }
    end
  end

  # ほかのワーカー（別の接続）が印を持っている間に行う
  def with_other_worker(name)
    conf = ApplicationRecord.connection_db_config.configuration_hash
    other = PG.connect(**{ dbname: conf[:database], host: conf[:host], port: conf[:port], user: conf[:username], password: conf[:password] }.compact)
    other.exec_params(Db::WorkerLock::LOCK_SQL, [ name ])
    yield
  ensure
    other&.close
  end

  it "待ちのまま残った全例バッチを流す。積んだばかりのものには手を出さない", urs: "URS-EC-003" do
    request!
    expect(described_class.resume!).to eq(migrations: 0, batches: 0, failed: 0)
    expect(runs.sole).to include("status" => "queued")
    expect(described_class.resume!(now: later)).to eq(migrations: 0, batches: 1, failed: 0)
    expect(runs.sole).to include("status" => "done")
  end

  it "実行中のままワーカーのいないものは失敗にして DM に知らせ、依頼し直す", urs: "URS-EC-003" do
    dm = staff!(study, "DM")
    stopped!
    expect(described_class.resume!).to include(batches: 1, failed: 0)
    expect(runs).to match([ include("status" => "failed", "error" => "StalledWork::Stopped: ワーカーが途中で止まりました"),
                            include("kind" => "nightly", "status" => "queued") ])
    expect(sent_mails.map { _1[:to] }).to include(dm.email)
  end

  it "ワーカーが動いているものには手を出さない。接続が切れたら拾う" do
    id = stopped!
    with_other_worker("checks.batch.#{study.id}.#{id}") do
      expect(described_class.resume!).to include(batches: 0, failed: 0)
      expect(Checks::Batch.perform(study_id: study.id, run_id: id)).to be_nil
    end
    expect(runs.sole).to include("status" => "running")
    # 切った接続のロックは、相手の終了の後に外れる
    20.times { break if described_class.resume![:batches] == 1 || sleep(0.1).nil? }
    expect(runs.first).to include("status" => "failed")
  end

  it "24 時間に 3 回失敗したら、依頼し直さない" do
    stopped!
    2.times do
      described_class.resume!
      id = runs.last["id"].to_i
      Db::Scope.write(RequestContext.system, studies: [ study.id ]) { Checks::Batch.start!(study.id, id) }
    end
    described_class.resume!
    expect(runs.map { _1["status"] }).to eq(%w[failed failed failed])
  end

  it "手動のものは失敗にするだけで、依頼し直さない" do
    dm = staff!(study, "DM")
    id = Checks::RequestRun.call(web_ctx(dm), study:).value
    Db::Scope.write(RequestContext.system, studies: [ study.id ]) { Checks::Batch.start!(study.id, id) }
    described_class.resume!
    expect(runs.sole).to include("kind" => "manual", "status" => "failed")
  end

  it "1 件の誤りで残りを止めない" do
    counts = { migrations: 0, batches: 0, failed: 0 }
    described_class.step(counts, :batches, "x") { raise "誤り" }
    described_class.step(counts, :batches, "y") { true }
    expect(counts).to eq(migrations: 0, batches: 1, failed: 1)
  end
end
