# frozen_string_literal: true

module StudyLifecycle
  # 「終了とアーカイブ」の画面（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの選択でサイドバーの独立した画面にした）に渡す値。
  # 試験全体の study.lifecycle か study.lifecycle_approve を持つ人だけ（でなければ nil）。Db::Scope の中で呼ぶ。
  #
  #   View.new(ctx:, study:).props(first_reauth:)
  #   # => { status:, closed_at:, retention_years:, retain_until:, retain_until_preview:, preconditions:, current:, history:, archive:（16-2 の
  #   #      作成の進み具合・結果と作り直しの URL。16-4 の確定の後は DB からの削除の前提 purge_readiness と進み具合 purge）,
  #   #      can_request:（申請できる種類の配列）, can_decide:, can_reject:, can_withdraw:, preconditions_changed:, sign:, urls: }
  class View
    include Db::Connection
    include RouteHelpers

    STUDY_SQL = "SELECT status, closed_at, retain_until, retention_years, oid FROM studies WHERE id = $1"
    PRECONDITIONS_SQL = "SELECT name, ok, detail::text AS detail FROM study_close_preconditions($1)"
    REQUESTS_SQL = <<~SQL.squish
      SELECT r.id, r.number, r.kind, r.status, r.reason, r.requested_by, r.requested_at, r.decided_by, r.decided_at, r.decision_comment,
             a.signer_name, a.signer_login, a.signed_at
        FROM study_lifecycle_requests r LEFT JOIN study_lifecycle_approvals a ON a.lifecycle_request_id = r.id
       WHERE r.study_id = $1 ORDER BY r.id DESC LIMIT 20
    SQL
    # 最後のアーカイブ（16-2 の作成の進み具合・結果。DS-13 7.1〜7.4）。表の行は盲検の部分の表と利用者の一覧（監査証跡の連鎖を除く）。
    # 表の要約値の SHA-256 は、確定の承認で DB が署名する内容（study_lifecycle_approve の tables_sha256）と同じ式（16-4）
    ARCHIVE_SQL = <<~SQL.squish
      SELECT study_id, number, status, requested_at, snapshot_at, built_at, unblinded_at, verified_at, error, object_prefix, manifest_sha256,
             jsonb_array_length(coalesce(files, '[]')) AS files,
             (SELECT sum((d.value ->> 'rows')::numeric) FROM jsonb_each(coalesce(table_digests, '{}')) d WHERE d.key <> 'audit_chain') AS rows,
             verification ->> 'tool' AS tool, verification ->> 'tool_version' AS tool_version,
             verification ->> 'files_checked' AS files_checked, verification ->> 'tables_checked' AS tables_checked,
             encode(sha256(convert_to(table_digests::text, 'UTF8')), 'hex') AS tables_sha256, audit_through_seq, retain_until,
             finalized_at, object_lock_until, object_lock_at, purge_started_at, purged_at, cardinality(purge_detached) AS detached,
             (SELECT sum(c.value::numeric) FROM jsonb_each_text(coalesce(purge_counts, '{}')) c) AS deleted, addendum_verified_at
        FROM study_archives WHERE study_id = $1 ORDER BY id DESC LIMIT 1
    SQL
    RETRYABLE = %w[failed void].freeze
    # 確定の後（DB からの削除の前提と進み具合を出す。16-4）
    FINALIZED = %w[finalized purging purged].freeze
    # 区画の表（DB からの削除で切り離す表の数。DS-13 9.3）
    PARTITIONED_SQL = "SELECT count(*) FROM edc_archive_tables WHERE detach_order IS NOT NULL"
    # 試験の状態ごとに申請できる種類（DS-13 6.2）。確定（16-4）は終了した試験で、今のアーカイブが検証済みのとき
    REQUESTABLE = { "active" => %w[close], "closed" => %w[finalize reopen] }.freeze

    def initialize(ctx:, study:)
      @ctx = ctx
      @study = study
    end

    # 試験全体の申請か承認の権限を持つか（サイドバー・画面を出すか）
    def available? = can_request? || can_approve?

    def props(first_reauth:)
      return nil unless available?

      status, closed_at, retain_until, years, oid = conn.select_rows(STUDY_SQL, "StudyLifecycle", [ @study.id ]).first
      pre = preconditions
      rows = conn.select_all(REQUESTS_SQL, "StudyLifecycle", [ @study.id ]).to_a
      names = Signatures::Display.user_names(rows.flat_map { [ _1["requested_by"], _1["decided_by"] ] })
      pending = rows.find { _1["status"] == "pending" }
      # 廃棄・保存期間の延長（全体の権限。16-5）の申請は、全体のアーカイブの画面で決める（ここでは見せるだけ）
      ours = pending && Requests::KINDS.include?(pending["kind"])
      own = ours && pending["requested_by"].to_i == @ctx.actor.id
      archive = archive(status)
      changed = pending&.dig("kind") == "close" && !pre.all? { _1[:ok] }
      { status:, oid:, closed_at: Signatures::Display.time(closed_at, nil), retention_years: years.to_i, retain_until: retain_until&.to_s,
        retain_until_preview: (Time.current.in_time_zone("Asia/Tokyo").to_date + years.to_i.years).iso8601,
        preconditions: pre,
        current: pending && entry(pending, names),
        history: rows.reject { _1["status"] == "pending" }.map { entry(_1, names) },
        archive:,
        can_request: can_request? && pending.nil? ? requestable(status, pre, archive) : [],
        can_decide: can_approve? && ours.present? && !own && !changed,
        can_reject: can_approve? && ours.present? && !own,
        can_withdraw: own.present?,
        preconditions_changed: changed,
        sign: { signer_name: "#{@ctx.actor.display_name}（#{@ctx.actor.login}）", first_reauth: },
        urls: urls(pending) }
    end

    private

    def can_request? = permitted?("study.lifecycle")
    def can_approve? = permitted?("study.lifecycle_approve")

    # 試験全体の付与（DB の edc_lifecycle_permission と同じ）
    def permitted?(permission)
      @permitted ||= {}
      return @permitted[permission] if @permitted.key?(permission)

      @permitted[permission] = Sites::Visibility.all_sites?(@ctx, @study.id, permission)
    end

    # 終了は条件をすべて満たすとき、確定は今のアーカイブが検証済みのとき（DB の edc_lifecycle_state_problem と同じ）
    def requestable(status, pre, archive)
      REQUESTABLE.fetch(status, []).select do |kind|
        case kind
        when "close" then pre.all? { _1[:ok] }
        when "finalize" then archive&.dig(:status) == "verified"
        else true
        end
      end
    end

    def preconditions
      conn.select_all(PRECONDITIONS_SQL, "StudyLifecycle", [ @study.id ]).map do |r|
        detail = JSON.parse(r["detail"])
        { name: r["name"], ok: r["ok"] == true, count: detail["count"] }
      end
    end

    # 作り直し（retry）は、終了した試験で、アーカイブが失敗・無効のとき（承認の前に失敗したアーカイブはない）。試験全体の study.lifecycle
    def archive(status)
      r = conn.select_all(ARCHIVE_SQL, "StudyLifecycle", [ @study.id ]).first or return nil
      retry_ok = can_request? && status == "closed" && RETRYABLE.include?(r["status"])
      verified = r["tool"] && { tool: "#{r['tool']} #{r['tool_version']}", files: r["files_checked"].to_i, tables: r["tables_checked"].to_i }
      { number: r["number"], status: r["status"], requested_at: time(r["requested_at"]), snapshot_at: time(r["snapshot_at"]),
        built_at: time(r["built_at"]), unblinded_at: time(r["unblinded_at"]), verified_at: time(r["verified_at"]), error: r["error"],
        location: r["built_at"] && r["object_prefix"], manifest_sha256: r["manifest_sha256"], files: r["built_at"] && r["files"].to_i,
        rows: r["built_at"] && r["rows"].to_i, verification: verified, tables_sha256: r["built_at"] && r["tables_sha256"],
        retain_until: r["retain_until"]&.to_s, finalized_at: time(r["finalized_at"]),
        purge_readiness: FINALIZED.include?(r["status"]) ? readiness(r) : nil,
        purge: FINALIZED.include?(r["status"]) ? purge(r) : nil,
        retry_url: retry_ok ? url_helpers.retry_archive_study_lifecycle_path(@study.id) : nil }
    end

    # DB からの削除の前提（確定の後。Archives::PurgeReadiness。DS-13 9.1）
    def readiness(r)
      Archives::PurgeReadiness.check(conn, r).map do |c|
        { name: c[:name], ok: c[:ok], at: time(c[:at]), value: c[:value] }
      end
    end

    # DB からの削除の進み具合（管理タスク。DS-13 9.2〜9.5）
    def purge(r)
      { started_at: time(r["purge_started_at"]), finished_at: time(r["purged_at"]), detached: r["detached"].to_i,
        tables: conn.select_value(PARTITIONED_SQL, "StudyLifecycle").to_i, deleted: r["purged_at"] && r["deleted"].to_i,
        verified_at: time(r["addendum_verified_at"]) }
    end

    def time(value) = Signatures::Display.time(value, nil)

    def entry(r, names)
      { id: r["id"].to_i, number: r["number"], kind: r["kind"], status: r["status"], reason: r["reason"],
        requested_by: names[r["requested_by"].to_i], requested_at: Signatures::Display.time(r["requested_at"], nil),
        own: r["requested_by"].to_i == @ctx.actor.id, decided_by: names[r["decided_by"].to_i],
        decided_at: Signatures::Display.time(r["decided_at"], nil), comment: r["decision_comment"],
        signature: r["signer_name"] && { signer: "#{r['signer_name']}（#{r['signer_login']}）", at: Signatures::Display.time(r["signed_at"], nil) } }
    end

    # locks・queries: 条件を満たすための画面（見られる人だけ）
    def urls(pending)
      id = pending && Requests::KINDS.include?(pending["kind"]) ? pending["id"].to_i : nil
      can_locks = %w[form.lock form.unlock_approve].any? { Access::Policy.allowed?(@ctx, _1, study: @study.id) }
      { request: url_helpers.request_study_lifecycle_path(@study.id),
        approve: id && url_helpers.approve_study_lifecycle_path(@study.id, id),
        reject: id && url_helpers.reject_study_lifecycle_path(@study.id, id),
        withdraw: id && url_helpers.withdraw_study_lifecycle_path(@study.id, id),
        locks: can_locks ? url_helpers.locks_path(@study.id) : nil,
        queries: Access::Policy.allowed?(@ctx, "query.read", study: @study.id) ? url_helpers.queries_path(@study.id) : nil }
    end
  end
end
