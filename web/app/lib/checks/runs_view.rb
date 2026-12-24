# frozen_string_literal: true

module Checks
  # エディットチェックの実行状況の画面（DS-06 9 章）の読み取り: 試験の check_runs の一覧と、チェックごとの集計。Db::Scope の中で呼ぶ
  module RunsView
    extend Db::Connection

    RUNS_SQL = <<~SQL.squish
      SELECT r.id, r.kind, r.status, r.scope, v.kind AS version_kind, v.seq, v.version_label, u.login, r.channel, r.requested_at,
             r.started_at, r.finished_at, r.subjects_total, r.subjects_done, r.evaluated, r.fails, r.queries_issued, r.queries_closed,
             r.skipped_locked, r.mismatches, r.error
        FROM check_runs r JOIN study_versions v ON v.study_id = r.study_id AND v.id = r.study_version_id
        JOIN users u ON u.id = r.requested_by
       WHERE r.study_id = $1 ORDER BY r.id DESC LIMIT 100
    SQL
    # チェックごとの今の判定と、そのシステムクエリ（DS-06 9 章。DM がチェックの見直しに使う）
    SUMMARY_SQL = <<~SQL.squish
      SELECT cr.check_oid, count(DISTINCT cr.id) FILTER (WHERE cr.outcome = 'fail'),
             count(DISTINCT q.id) FILTER (WHERE q.status IN ('open', 'answered')),
             count(DISTINCT q.id) FILTER (WHERE q.close_kind = 'data_correct')
        FROM check_results cr LEFT JOIN queries q ON q.study_id = cr.study_id AND q.check_result_id = cr.id
       WHERE cr.study_id = $1 GROUP BY cr.check_oid ORDER BY cr.check_oid
    SQL

    module_function

    def runs(study_id) = conn.select_all(RUNS_SQL, "CheckRuns", [ study_id ])
    def summary(study_id) = conn.select_rows(SUMMARY_SQL, "CheckRuns", [ study_id ])
  end
end
