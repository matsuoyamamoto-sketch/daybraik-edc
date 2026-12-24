# frozen_string_literal: true

# 試験（DS-01 2 章、DS-03）。RLS により、試験スコープ（Db::Scope）の中の試験だけが見える
class Study < ApplicationRecord
  GLOBAL_ID = 0 # 監査証跡・アクセスログの「全体」の区画

  has_many :roles
  has_many :role_assignments

  def closed? = %w[closed archived].include?(status)
end
