# frozen_string_literal: true

module Audit
  # 監査証跡の画面（DS-12 8 章）の、署名の検証の記録（8.5）と MCP の plan（8.4）のタブの読み取り。Db::Scope の中で呼ぶ。
  # 監査証跡・アクセスログはここでは読まない（画面は Audit::Search だけを通る。8.3）
  module TabsView
    extend Db::Connection

    VERIFICATIONS_SQL = <<~SQL.squish
      SELECT v.id, v.kind, v.run_at, u.login, v.signatures_checked, v.mismatches, v.mismatch_ids::text, v.result
        FROM sig_verifications v JOIN users u ON u.id = v.run_by
       WHERE v.study_id = $1 ORDER BY v.run_at DESC, v.id DESC LIMIT $2 OFFSET $3
    SQL

    module_function

    def verification_count(study_id) = conn.select_value("SELECT count(*) FROM sig_verifications WHERE study_id = $1", "Audit", [ study_id ]).to_i
    def verifications(study_id, limit:, offset:) = conn.select_rows(VERIFICATIONS_SQL, "Audit", [ study_id, limit, offset ])
    def plan_tools = conn.select_values("SELECT tool FROM mcp_plan_tools ORDER BY tool", "Audit")
    def plan_validation(plan_id) = conn.select_value("SELECT validation FROM mcp_plans WHERE id = $1", "Audit", [ plan_id ])
  end
end
