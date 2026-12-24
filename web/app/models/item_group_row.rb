# frozen_string_literal: true

# 項目グループの行（DS-05 5 章、6.3）。試験ごとのパーティション（主キーは試験と ID）。
# 繰り返しでないグループは行 1 だけ。削除は印（removed_at・理由）で、番号は再利用しない。書き込みは DataCapture::SaveForm（SQL）
class ItemGroupRow < ApplicationRecord
  self.primary_key = %i[study_id id]

  belongs_to :form_instance, foreign_key: %i[study_id form_instance_id]

  def removed? = removed_at.present?
  def readonly? = true
end
