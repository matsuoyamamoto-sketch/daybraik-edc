# frozen_string_literal: true

# MCP の plan（DS-08 6 章）。アプリは追加だけ（作成者・環境・効果・期限・digest は DB のトリガが入れる）。
# 適用の印は mcp_plan_apply だけが付ける。適用しなかった plan も試験の保存期間まで残す（決定 3）
class McpPlan < ApplicationRecord
  include AppendOnly

  # 列 changes は Active Record の changes（変更の追跡）と同じ名前のため、モデルの属性にしない。
  # 書くのは Mcp::PlanStore の SQL、読むのは plan_changes
  self.ignored_columns += %w[changes]

  belongs_to :study
  belongs_to :creator, class_name: "User", foreign_key: :created_by, optional: true

  def applied? = !applied_at.nil?
  def expires_in_minutes = ((expires_at - created_at) / 60).round

  def plan_changes
    raw = self.class.lease_connection.select_value("SELECT changes FROM mcp_plans WHERE id = $1", "McpPlan", [ id ])
    raw && JSON.parse(raw)
  end
end
