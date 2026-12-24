# frozen_string_literal: true

# AI のクエリの下書き（DS-07 7 章）。作成は MCP の query_draft_apply だけ。承認はクエリの発行（origin = ai_draft）でだけ行い、
# 却下・期限切れは状態と理由の列だけを変える（DB のトリガが確かめ、監査証跡 query_draft.* も書く）
class QueryDraft < ApplicationRecord
  STATUSES = %w[pending approved edited_approved rejected expired].freeze

  belongs_to :study

  def pending? = status == "pending"

  # 画面の短い番号（クエリの Q-<id> と同じ考え。MCP の ID は number（qdr_ ＋ ULID））
  def label = "D-#{id}"
  def self.label(id) = "D-#{id}"
end
