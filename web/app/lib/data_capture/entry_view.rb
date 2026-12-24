# frozen_string_literal: true

module DataCapture
  # 入力画面（DS-05 6 章）の読み取り: 未回答の手動クエリの数（DS-07 決定 2・5 章）・一覧の「フォームを開く」で来たクエリの項目
  # （DS-05 13 章）・フリーズとロックの段階（DS-10）。Db::Scope の中で呼ぶ
  module EntryView
    extend Db::Connection

    OPEN_MANUAL_SQL = "SELECT count(*) FROM queries WHERE study_id = $1 AND form_instance_id = $2 AND status = 'open' AND origin <> 'system'"
    OPEN_QUERY_CELL_SQL = "SELECT group_oid, row_no, item_oid FROM queries WHERE study_id = $1 AND id = $2 AND form_instance_id = $3"
    LOCK_LEVEL_SQL = "SELECT edc_lock_level($1, $2, $3::bigint)"

    module_function

    def open_manual_queries(study_id, form_instance_id) = conn.select_value(OPEN_MANUAL_SQL, "FormEntries", [ study_id, form_instance_id ]).to_i
    def query_cell(study_id, query_id, form_instance_id) = conn.select_rows(OPEN_QUERY_CELL_SQL, "FormEntries", [ study_id, query_id, form_instance_id ]).first
    def lock_level(study_id, subject_id, form_instance_id) = conn.select_value(LOCK_LEVEL_SQL, "FormEntries", [ study_id, subject_id, form_instance_id ])
  end
end
