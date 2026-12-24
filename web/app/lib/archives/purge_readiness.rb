# frozen_string_literal: true

module Archives
  # DB からの削除の前提（DS-13 9.1。段階 16 の 16-4）。DB の archive_purge_begin が確かめるもののうち、確定の後にそろえる 4 つを、
  # 「終了とアーカイブ」の画面（2026-12-18 のユーザーの選択「削除の前提と進み具合」）と削除の管理タスク（Archives::Purge）に同じ形で返す:
  #
  #   object_lock  … 保持期限（Object Lock）の記録があり、満了日以後（7.5。確定の承認の後に Archives::ObjectLock が記録する）
  #   audit_verify … アーカイブの作成の後に、アーカイブの範囲までの監査証跡の連鎖の検証（合格）があり、作成の後に不合格がない（DS-01 7.6）
  #   sig_verify   … アーカイブの作成の後に、署名の検証があり、作成の後に不一致がない（DS-10 4.3）
  #   audit_export … 監査証跡の外部保管がアーカイブの範囲まで済んでいる（DS-01 7.7）
  #
  #   PurgeReadiness.check(conn, archive)   # archive: study_id・built_at・audit_through_seq・retain_until・object_lock_until・object_lock_at
  #   # => [{ name:, ok:, at:（最後の記録の日時）, value:（保持期限・外部保管の末尾の連番）, job: 揃えるジョブ }]
  module PurgeReadiness
    SQL = <<~SQL.squish
      SELECT (SELECT max(v.run_at) FROM audit_verifications v
               WHERE v.study_id = $1 AND v.ok AND v.through_seq >= $2 AND v.run_at >= $3) AS chain_at,
             (SELECT count(*) FROM audit_verifications v WHERE v.study_id = $1 AND NOT v.ok AND v.run_at >= $3) AS chain_bad,
             (SELECT max(v.run_at) FROM sig_verifications v WHERE v.study_id = $1 AND v.run_at >= $3) AS sig_at,
             (SELECT count(*) FROM sig_verifications v WHERE v.study_id = $1 AND v.mismatches > 0 AND v.run_at >= $3) AS sig_bad,
             (SELECT max(x.to_seq) FROM audit_exports x WHERE x.study_id = $1) AS exported_seq,
             (SELECT max(x.exported_at) FROM audit_exports x WHERE x.study_id = $1) AS exported_at
    SQL
    JOBS = { "object_lock" => "edc:jobs:archives", "audit_verify" => "edc:jobs:audit_verify", "sig_verify" => "edc:jobs:sig_verify",
             "audit_export" => "edc:jobs:audit_export" }.freeze

    module_function

    def check(conn, archive)
      chain_at, chain_bad, sig_at, sig_bad, seq, exported_at =
        conn.select_rows(SQL, "Archives", [ archive["study_id"], archive["audit_through_seq"], archive["built_at"] ]).first
      lock_ok = archive["object_lock_at"].present? && archive["object_lock_until"].to_s >= archive["retain_until"].to_s
      [ entry("object_lock", lock_ok, archive["object_lock_at"], archive["object_lock_until"]&.to_s),
        entry("audit_verify", chain_at.present? && chain_bad.to_i.zero?, chain_at, nil),
        entry("sig_verify", sig_at.present? && sig_bad.to_i.zero?, sig_at, nil),
        entry("audit_export", seq.to_i >= archive["audit_through_seq"].to_i && seq.present?, exported_at, seq&.to_i) ]
    end

    def entry(name, ok, at, value) = { name:, ok: ok == true, at:, value:, job: JOBS.fetch(name) }
  end
end
