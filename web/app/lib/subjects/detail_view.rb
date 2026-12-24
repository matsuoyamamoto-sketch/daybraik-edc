# frozen_string_literal: true

module Subjects
  # 症例の詳細の画面（DS-05 4・7 章）の読み取り: 同意取得日の CRF の値（DS-05 4.2）・フォームの状態・行ごとに入力完了にするフォームの
  # 行の数。Db::Scope の中で呼ぶ
  module DetailView
    extend Db::Connection

    CONSENT_SQL = "SELECT value, entry_status FROM edc_subject_item_value($1, $2, $3, false)"

    STATES_SQL = <<~SQL.squish
      SELECT fi.event_instance_id, fs.form_oid, fs.display_status
        FROM form_states fs JOIN form_instances fi ON fi.study_id = fs.study_id AND fi.id = fs.form_instance_id
       WHERE fs.study_id = $1 AND fs.subject_id = $2
    SQL

    # 行ごとに入力完了にするフォーム（DS-05 決定 12）の、削除していない行の数（入力完了・入力中）
    ROW_COUNTS_SQL = <<~SQL.squish
      SELECT fi.event_instance_id, fi.form_oid, count(*) FILTER (WHERE r.entry_status = 'complete'),
             count(*) FILTER (WHERE r.entry_status = 'in_progress')
        FROM item_group_rows r
        JOIN form_instances fi ON fi.study_id = r.study_id AND fi.id = r.form_instance_id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE r.study_id = $1 AND ei.subject_id = $2 AND r.removed_at IS NULL AND r.entry_status IS NOT NULL
       GROUP BY fi.event_instance_id, fi.form_oid
    SQL

    module_function

    def consent(study_id, subject_id, ref) = conn.select_rows(CONSENT_SQL, "Subjects", [ study_id, subject_id, ref ]).first
    def form_states(study_id, subject_id) = conn.select_rows(STATES_SQL, "Subjects", [ study_id, subject_id ])
    def row_counts(study_id, subject_id) = conn.select_rows(ROW_COUNTS_SQL, "Subjects", [ study_id, subject_id ])
  end
end
