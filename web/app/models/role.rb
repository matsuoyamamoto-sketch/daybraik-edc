# frozen_string_literal: true

# ロール（DS-01 5.2）。study_id が null なら管理者権限
class Role < ApplicationRecord
  belongs_to :study, optional: true

  def global? = study_id.nil?
end
