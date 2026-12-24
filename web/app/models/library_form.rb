# frozen_string_literal: true

# CRF ライブラリ（DS-03 10 章）。試験に属さない（RLS なし）。状態の遷移と職務分離は DB のトリガが確かめる
class LibraryForm < ApplicationRecord
  STATUSES = %w[draft approved rejected retired].freeze

  belongs_to :registrant, class_name: "User", foreign_key: :registered_by, optional: true
  belongs_to :decider, class_name: "User", foreign_key: :decided_by, optional: true

  scope :approved, -> { where(status: "approved") }

  def content_sha256_hex = content_sha256.unpack1("H*")
  def label = "#{form_oid} v#{version}"
end
