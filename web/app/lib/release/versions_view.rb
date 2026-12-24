# frozen_string_literal: true

module Release
  # リリースの画面（DS-11）の読み取り: 自動計算をやり直していないフォーム（recheck の OID で、フリーズ・ロック中のもの）と版の履歴。
  # Db::Scope の中で呼ぶ
  module VersionsView
    extend Db::Connection

    HELD_SQL = <<~SQL.squish
      SELECT DISTINCT fi.id, fi.form_oid, ei.id, ei.event_oid, ei.repeat_no, s.id, s.subject_no,
             edc_lock_level(fi.study_id, ei.subject_id, fi.id)
        FROM release_migrations g
        CROSS JOIN LATERAL unnest(g.held_form_ids) h(id)
        JOIN form_instances fi ON fi.study_id = g.study_id AND fi.id = h.id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
        JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
       WHERE g.study_id = $1 AND g.status = 'done' AND g.migration = 'recheck'
         AND edc_lock_level(fi.study_id, ei.subject_id, fi.id) IS NOT NULL
       ORDER BY s.subject_no, ei.event_oid, ei.repeat_no, fi.form_oid
    SQL
    HISTORY_SQL = <<~SQL.squish
      SELECT kind, seq, version_label, created_at, change_reason, created_by_login, draft_seq, package_no, requested_by, authors,
             approver_name, approver_login, approved_at, migrations_done, migrations_total
        FROM release_version_history WHERE study_id = $1 ORDER BY created_at DESC, version_id DESC LIMIT 50
    SQL

    module_function

    def held_forms(study_id) = conn.select_rows(HELD_SQL, "Release", [ study_id ])
    def history(study_id) = conn.select_rows(HISTORY_SQL, "Release", [ study_id ])
  end
end
