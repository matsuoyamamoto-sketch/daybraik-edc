# frozen_string_literal: true

# 試験定義の版（DS-03 3 章）。追記のみ（DB のトリガが変更・削除を拒む）。記録者・経路は DB がセッションの文脈から入れる
class StudyVersion < ApplicationRecord
  include AppendOnly

  KINDS = %w[draft uat published].freeze

  belongs_to :study
  belongs_to :creator, class_name: "User", foreign_key: :created_by, optional: true
  belongs_to :based_on, class_name: "StudyVersion", optional: true

  scope :drafts, -> { where(kind: "draft") }

  def self.latest_draft(study_id) = drafts.where(study_id:).order(seq: :desc).first
  def self.latest_published(study_id) = where(study_id:, kind: "published").order(seq: :desc).first

  # 画面・MCP での名前（r3、u2、v1.0）
  def label
    case kind
    when "draft" then "r#{seq}"
    when "uat" then "u#{seq}"
    else version_label
    end
  end

  def json_sha256_hex = json_sha256.unpack1("H*")
end
