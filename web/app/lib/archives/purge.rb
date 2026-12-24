# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tmpdir"

module Archives
  # DB からの削除（DS-13 9 章・決定 2・15。段階 16 の 16-4。2026-12-18 のユーザーの選択「1 つのコマンドで最後まで」）。管理タスク
  # bin/rails edc:archives:purge[試験 OID] だけが行う。接続は edc_migrator（SET ROLE edc_owner。config/database.yml の migrator。
  # アプリの接続には archive_purge_* の実行権がない）、経路 system・操作者はシステム。次の段を順に行い、各段の結果を表示する:
  #
  #   1. 前提（PurgeReadiness の 4 つと、決定を待つ申請がないこと）。足りなければ、揃えるジョブの名前を出して止まる
  #   2. 開始（archive_purge_begin。照合 → purging）
  #   3. 区画の切り離し（archive_purge_steps の文を 1 文ずつ、トランザクションの外で。DETACH … CONCURRENTLY と archive_purge_detached。
  #      監査証跡・アクセスログは archive_purge_detached だけで、切り離しと新しい空の区画を同時に）
  #   4. 追補（archive_purge_tail_rows の 5 つを addendum/ に。要約値と addendum/manifest.json（edc-archive-addendum/1。JCS））
  #   5. 追補を置いた後の独立した検証（アーカイブの中の検証ツール。--addendum-sha256）
  #   6. 完了（archive_purge_finish。照合・連鎖のつながり・削除 → purged）
  #
  # 途中で止まったら、同じコマンドで続きから進める（purging なら残りの切り離しの文から。追補は書き直す）。削除済みなら何もしない。
  #
  #   Purge.run("DEMO-005")   # => true（削除済み）/ false（止まった。理由を表示した）
  module Purge
    class Error < StandardError; end

    # 管理タスクの接続（DB ロール edc_migrator。SET ROLE edc_owner）。アプリの処理は使わない（本番のアプリのコンテナには資格情報を渡さない）
    class Connection < ActiveRecord::Base
      self.abstract_class = true
    end

    CONTEXT_SQL = <<~SQL.squish
      SELECT set_config('app.user_id', $1, false), set_config('app.test_assignment', '', false), set_config('app.study_ids', $2, false),
             set_config('app.channel', 'system', false), set_config('app.origin', 'system', false), set_config('app.request_id', $3, false),
             set_config('app.mcp_plan_id', '', false), set_config('app.tz', 'Asia/Tokyo', false), set_config('app.global_read', 'off', false),
             set_config('app.reason', '', false)
    SQL
    LAST_ID_SQL = "SELECT coalesce(pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass), 0)"
    STUDY_SQL = "SELECT id, status FROM studies WHERE oid = $1"
    ARCHIVE_SQL = <<~SQL.squish
      SELECT id, study_id, number, status, object_prefix, manifest_sha256, audit_through_seq, built_at, retain_until, object_lock_until,
             object_lock_at, purged_at
        FROM study_archives WHERE study_id = $1 AND status NOT IN ('failed', 'void') ORDER BY id DESC LIMIT 1
    SQL
    PENDING_SQL = "SELECT count(*) FROM study_lifecycle_requests WHERE study_id = $1 AND status = 'pending'"
    BEGIN_SQL = "SELECT archive_purge_begin($1)::text"
    STEPS_SQL = "SELECT step, sql FROM archive_purge_steps($1) ORDER BY step"
    TAIL_SQL = "SELECT line FROM archive_purge_tail_rows($1, $2) ORDER BY n"
    FINISH_SQL = "SELECT archive_purge_finish($1, $2::jsonb, $3::jsonb)::text"
    # 追補のファイル（DS-13 9.4。archive_purge_finish が求める 6 つのうち manifest 以外）
    TAILS = { "audit_events" => "addendum/audit_events.jsonl", "access_logs" => "addendum/access_logs.jsonl",
              "audit_chain" => "addendum/audit_chain.tsv", "role_assignments" => "addendum/role_assignments.jsonl",
              "users" => "addendum/users.jsonl" }.freeze
    FORMAT = "edc-archive-addendum/1"
    LOCK_TRIES = 120 # 約 10 分
    LOCK_PAUSE = 5
    MANIFEST = "addendum/manifest.json"
    LABELS = { "object_lock" => "保持期限（Object Lock）の記録", "audit_verify" => "アーカイブの後の監査証跡の連鎖の検証（合格）",
               "sig_verify" => "アーカイブの後の署名の検証（不一致 0）", "audit_export" => "アーカイブの範囲までの監査証跡の外部保管" }.freeze

    module_function

    def run(oid, out: $stdout)
      conn = connection
      found = find(conn, oid, out)
      return false unless found

      study_id, archive = found
      return done!(archive, out) if archive["status"] == "purged"

      begin!(conn, archive, out) or return false if archive["status"] == "finalized"
      detach!(conn, archive, out)
      addendum, report = addendum!(conn, archive, out)
      finish!(conn, archive, addendum, report, out)
      out.puts "試験 #{oid}（ID #{study_id}）のデータを DB から削除しました。"
      true
    ensure
      Connection.connection_pool.disconnect! if Connection.connected?
    end

    def connection
      Connection.establish_connection(:migrator) unless Connection.connected?
      Connection.lease_connection
    end

    # 試験と、確定の後のアーカイブ（finalized・purging・purged）。なければ理由を出して nil
    def find(conn, oid, out)
      ids = (1..conn.select_value(LAST_ID_SQL).to_i).to_a
      context!(conn, ids)
      study_id, status = conn.select_rows(STUDY_SQL, "Archives", [ oid.to_s ]).first
      return stop(out, "試験 #{oid} がありません。") unless study_id

      context!(conn, [ study_id ])
      archive = conn.select_all(ARCHIVE_SQL, "Archives", [ study_id ]).first
      unless archive && %w[finalized purging purged].include?(archive["status"])
        return stop(out, "試験 #{oid} は確定したアーカイブがありません（試験 #{status}、アーカイブ #{archive&.dig('status') || 'なし'}）。" \
                         "「終了とアーカイブ」の画面で確定の申請と承認をしてください。")
      end

      [ study_id.to_i, archive ]
    end

    def context!(conn, ids)
      conn.select_value(CONTEXT_SQL, "Archives", [ User::SYSTEM_ID.to_s, "{#{ids.join(',')}}", Edc::Ids.request_id ])
    end

    def done!(archive, out)
      out.puts "アーカイブ #{archive['number']} は DB から削除済みです（#{archive['purged_at']}）。何もしません。"
      true
    end

    # 前提を確かめてから開始する（DB も同じことを確かめる）。足りなければ揃えるジョブを出して false
    def begin!(conn, archive, out)
      missing = PurgeReadiness.check(conn, archive).reject { _1[:ok] }
      pending = conn.select_value(PENDING_SQL, "Archives", [ archive["study_id"] ]).to_i.positive?
      if missing.any? || pending
        out.puts "DB からの削除の前提がそろっていません。"
        missing.each { out.puts "  - #{LABELS.fetch(_1[:name])}: bin/rails #{_1[:job]} の後にもう一度" }
        out.puts "  - 決定を待つ申請があります（終了とアーカイブの画面で決定か取り下げ）" if pending
        return false
      end

      result = JSON.parse(conn.select_value(BEGIN_SQL, "Archives", [ archive["id"] ]))
      out.puts "1. 照合して開始しました（照合した表 #{result['compared']} 個、先に消した行 #{result['deleted'].values.sum} 件）。"
      true
    end

    # 区画の切り離し（1 文ずつ、トランザクションの外で）。途中で止まっていれば残りの文だけ
    def detach!(conn, archive, out)
      steps = conn.select_rows(STEPS_SQL, "Archives", [ archive["id"] ])
      retries = steps.sum { |_step, sql| execute_step(conn, sql) }
      out.puts "2. 区画を切り離しました（#{steps.size} 文#{"、ほかの処理を待ってやり直し #{retries} 回" if retries.positive?}）。"
    end

    # 監査証跡・アクセスログの切り離しは、全試験の書き込みを止める強いロックを 1 秒だけ待つ（DB の archive_purge_detached）。長い処理
    # （出力など）が動いていて取れなければ、間を空けてやり直す。=> やり直した回数
    def execute_step(conn, sql)
      tries = 0
      begin
        conn.execute(sql)
      rescue ActiveRecord::LockWaitTimeout
        tries += 1
        if tries >= LOCK_TRIES
          raise Error, "ほかの処理（出力など）が終わらず、区画を切り離せませんでした。終わった後に、同じコマンドで続きから進めてください"
        end

        sleep LOCK_PAUSE
        retry
      end
      tries
    end

    # 追補を書いて置き、置いた後に独立した検証を行う。=> [追補（DB に渡す形）, 検証の結果]
    def addendum!(conn, archive, out)
      prefix = archive["object_prefix"]
      Store.clear_addendum(prefix)
      addendum = Dir.mktmpdir("edc-addendum-") do |tmp|
        written = conn.transaction(isolation: :repeatable_read) { write_tails(conn, archive, Pathname(tmp)) }
        pack = finish_addendum(archive, Pathname(tmp), written)
        Store.place(prefix, tmp)
        pack
      end
      out.puts "3. 追補を置きました（監査証跡 #{addendum[:digests]['audit_events']['rows']} 行・アクセスログ " \
               "#{addendum[:digests]['access_logs']['rows']} 行・付与 #{addendum[:digests]['role_assignments']['rows']} 行・" \
               "利用者 #{addendum[:digests]['users']['rows']} 人）。"
      report = Store.with_folder(prefix) do |dir|
        Verify.report(dir, manifest_sha256: archive["manifest_sha256"], addendum_sha256: addendum[:manifest_sha256])
      end
      raise Error, "追補を置いた後の独立した検証で問題がありました: #{report['problems'].first(5).join(' / ')}" unless Verify.passed?(report)

      out.puts "4. 追補を置いた後の独立した検証に合格しました（#{report['tool']} #{report['tool_version']}、ファイル #{report['files_checked']} 個）。"
      [ addendum, report ]
    end

    # 追補の 5 つのファイルを書く。=> { 種類 => { rows, sha256, file, last: 最後の行 } }
    def write_tails(conn, archive, dir)
      TAILS.to_h do |kind, name|
        digest, last = LineFile.write(conn, TAIL_SQL, [ archive["id"], kind ], dir.join(name))
        [ kind, digest.merge("file" => name, "last" => last) ]
      end
    end

    # addendum/manifest.json（DS-13 9.4）を書き、DB に渡す {files, manifest_sha256, digests} を返す
    def finish_addendum(archive, dir, written)
      files = TAILS.values.map do |name|
        path = dir.join(name)
        kind = TAILS.key(name)
        { "name" => name, "rows" => written[kind]["rows"], "bytes" => File.size(path), "sha256" => ::Digest::SHA256.file(path).hexdigest }
      end
      chain = written["audit_chain"]
      last_hash, last_line = chain["last"]&.split("\t", 2)
      manifest = { "format" => FORMAT, "archive" => archive["number"],
                   "tables" => written.except("audit_chain").transform_values { _1.slice("rows", "sha256", "file") },
                   "audit_chain" => chain.slice("rows", "sha256", "file").merge(
                     "first_seq" => archive["audit_through_seq"].to_i + 1, "last_seq" => last_line && JSON.parse(last_line)["seq"],
                     "last_hash" => last_hash),
                   "files" => files }
      text = EdcSpec::Jcs.dump(manifest)
      File.binwrite(dir.join(MANIFEST), text)
      entry = { "name" => MANIFEST, "rows" => 0, "bytes" => text.bytesize, "sha256" => ::Digest::SHA256.hexdigest(text) }
      { files: files + [ entry ], manifest_sha256: entry["sha256"], digests: written.transform_values { _1.slice("rows", "sha256") } }
    end

    def finish!(conn, archive, addendum, report, out)
      result = JSON.parse(conn.select_value(FINISH_SQL, "Archives", [ archive["id"], addendum.to_json, report.to_json ]))
      out.puts "5. 照合して削除しました（削除した行 #{result['deleted'].values.sum} 件、監査証跡の切れ目 #{result['audit_cut_seq']}、" \
               "ライブラリの参照を外したフォーム #{result['library_forms']} 個）。"
    end

    def stop(out, message)
      out.puts message
      nil
    end
  end
end
