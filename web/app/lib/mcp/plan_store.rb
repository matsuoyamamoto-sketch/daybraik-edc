# frozen_string_literal: true

module Mcp
  # plan の保存と apply（DS-08 6.2、6.3）。どちらも Db::Scope.write の中で呼ぶ
  #
  #   plan = Mcp::PlanStore.create!(study_id:, tool:, input:, base:, changes:, validation:, applicable:, client:)
  #   plan = Mcp::PlanStore.find(study_id, number, tool: "spec_plan")    # 適用の前に入力を読む（なければ PLAN_NOT_FOUND）
  #   Mcp::PlanStore.apply!(study_id, number, digest)                     # 適用の印。このトランザクションに app.mcp_plan_id が入る
  module PlanStore
    extend Db::Connection

    INSERT_SQL = <<~SQL.squish
      INSERT INTO mcp_plans (study_id, number, tool, input, base, changes, validation, applicable, client)
      VALUES ($1, $2, $3, $4::jsonb, $5::jsonb, $6::jsonb, $7::jsonb, $8, $9) RETURNING id
    SQL
    APPLY_SQL = "SELECT p.number FROM mcp_plan_apply($1, $2, $3) p"

    module_function

    # 番号（pln_ + ULID）はアプリが付け、作成者・環境・効果・期限・request_id・digest は DB のトリガが入れる（決定 6）
    def create!(study_id:, tool:, input:, base:, changes:, validation:, applicable:, client:)
      binds = [ study_id, Edc::Ids.plan_id, tool, *[ input, base, changes, validation ].map { JSON.generate(_1) },
                applicable, client.to_s[0, 200].presence ]
      McpPlan.find(conn.select_value(INSERT_SQL, "Mcp::PlanStore", binds)) # トリガが入れた値ごと読む
    end

    # 同じ環境・同じツールの plan（他人の plan も返す。作成者の確認は apply で DB が行い PLAN_OWNER_MISMATCH にする）
    def find(study_id, number, tool:)
      plan = McpPlan.find_by(study_id:, number:)
      raise ToolError.new("PLAN_NOT_FOUND") if plan.nil? || plan.env != Settings.env || plan.tool != tool

      plan
    end

    # DB が順に確かめる（ない・作成者・適用済み・期限・digest・適用可否・権限）。エラーは PLAN_* で始まる（ToolError.from_db）
    def apply!(study_id, number, digest) = conn.select_value(APPLY_SQL, "Mcp::PlanStore", [ study_id, number, digest ])
  end
end
