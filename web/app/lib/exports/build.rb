# frozen_string_literal: true

require "tmpdir"

module Exports
  # 出力のワーカー（DS-12 5 章・7.2〜7.3）。1 件の依頼を処理する:
  #
  #   1. REPEATABLE READ のトランザクションで export_start（抽出時点）→ 行を読んでファイルを書く → 置き場所に置く → export_finish → コミット
  #      （経路は system、操作者は依頼者。このトランザクションでは監査証跡を書かない。決定 13）
  #   2. コミットの後に別のトランザクションで export_record_complete（監査証跡 export.complete）
  #   3. 失敗は取り消して 3 回まで（行が多すぎる表の PDF は作り直しても同じなので 1 回。Records::TooLarge）。だめなら export_fail（failed、監査証跡 export.fail。システムの操作者で記録する。
  #      依頼者の付与が取り消されていても記録できるように）
  #
  # 割付群（15-8。DS-12 7.5・決定 9）は 1 を非盲検の接続（edc_unblinded）で行う。edc_unblinded は版の表を読めないので、先に主の接続で
  # 今の版を読み、開始（export_start）が同じ版を結んだことを確かめる（違えば取り消して、3 回までの作り直しで読み直す）。2・3 は主の接続
  # （export_record_complete・export_fail は所有者の権限で、割付群を読まない）
  #
  # 完了・失敗はメールで知らせず、出力の画面の一覧（作成中は 5 秒ごとに読み直す）だけで知らせる（2026-12-14 のユーザーの決定。DS-12 決定 25）
  #
  #   Exports::Build.run(study_id, job_id)   # => :done / :failed / :skipped
  #   Exports::Build.run_pending!            # 処理待ちと、完了の記録の前に止まった依頼を処理する（定期処理。edc:jobs:exports）
  module Build
    class VersionChanged < StandardError; end

    JOB_SQL = "SELECT id, study_id, number, kind, status, requested_by, audited_at FROM export_jobs WHERE id = $1"
    PENDING_SQL = <<~SQL.squish
      SELECT study_id, id FROM export_jobs
       WHERE status = 'queued' OR (status = 'done' AND audited_at IS NULL) ORDER BY requested_at, id
    SQL

    module_function

    def run(study_id, job_id)
      job = find(study_id, job_id)
      return :skipped unless job

      if job["status"] == "done" && job["audited_at"].nil?
        record_complete(job, worker_ctx(job))
        return :done
      end
      return :skipped unless job["status"] == "queued"

      ctx = worker_ctx(job)
      error = nil
      Settings::ATTEMPTS.times do
        produce(ctx, job)
        error = nil
        break
      rescue StandardError => e
        error = e
        Rails.logger.warn("[exports] #{job['number']} の作成に失敗しました: #{e.class}: #{e.message}")
        break if e.is_a?(Records::TooLarge) # 行が多すぎる PDF は作り直しても同じ（15-6）
        break unless find(study_id, job_id)&.dig("status") == "queued" # ほかの処理が先に終えた
      end
      return fail!(job, error) if error && find(study_id, job_id)&.dig("status") == "queued"
      return :skipped if error

      record_complete(job, ctx)
      :done
    end

    def run_pending!
      ids = Db::Scope.read(RequestContext.system(global_read: true), studies: all_study_ids + [ 0 ]) do
        ApplicationRecord.lease_connection.select_rows(PENDING_SQL, "Exports")
      end
      ids.map { |study_id, id| run(study_id.to_i, id.to_i) }
    end

    # 期限を過ぎた zip のパスワードを消す（DS-12 7.7。定期処理。edc:jobs:exports）。消した数を返す
    def purge_passwords!
      Db::Scope.write(RequestContext.system, studies: []) { |st| st.connection.select_value("SELECT export_passwords_purge()", "Exports").to_i }
    end

    def find(study_id, job_id)
      Db::Scope.read(RequestContext.system(global_read: study_id.zero?), studies: [ study_id ]) do
        ApplicationRecord.lease_connection.select_all(JOB_SQL, "Exports", [ job_id ]).first
      end
    end

    def worker_ctx(job)
      requester = User.find(job["requested_by"])
      RequestContext.new(request_id: Edc::Ids.request_id, actor: requester, channel: "system", origin: "system",
                         tz: requester.time_zone.presence || "Asia/Tokyo")
    end

    def produce(ctx, job)
      return produce_unblinded(ctx, job) if job["kind"] == "rand_assignments"

      Db::Scope.write(ctx, studies: [ job["study_id"].to_i ], isolation: :repeatable_read) do |st|
        conn = st.connection
        conn.select_all("SELECT status FROM export_start($1)", "Exports", [ job["id"] ])
        package(conn, ctx, job)
      end
    end

    # 割付群（15-8）: 非盲検の接続の REPEATABLE READ で、開始・割付の行・ファイル・終了
    def produce_unblinded(ctx, job)
      study_id = job["study_id"].to_i
      version = Db::Scope.read(ctx, studies: [ study_id ]) do |st|
        st.connection.select_all(Package::CURRENT_VERSION_SQL, "Exports", [ study_id ]).first
      end
      Db::Scope.unblinded(ctx, studies: [ study_id ], isolation: :repeatable_read) do |st|
        conn = st.connection
        started = conn.select_value("SELECT study_version_id FROM export_start($1)", "Exports", [ job["id"] ])
        raise VersionChanged, "版が変わりました（読んだ版 #{version&.dig('id')}、開始の版 #{started}）" unless started.to_s == version&.dig("id").to_s

        package(conn, ctx, job, version:)
      end
    end

    def package(conn, ctx, job, version: nil)
      conn.select_rows("SELECT set_config('statement_timeout', $1, true), set_config('idle_in_transaction_session_timeout', $1, true)",
                       "Exports", [ Settings::TIME_LIMIT ])
      Dir.mktmpdir("edc-export-") do |tmp|
        out = Package.new(conn, job["id"], ctx.actor, version:).write(tmp)
        conn.select_all("SELECT status FROM export_finish($1, $2::jsonb, $3, $4::jsonb, $5)", "Exports",
                        [ job["id"], out[:files].to_json, out[:manifest_sha256], out[:warnings].to_json, out[:password] && Password.encrypt(out[:password]) ])
      end
    end

    def record_complete(job, ctx)
      Db::Scope.write(ctx, studies: [ job["study_id"].to_i ]) do |st|
        st.connection.select_value("SELECT export_record_complete($1)", "Exports", [ job["id"] ])
      end
    end

    def fail!(job, error)
      message = (error.is_a?(Records::TooLarge) ? error.message : "#{error.class.name.demodulize}: #{error.message}").squish.truncate(2000)
      ctx = RequestContext.system(global_read: job["study_id"].to_i.zero?)
      Db::Scope.write(ctx, studies: [ job["study_id"].to_i ]) do |st|
        st.connection.select_value("SELECT export_fail($1, $2)", "Exports", [ job["id"], message ])
      end
      :failed
    end

    def all_study_ids
      last = ApplicationRecord.lease_connection.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      (1..last).to_a
    end
  end
end
