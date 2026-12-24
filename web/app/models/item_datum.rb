# frozen_string_literal: true

# 値（DS-05 5 章、5.1）。1 値 1 行、試験ごとのパーティション（主キーは試験と ID）。
# 監査証跡は DB のトリガが書く（変更には app.reason が要る）。書き込みは DataCapture::SaveForm（SQL）
class ItemDatum < ApplicationRecord
  self.table_name = "item_data"
  self.primary_key = %i[study_id id]

  SOURCES = %w[entry derived system test_data].freeze

  belongs_to :form_instance, foreign_key: %i[study_id form_instance_id]

  def not_done? = state == "not_done"
  def readonly? = true
end
