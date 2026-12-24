# frozen_string_literal: true

# 本人確認待ちの招待（DS-02 9.2。2026-12-19 のユーザーの決定）。AI（MCP の user_apply。UAT）か、本番の利用者の一括の申請の承認が
# 作り、人が試験の利用者の画面で本人確認を記録して招待する（Identity::InvitePending）か取り消す（Identity::CancelPending）。
# 作った人・経路・要求 ID・plan ID・決めた人と日時は DB が入れる
class PendingInvitation < ApplicationRecord
  STATUSES = %w[pending invited cancelled].freeze

  belongs_to :study
  belongs_to :role
  belongs_to :creator, class_name: "User", foreign_key: :created_by, optional: true
  belongs_to :decider, class_name: "User", foreign_key: :decided_by, optional: true
  belongs_to :user, optional: true
  belongs_to :change_request, optional: true

  scope :pending, -> { where(status: "pending") }

  def pending? = status == "pending"
  def label = "INV-#{id}"
end
