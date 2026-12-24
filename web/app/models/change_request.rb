# frozen_string_literal: true

# 承認待ちの申請（DS-04 7 章）。本番の MCP の一括操作（site_bulk・user_bulk）と公開（publish。DS-11）で共通。
# 申請者・経路・要求 ID・plan ID は DB が文脈から入れ、決定（承認・却下・取り下げ）は画面で人が行う。
# 施設の一括は、施設を画面で直せる人（site.manage）が確かめて反映する（申請した本人も可。2026-12-12 のユーザーの決定）。
# ユーザーの一括も、利用者を画面で管理できる人（user.manage）が確かめて反映する（申請した本人も可。2026-12-16 のユーザーの決定）
class ChangeRequest < ApplicationRecord
  KINDS = %w[site_bulk user_bulk publish].freeze
  STATUSES = %w[pending approved rejected withdrawn].freeze
  DECIDABLE_KINDS = %w[site_bulk user_bulk].freeze # 却下・取り下げを画面で行える種類（公開は DS-11 の関数だけ）
  APPROVABLE_KINDS = %w[site_bulk user_bulk].freeze # この画面で反映できる種類（ユーザーの一括は 2026-12-19 から）
  # 決める人の権限（DB の change_requests_before_write と同じ）。申請した本人も決められる種類
  DECIDER_PERMISSIONS = { "site_bulk" => "site.manage", "user_bulk" => "user.manage", "publish" => "release.approve" }.freeze
  SELF_DECIDABLE_KINDS = %w[site_bulk user_bulk].freeze

  belongs_to :study
  belongs_to :requester, class_name: "User", foreign_key: :requested_by, optional: true
  belongs_to :decider, class_name: "User", foreign_key: :decided_by, optional: true

  scope :pending, -> { where(status: "pending") }

  def pending? = status == "pending"
  def label = "CR-#{id}"
  def payload_sha256_hex = payload_sha256.unpack1("H*")
  def decider_permission = DECIDER_PERMISSIONS.fetch(kind)
  def self_decidable? = SELF_DECIDABLE_KINDS.include?(kind)
end
