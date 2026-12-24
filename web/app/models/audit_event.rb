# frozen_string_literal: true

# 監査証跡（DS-01 7 章）。読み取り専用。書き込みは Audit.flush! → DB の関数 audit_append だけ
class AuditEvent < ApplicationRecord
  self.primary_key = %i[study_id seq]
  # hash 列は Ruby の Object#hash とぶつかるため、属性にしない（連鎖の検証は DB の関数 audit_verify_chain で行う）
  self.ignored_columns += %w[hash]

  def readonly? = true
end
