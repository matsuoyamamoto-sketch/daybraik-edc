# frozen_string_literal: true

# ロールの付与（DS-01 5.2）。取り消しは revoked_at を入れる（行は消さない）
# テスト用の役（test。DS-01 5.7）は active に入れない（付与の一覧・職務分離・最後の管理者の確かめ・試験スコープの外）
class RoleAssignment < ApplicationRecord
  belongs_to :user
  belongs_to :study, optional: true
  belongs_to :role
  belongs_to :granter, class_name: "User", foreign_key: :granted_by, inverse_of: false

  scope :active, -> { where(revoked_at: nil, test: false) }
  scope :active_test, -> { where(revoked_at: nil, test: true) }
end
