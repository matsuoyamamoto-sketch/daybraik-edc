# frozen_string_literal: true

# 医療機関の辞書の取り込み（DS-04 21 章）。試験に属さない（RLS なし）。状態の遷移・権限・記録者と日時・件数との一致は
# DB のトリガが確かめる。辞書の行（institutions）は Institutions::Stage が COPY で入れ、Institutions::Directory が読む
class InstitutionImport < ApplicationRecord
  STATUSES = %w[staged applied superseded discarded].freeze

  belongs_to :stager, class_name: "User", foreign_key: :staged_by, optional: true
  belongs_to :decider, class_name: "User", foreign_key: :decided_by, optional: true

  scope :staged, -> { where(status: "staged") }
  scope :applied, -> { where(status: "applied") }

  def file_sha256_hex = file_sha256.unpack1("H*")
end
