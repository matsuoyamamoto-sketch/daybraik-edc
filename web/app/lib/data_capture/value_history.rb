# frozen_string_literal: true

module DataCapture
  # 入力画面の値の履歴（DS-05 6.2。項目ごと。監査証跡の item_data.create・update）の読み取り。Db::Scope の中で呼ぶ。
  # 入力画面で見られる値だけを出すため、監査証跡を Audit::Search を通さずに読む例外（DS-12 8.3。spec/lib/audit_read_rule_spec.rb）
  module ValueHistory
    extend Db::Connection

    ITEM_SQL = <<~SQL.squish
      SELECT id FROM item_data WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4 AND item_oid = $5
    SQL
    HISTORY_SQL = <<~SQL.squish
      SELECT occurred_at, actor_login, action, old_value, new_value, reason, origin, channel
        FROM audit_events WHERE study_id = $1 AND target_type = 'item_data' AND target_id = $2 ORDER BY seq
    SQL

    module_function

    def item_data_id(study_id, form_instance_id, group, row, item) = conn.select_value(ITEM_SQL, "FormEntries", [ study_id, form_instance_id, group, row, item ])
    def events(study_id, item_data_id) = conn.select_rows(HISTORY_SQL, "FormEntries", [ study_id, item_data_id ])
  end
end
