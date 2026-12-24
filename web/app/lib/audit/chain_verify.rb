# frozen_string_literal: true

module Audit
  # 監査証跡の連鎖の毎日の検証（DS-01 7.6。段階 16 の 16-4。2026-12-18 のユーザーの選択「16-4 で 2 つとも作る」）。毎日の定期処理
  # （edc:jobs:audit_verify）が、試験ごと（全体の区画 0 も）に、DB の audit_verify_chain で連番・連鎖・ハッシュ・末尾（audit_heads）を
  # 確かめ、結果を audit_verifications（追記のみ）に記録する。DB からの削除（DS-13 9.1）は、アーカイブの作成の後のこの記録（合格）を求める。
  #
  # - 前回の合格の位置（through_seq・last_hash）の次から続けて確かめる。月に 1 回（前回の全件の合格から 30 日）は先頭から全件（full_scan）。
  # - DB から削除した試験（DS-13 9 章）の先頭は、切り離した監査証跡の末尾（purge_audit_seq・hash）の次（その前はアーカイブと追補にある）。
  #   削除の途中（purging）の試験は飛ばす。
  # - 不一致があれば、監査証跡 audit.verify（結果・最初の不一致の連番・種類）を残し、その試験の audit.read を持つ人（QA）と、全体の
  #   user.admin を持つ人（システム管理者）にメールで知らせる（試験 OID・連番・種類だけ。臨床データは書かない）。
  #   合格のときは監査証跡に書かない（記録は audit_verifications に残る。書くたびに連鎖に 1 行増えるため）。
  # - 誤り・時間切れで検証できなかった試験があれば、残りの試験を終えてから、システム管理者にメールで知らせる（JobAlert）。
  #
  #   ChainVerify.run(study_id)   # => { ok:, checked:, from:, through:, full_scan: } / :skipped
  #   ChainVerify.run_all!        # => { studies:, ok:, mismatches:, failed: }
  module ChainVerify
    FULL_EVERY = 30.days
    ZERO = "0" * 64
    FULL_SQL = "SELECT max(run_at) FROM audit_verifications WHERE study_id = $1 AND ok AND full_scan"
    LAST_SQL = "SELECT through_seq, encode(last_hash, 'hex') FROM audit_verifications WHERE study_id = $1 AND ok ORDER BY id DESC LIMIT 1"
    VERIFY_SQL = <<~SQL.squish
      SELECT ok, checked, verified_through_seq, encode(verified_hash, 'hex'), first_bad_seq, problem
        FROM audit_verify_chain($1, $2, decode($3, 'hex'))
    SQL
    INSERT_SQL = <<~SQL.squish
      INSERT INTO audit_verifications (study_id, from_seq, through_seq, last_hash, ok, first_bad_seq, problem, full_scan, request_id)
      VALUES ($1, $2, $3, decode($4, 'hex'), $5, $6, $7, $8, $9)
    SQL
    TIME_LIMIT = "1800s" # 出力・アーカイブの 1 段と同じ 30 分
    OID_SQL = "SELECT oid FROM studies WHERE id = $1"
    RECIPIENTS_SQL = Signatures::Verify::RECIPIENTS_SQL

    module_function

    def run(study_id, now: Time.current)
      ctx = RequestContext.system(global_read: study_id.zero?)
      Db::Scope.write(ctx, studies: study_id.zero? ? [] : [ study_id ]) do |st|
        conn = st.connection
        next :skipped if conn.select_value(ExternalExport::PURGING_SQL, "Audit", [ study_id ]).to_i.positive?

        full, from, prev = start_point(conn, study_id, now)
        ok, checked, through, last_hash, bad, problem = verify_chain(conn, study_id, from, prev)
        conn.exec_query(INSERT_SQL, "Audit", [ study_id, from, through, last_hash, ok, bad, problem, full, ctx.request_id ])
        mismatch!(conn, study_id, from:, through:, bad:, problem:, full:) unless ok
        { ok:, checked: checked.to_i, from:, through: through.to_i, full_scan: full }
      end
    end

    def run_all!
      ids = study_ids + [ 0 ]
      errors = {}
      results = ids.map do |id|
        run(id)
      rescue StandardError => e
        errors[id] = e
        Rails.logger.error("[audit_verify] 試験 #{id} の連鎖の検証に失敗しました: #{e.class}: #{e.message}")
        nil
      end
      JobAlert.failed("audit_verify", errors)
      checked = results.grep(Hash)
      { studies: ids.size, ok: checked.count { _1[:ok] }, mismatches: checked.count { !_1[:ok] }, failed: errors.size }
    end

    # 監査証跡の区画を持つすべての試験（終了・アーカイブ・廃棄の後も監査証跡は DB に残る）
    def study_ids
      conn = ApplicationRecord.lease_connection
      last = conn.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      Db::Scope.read(RequestContext.system(global_read: true), studies: (1..last).to_a) { Study.order(:id).pluck(:id) }
    end

    # [全件か, 開始の連番, 直前の hash]。全件は先頭（DB から削除した試験は切り離した末尾の次）から
    def start_point(conn, study_id, now)
      base_seq, base_hash = conn.select_rows(ExternalExport::CUT_SQL, "Audit", [ study_id ]).first
      base_seq = base_seq.to_i
      base_hash ||= ZERO
      last_full = conn.select_value(FULL_SQL, "Audit", [ study_id ])
      return [ true, base_seq + 1, base_hash ] if last_full.nil? || Time.zone.parse(last_full.to_s) < now - FULL_EVERY

      through, hash = conn.select_rows(LAST_SQL, "Audit", [ study_id ]).first
      through.to_i >= base_seq ? [ false, through.to_i + 1, hash ] : [ false, base_seq + 1, base_hash ]
    end

    # => [ok, checked, through_seq, last_hash（16 進）, first_bad_seq, problem]。全件は 800 万件で 1 分あまりかかる（DS-14 11.1）ため、
    # アプリの接続の上限（30 秒）をこの検証の間だけ延ばす
    def verify_chain(conn, study_id, from, prev)
      rows = Db::TimeLimit.extend(conn, TIME_LIMIT) { conn.select_rows(VERIFY_SQL, "Audit", [ study_id, from, prev ]) }
      ok, checked, through, hash, bad, problem = rows.first
      [ ok == true, checked, through.to_i, hash, bad, problem ]
    end

    def mismatch!(conn, study_id, from:, through:, bad:, problem:, full:)
      Audit.record(action: "audit.verify", study: study_id.zero? ? :global : study_id,
                   new_value: { ok: false, from_seq: from, through_seq: through, first_bad_seq: bad, problem:, full_scan: full })
      Audit.flush!
      routes = Rails.application.routes.url_helpers
      study = study_id.zero? ? nil : conn.select_value(OID_SQL, "Audit", [ study_id ])
      params = { study:, seq: bad.to_i, problem: problem.to_s, at: Time.current.iso8601,
                 url: "#{Mcp::Settings.base_url}#{study ? routes.audit_trails_path(study_id) : routes.admin_audit_trails_path}" }
      qa = study ? conn.select_rows(RECIPIENTS_SQL, "Audit", [ study_id ]) : []
      qa.each { |email, locale, tz| Notify.mail(AuditMailer, :chain_mismatch, to: email, locale:, time_zone: tz, **params) }
      Notify.admins(AuditMailer, :chain_mismatch, except: qa.map(&:first), **params)
    end
  end
end
