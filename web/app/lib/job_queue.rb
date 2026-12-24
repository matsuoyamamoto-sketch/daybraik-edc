# frozen_string_literal: true

# ジョブのキュー（Solid Queue）の見張りと片付け（DS-01 10.6、OI-B22）
#
#   JobQueue.recover!  # 定期処理 edc:jobs:resume: ワーカーが突然止まって失敗になったジョブを続ける => { retried:, dropped: }
#   JobQueue.status    # 定期処理 edc:jobs:queue_check: 待ち・失敗・動いているワーカーの数と、問題の文（problems）
#
# ワーカーを普通に止めた（SIGTERM）ときは、途中のジョブは Solid Queue が待ちに戻す。突然止まった（強制終了・メモリ不足）ときは、
# 5 分ほどで失敗の一覧に移るので、ここで続ける。
module JobQueue
  INTERRUPTED = [ SolidQueue::Processes::ProcessPrunedError, SolidQueue::Processes::ProcessExitError,
                  SolidQueue::Processes::ProcessMissingError ].map(&:name).freeze
  # 状態を業務の表に持ち、ほかの定期処理（exports・archives・resume・毎晩の検証）が拾い直すもの。キューの側では捨てる
  RESUMED_ELSEWHERE = %w[Exports::BuildJob Archives::BuildJob Archives::ObjectLockJob Archives::DisposeJob Checks::BatchJob
                         Release::MigrateJob Randomization::VerifyJob Signatures::VerifyJob].freeze
  RETRY_FOR = 24.hours   # 積んでからこれを過ぎたものは続けない（流すたびにワーカーを止めるジョブを繰り返さない）
  WAIT_LIMITS = Hash.new(15.minutes).merge(%w[checks randomization exports archives].index_with(3.hours)).freeze

  module_function

  def enabled? = ActiveJob::Base.queue_adapter_name == "solid_queue"

  def recover!(now: Time.current)
    counts = { retried: 0, dropped: 0 }
    failures.select { INTERRUPTED.include?(_1.exception_class) }.each do |f|
      if RESUMED_ELSEWHERE.include?(f.job.class_name)
        f.discard
        counts[:dropped] += 1
      elsif f.job.created_at > now - RETRY_FOR
        f.retry
        counts[:retried] += 1
      end
    end
    counts
  end

  def status(now: Time.current)
    waiting = SolidQueue::ReadyExecution.group(:queue_name).pluck(:queue_name, Arel.sql("count(*)"), Arel.sql("min(created_at)"))
    workers = SolidQueue::Process.where(kind: "Worker", last_heartbeat_at: (now - SolidQueue.process_alive_threshold)..).count
    failed = failures
    problems = waiting.select { |queue, _, oldest| oldest < now - WAIT_LIMITS[queue] }
                      .map { |queue, count, oldest| "#{queue} の待ち #{count} 件（最も古いものは #{((now - oldest) / 60).floor} 分前）" }
    problems.unshift("動いているワーカーがありません") if workers.zero?
    problems << "失敗したジョブ #{failed.size} 件" if failed.any?
    { waiting: waiting.sum { _2 }, running: SolidQueue::ClaimedExecution.count, scheduled: SolidQueue::ScheduledExecution.count,
      workers:, failed:, problems: }
  end

  def failures = SolidQueue::FailedExecution.includes(:job).order(:id).to_a
end
