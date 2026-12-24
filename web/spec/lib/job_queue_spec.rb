# frozen_string_literal: true

require "rails_helper"

# ジョブのキュー（Solid Queue。DS-01 10.6、OI-B22）。実際のワーカー（bin/jobs）を止める確かめは DS-01 10.6 の記録
RSpec.describe JobQueue do
  let(:token) { "raw-token-#{SecureRandom.hex(8)}" }
  let(:mail) { IdentityMailer.with(to: "a@example.org", name: "架空", locale: "ja", login: "x", token:, expires_at: 1.day.from_now) }

  around do |example|
    before = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    example.run
  ensure
    ActiveJob::Base.queue_adapter = before
  end

  # ActiveJob::TestHelper（rails_helper）は :test のアダプタを使わせるため、ここでは DB のキューに替える
  before { allow(ActiveJob::Base).to receive(:queue_adapter).and_return(ActiveJob::QueueAdapters::SolidQueueAdapter.new) }

  def enqueue(job) = SolidQueue::Job.enqueue(job)
  def mail_job(...) = MailJob.new("IdentityMailer", "password_reset", "deliver_now", params: mail.instance_variable_get(:@params), args: [])

  def worker!(heartbeat: Time.current)
    SolidQueue::Process.create!(kind: "Worker", name: "w-#{SecureRandom.hex(4)}", pid: 1, last_heartbeat_at: heartbeat)
  end

  def fail_with!(job, error)
    process = worker!
    claimed = SolidQueue::ReadyExecution.claim(job.queue_name, 10, process.id)
    claimed.each { _1.failed_with(error) }
  end

  def raw(sql, *binds) = SolidQueue::Record.lease_connection.select_value(sql, "spec", binds)

  it "表は gem の定義と同じ列・索引（gem を上げて変わったら 14_job_queue.sql も直す）" do
    schema = File.read(File.join(Gem.loaded_specs["solid_queue"].full_gem_path, "lib/generators/solid_queue/install/templates/db/queue_schema.rb"))
    expected = schema.scan(/create_table "(\w+)".*?\n  end/m).flatten.index_with do |t|
      schema[/create_table "#{t}".*?\n  end/m].scan(/^\s+t\.(?!index)\w+ "(\w+)"/).flatten.push("id").sort
    end
    conn = SolidQueue::Record.lease_connection
    expect(conn.tables.sort).to eq(expected.keys.sort)
    expect(expected.keys.index_with { |t| conn.columns(t).map(&:name).sort }).to eq(expected)
    expect(expected.keys.flat_map { |t| conn.indexes(t).map(&:name) }.sort).to eq(schema.scan(/name: "(index_\w+)"/).flatten.sort)
  end

  it "引数は暗号化して入れ、ワーカーは元の引数で流して行を消す（招待・再設定のリンクを DB に残さない）", urs: %w[URS-SEC-001] do
    row = enqueue(mail_job)
    text = raw("SELECT row_to_json(j)::text FROM solid_queue_jobs j WHERE id = $1", row.id)
    expect(text).to include("MailJob")
    expect(text).not_to include(token)
    expect(text).not_to include("a@example.org")
    expect(row.queue_name).to eq("mailers")

    SolidQueue::ReadyExecution.claim("mailers", 1, worker!.id).each(&:perform)
    expect(ActionMailer::Base.deliveries.last.to).to eq([ "a@example.org" ])
    expect(ActionMailer::Base.deliveries.last.body.encoded + ActionMailer::Base.deliveries.last.decoded.to_s).to include(token)
    expect(SolidQueue::Job.count).to eq(0)
  end

  it "まとめて積んだとき（enqueue_all）も暗号化する" do
    SolidQueue::Job.enqueue_all([ mail_job, mail_job ])
    expect(raw("SELECT string_agg(arguments, ' ') FROM solid_queue_jobs")).not_to include(token)
    expect(SolidQueue::Job.all.map { _1.arguments["job_class"] }).to eq(%w[MailJob MailJob])
  end

  it "ログにリンクの値を書かない" do
    expect(MailJob.log_arguments?).to be(false)
  end

  it "メールは送れなければ間を空けてやり直す" do
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Errno::ECONNREFUSED)
    enqueue(mail_job)
    SolidQueue::ReadyExecution.claim("mailers", 1, worker!.id).each(&:perform)
    expect([ SolidQueue::ScheduledExecution.count, SolidQueue::FailedExecution.count ]).to eq([ 1, 0 ])
    expect(SolidQueue::Job.sole.arguments["executions"]).to eq(1)
  end

  describe "突然止まったワーカーのジョブ（recover!）" do
    let(:pruned) { SolidQueue::Processes::ProcessPrunedError.new(10.minutes.ago) }

    it "メールはやり直し、ほかの定期処理が拾い直すものは捨て、処理の誤りで失敗したものと古いものは残す", urs: %w[URS-AVL-001] do
      enqueue(mail_job).then { fail_with!(_1, pruned) }
      enqueue(Exports::BuildJob.new(1, 2)).then { fail_with!(_1, pruned) }
      broken = enqueue(mail_job).tap { fail_with!(_1, RuntimeError.new("x")) }
      old = enqueue(mail_job).tap { fail_with!(_1, pruned) }
      old.update_columns(created_at: 25.hours.ago)

      expect(described_class.recover!).to eq(retried: 1, dropped: 1)
      expect(SolidQueue::ReadyExecution.count).to eq(1)
      expect(described_class.failures.map(&:job_id)).to contain_exactly(broken.id, old.id)
    end
  end

  describe "見張り（status）" do
    it "ワーカーがいない・待ちが長い・失敗が残るときに、問題の文を返す" do
      expect(described_class.status[:problems]).to eq([ "動いているワーカーがありません" ])
      worker!
      enqueue(mail_job)
      enqueue(Exports::BuildJob.new(1, 2))
      expect(described_class.status).to include(waiting: 2, workers: 1, problems: [])
      SolidQueue::ReadyExecution.update_all(created_at: 20.minutes.ago)
      expect(described_class.status[:problems]).to eq([ "mailers の待ち 1 件（最も古いものは 20 分前）" ]) # 長い処理のキューは 3 時間まで
      SolidQueue::ReadyExecution.where(queue_name: "mailers").first.then { fail_with!(_1.job, RuntimeError.new("x")) }
      expect(described_class.status[:problems]).to eq([ "失敗したジョブ 1 件" ])
      expect(described_class.status(now: 10.minutes.from_now)[:problems]).to include("動いているワーカーがありません")
    end
  end

  it "ジョブが使うキューは、すべて config/queue.yml のワーカーが受け持つ" do
    Rails.application.eager_load!
    used = ApplicationJob.descendants.map { _1.new.queue_name }.uniq + [ "mailers" ]
    workers = Rails.application.config_for(:queue)[:workers].flat_map { _1[:queues] }
    expect(workers).to match_array(used.uniq)
  end
end
