# frozen_string_literal: true

# クエリ（DS-07。試験ごとのパーティション）。アプリは追加（発行）だけで、状態・回答・クローズの列はやりとり（query_messages）の
# 追記に合わせて DB のトリガが入れる（決定 5）。発行者・経路・症例・Visit も DB が入れる
class Query < ApplicationRecord
  # 表の主キーは (study_id, id) だが、id は全試験で一意の連番。アプリは追加だけで更新しない（DB のトリガが更新する）ため、
  # モデルの主キーは id にする（Q-<id> の番号・監査証跡の target_id・URL に使う）
  self.primary_key = :id

  ORIGINS = %w[system dm monitor ai_draft].freeze
  STATUSES = %w[open answered closed cancelled].freeze
  UNRESOLVED = %w[open answered].freeze
  MANUAL = %w[dm monitor ai_draft].freeze

  belongs_to :study
  belongs_to :raiser, class_name: "User", foreign_key: :raised_by, optional: true

  def unresolved? = UNRESOLVED.include?(status)
  def manual? = MANUAL.include?(origin)
  def system? = origin == "system"

  # 画面の短い番号（DS-07 決定 11）。MCP の ID は number（qry_ ＋ ULID）
  def label = "Q-#{id}"
  def self.label(id) = "Q-#{id}"
end
