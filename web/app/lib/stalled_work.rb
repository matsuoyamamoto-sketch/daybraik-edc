# frozen_string_literal: true

# 展開・再起動・異常終了で止まった処理の拾い直し（OI-B22。運用設計書 4 章、OP-05 4 章）。数分ごとの定期処理 edc:jobs:resume が呼ぶ。
# 出力とアーカイブは edc:jobs:exports・edc:jobs:archives が拾い直すので、ここでは残りの 2 つを扱う:
#
#   1. 公開の後のフォームの移行（DS-11 8 章）: まだ付け替えていないフォームがある版と、付け替えは済んだが後の処理（自動計算の
#      やり直し・全例バッチの依頼）の前に止まった版を続ける
#   2. 全例バッチ（DS-06 7 章）: 待ちのまま残ったものは流す。「実行中」のままワーカーのいないものは失敗にし（DM・QA に知らせる）、
#      毎晩・公開の後のものはシステムが依頼し直す。手動のものは、人が依頼し直す
#
# 動いているワーカーがいるかは Db::WorkerLock で見分ける（時間では決めない。大きな試験のバッチを途中で失敗にしないため）
#
#   StalledWork.resume!   # => { migrations:, batches:, failed: }
module StalledWork
  class Stopped < StandardError; end

  GRACE = 10.minutes       # 積んだばかりのジョブ・終わったばかりの移行には手を出さない
  RETRY_LIMIT = 3          # 同じ種類の失敗が 24 時間にこの数になったら、依頼し直さない（流すたびに落ちるバッチを繰り返さない）
  PENDING_SQL = "SELECT DISTINCT study_id, version_id FROM release_migrations WHERE status = 'pending' ORDER BY study_id, version_id"
  # 本番の承認でできた今の公開版で、付け替えは済み、全例バッチの要る変更があるのに、公開の後の全例バッチの記録がない
  UNFINISHED_SQL = <<~SQL.squish
    SELECT m.study_id, m.version_id FROM release_migrations m
      JOIN release_approvals a ON a.study_id = m.study_id AND a.version_id = m.version_id
     WHERE m.version_id = (SELECT max(v.id) FROM study_versions v WHERE v.study_id = m.study_id AND v.kind = 'published')
       AND NOT EXISTS (SELECT 1 FROM check_runs r WHERE r.study_id = m.study_id
                          AND ((r.kind = 'publish_recheck' AND r.study_version_id = m.version_id)
                               OR (r.status IN ('queued', 'running') AND r.kind <> 'uat_trial')))
     GROUP BY m.study_id, m.version_id
    HAVING bool_and(m.status = 'done') AND bool_or(m.migration IN ('recheck', 'constraint')) AND max(m.done_at) < $1
     ORDER BY m.study_id
  SQL
  RUNS_SQL = <<~SQL.squish
    SELECT study_id, id, kind, status FROM check_runs
     WHERE kind <> 'uat_trial' AND (status = 'running' OR (status = 'queued' AND requested_at < $1)) ORDER BY id
  SQL
  FAILURES_SQL = "SELECT count(*) FROM check_runs WHERE study_id = $1 AND kind = $2 AND status = 'failed' AND finished_at > $3"

  module_function

  def resume!(now: Time.current)
    counts = { migrations: 0, batches: 0, failed: 0 }
    # 移行を先に（終わるまで施設が入力できない）
    rows(PENDING_SQL).each { |s, v| step(counts, :migrations, "移行 #{s}/#{v}") { Release::Migrate.run(s, v) } }
    rows(UNFINISHED_SQL, now - GRACE).each { |s, v| step(counts, :migrations, "移行の後の処理 #{s}/#{v}") { Release::Migrate.finish(s, v) } }
    rows(RUNS_SQL, now - GRACE).each do |s, id, kind, status|
      step(counts, :batches, "全例バッチ #{s}/#{id}") { status == "queued" ? run_queued(s, id) : restart(s, id, kind, now) }
    end
    counts
  end

  # 1 件の誤りで残りを止めない
  def step(counts, key, label)
    counts[key] += 1 if yield
  rescue StandardError => e
    counts[:failed] += 1
    Rails.logger.error("[stalled_work] #{label}: #{e.class}: #{e.message}")
  end

  def run_queued(study_id, run_id)
    Checks::Batch.perform(study_id:, run_id:)
  end

  # ワーカーがいなければ（ロックが取れれば）失敗にして、システムの依頼なら依頼し直す
  def restart(study_id, run_id, kind, now)
    stopped = Checks::Batch.hold(study_id, run_id) do
      Checks::Batch.fail!(study_id, run_id, Stopped.new("ワーカーが途中で止まりました"))
    end
    return false unless stopped

    Checks::Batch.request!(kind:, study_id:) if kind != "manual" && failures(study_id, kind, now) < RETRY_LIMIT
    true
  end

  def failures(study_id, kind, now)
    Db::Scope.read(RequestContext.system, studies: [ study_id ]) do |st|
      st.connection.select_value(FAILURES_SQL, "StalledWork", [ study_id, kind, now - 24.hours ]).to_i
    end
  end

  def rows(sql, *binds)
    ids = Checks::Batch.study_ids
    return [] if ids.empty?

    Db::Scope.read(RequestContext.system, studies: ids) { |st| st.connection.select_rows(sql, "StalledWork", binds) }
  end
end
