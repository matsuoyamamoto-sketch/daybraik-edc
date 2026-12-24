# frozen_string_literal: true

module Checks
  # 全例バッチ（DS-06 7 章）。check_runs に実行を記録し、症例ごとのトランザクションで評価・判定・クエリを書く（途中で失敗しても、
  # 済んだ症例の判定は有効）。評価は実行を依頼したときの版（その時点の最新の UAT 版・公開版）で行う。
  #
  #   run_id = Checks::Batch.request!(kind: "nightly", study_id:)         # システムの依頼（毎晩・版の更新時）。実行中があれば nil
  #   Checks::Batch.perform(study_id:, run_id:)                           # ジョブ（Checks::BatchJob）が呼ぶ
  #
  # 範囲（scope）: sites（施設番号）・checks（チェックの OID）・subjects（症例番号）。チェックを絞らない実行では、無効にした・
  # 定義からなくなったチェックの判定を void にする。試作では 1 つのジョブで症例を順に評価する（500 例ずつの並列は AWS の構築で）
  module Batch
    extend Db::Connection

    REQUEST_SQL = <<~SQL.squish
      INSERT INTO check_runs (study_id, kind, scope, study_version_id) VALUES ($1, $2, $3::jsonb, edc_study_version_id($1)) RETURNING id
    SQL
    RUN_SQL = "SELECT kind, status, scope, study_version_id FROM check_runs WHERE study_id = $1 AND id = $2 FOR UPDATE"
    START_SQL = "UPDATE check_runs SET status = 'running', subjects_total = $3 WHERE study_id = $1 AND id = $2 RETURNING id"
    PROGRESS_SQL = <<~SQL.squish
      UPDATE check_runs SET subjects_done = subjects_done + 1, evaluated = evaluated + $3, fails = fails + $4,
                            queries_issued = queries_issued + $5, queries_closed = queries_closed + $6, skipped_locked = skipped_locked + $7
       WHERE study_id = $1 AND id = $2 RETURNING id
    SQL
    FINISH_SQL = "UPDATE check_runs SET status = $3, error = $4 WHERE study_id = $1 AND id = $2 RETURNING id"
    ACTIVE_SQL = "SELECT 1 FROM check_runs WHERE study_id = $1 AND status IN ('queued', 'running') AND kind <> 'uat_trial' LIMIT 1"
    NOTIFY_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission IN ('check.run', 'audit.read') AND u.kind = 'human' AND u.email IS NOT NULL ORDER BY u.email
    SQL

    module_function

    # 実行中・待ちのバッチがあるか（Db::Scope の中で呼ぶ）
    def active?(study_id) = !conn.select_value(ACTIVE_SQL, "Checks", [ study_id ]).nil?

    # Db::Scope.write の中で実行を記録する（queued）。依頼者・経路は DB が文脈から入れる
    def insert!(study_id:, kind:, scope: {}) = conn.select_value(REQUEST_SQL, "Checks", [ study_id, kind, JSON.generate(scope) ]).to_i

    # システムの依頼（毎晩・版の更新時）。実行中・待ちのものがあれば作らない（nil）。コミットの後にジョブを積む
    def request!(kind:, study_id:, scope: {})
      ctx = RequestContext.system
      run_id = Db::Scope.write(ctx, studies: [ study_id ]) do
        next nil if active?(study_id) || DataCapture::Definition.current_version(study_id).nil?

        insert!(study_id:, kind:, scope:)
      end
      BatchJob.perform_later(study_id, run_id) if run_id
      run_id
    end

    # 準備中（UAT）・実施中の試験。システムの処理は試験を明示する（Db::Scope。RLS で試験の行が見えない）ため、試験の ID の採番の
    # 範囲をすべて並べて状態で絞る（開発の edc:dev:seed と同じ。試験は数百までの見込み。毎晩の依頼・施設への通知・下書きの期限切れで使う）
    def study_ids
      last = conn.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      Db::Scope.read(RequestContext.system(global_read: true), studies: (1..last).to_a) do
        Study.where(status: %w[setup active]).order(:id).pluck(:id)
      end
    end

    # 毎晩の依頼（DS-06 7 章）: 準備中（UAT）・実施中の試験ごとに依頼する。実行中のバッチがある試験は、終わってから依頼し直す
    def nightly!
      ids = study_ids
      ids.each { RequestJob.perform_later(_1, "nightly") }
      ids.size
    end

    # 処理の間は Db::WorkerLock を持つ（止まったバッチを StalledWork が見分ける）。評価したら真、何もしなければ nil
    def perform(study_id:, run_id:) = hold(study_id, run_id) { evaluate(study_id:, run_id:) }

    def hold(study_id, run_id, &) = Db::WorkerLock.hold("checks.batch.#{study_id}.#{run_id}", &)

    def evaluate(study_id:, run_id:)
      ctx = RequestContext.system
      run, subjects, index = Db::Scope.write(ctx, studies: [ study_id ]) do
        run, subjects = start!(study_id, run_id)
        [ run, subjects, run && Index.for(DataCapture::Definition.for_version(StudyVersion.find(run[:version_id]))) ]
      end
      return unless run

      checks = index.checks.select(&:batch?)
      checks = checks.select { run[:scope]["checks"].include?(_1.oid) } if run[:scope]["checks"].present?
      subjects.each do |subject_id|
        Db::Scope.write(ctx, studies: [ study_id ]) do
          subject = Subject.find_by!(study_id:, id: subject_id)
          counts = Engine.evaluate_subject(study_id:, subject:, index:, checks:, run_kind: "batch", check_run_id: run_id,
                                           stale: run[:scope]["checks"].blank?)
          conn.select_value(PROGRESS_SQL, "Checks", [ study_id, run_id, counts.evaluated, counts.fails, counts.issued, counts.closed,
                                                      counts.skipped_locked.to_i ])
        end
      end
      Db::Scope.write(ctx, studies: [ study_id ]) { conn.select_value(FINISH_SQL, "Checks", [ study_id, run_id, "done", nil ]) }
      true
    rescue StandardError => e
      Rails.logger.error("[Checks::Batch] #{study_id}/#{run_id}: #{e.class}: #{e.message}")
      fail!(study_id, run_id, e) if run_id
      raise
    end

    # queued → running。対象の症例（範囲で絞る）を返す。queued でなければ（二重の実行）何もしない
    def start!(study_id, run_id)
      kind, status, scope, version_id = conn.select_rows(RUN_SQL, "Checks", [ study_id, run_id ]).first
      return nil if status != "queued" || kind == "uat_trial"

      scope = scope.is_a?(String) ? JSON.parse(scope) : (scope || {})
      rel = Subject.where(study_id:)
      rel = rel.where(study_site_id: StudySite.where(study_id:, site_code: scope["sites"]).select(:id)) if scope["sites"].present?
      rel = rel.where(subject_no: scope["subjects"]) if scope["subjects"].present?
      ids = rel.order(:id).pluck(:id)
      conn.select_value(START_SQL, "Checks", [ study_id, run_id, ids.size ])
      [ { kind:, scope:, version_id: version_id.to_i }, ids ]
    end

    # 失敗の記録と、試験の DM（check.run）・QA（audit.read）への通知。記録したら true（終わっていれば何もしない）
    def fail!(study_id, run_id, error)
      Db::Scope.write(RequestContext.system, studies: [ study_id ]) do
        status = conn.select_value("SELECT status FROM check_runs WHERE study_id = $1 AND id = $2", "Checks", [ study_id, run_id ])
        next unless %w[queued running].include?(status)

        conn.select_value(FINISH_SQL, "Checks", [ study_id, run_id, "failed", "#{error.class}: #{error.message}"[0, 1000] ])
        study = Study.find(study_id)
        conn.select_rows(NOTIFY_SQL, "Checks", [ study_id ]).each do |email, locale, tz|
          Notify.mail(ChecksMailer, :batch_failed, to: email, locale:, time_zone: tz, study: study.oid, run_id:,
                                                   url: "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.study_check_runs_path(study_id)}")
        end
        true
      end
    rescue StandardError => e
      Rails.logger.error("[Checks::Batch] 失敗の記録ができません #{study_id}/#{run_id}: #{e.class}: #{e.message}")
      false
    end
  end
end
