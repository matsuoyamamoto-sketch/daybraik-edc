# frozen_string_literal: true

# 要素ごとのレビューの状態（ビュー spec_element_review_status。needs_review = AI 支援で承認の記録がない。DS-03 8.3）
class SpecElementReviewStatus < ApplicationRecord
  self.table_name = "spec_element_review_status"
  self.primary_key = %i[study_id version_id element_key]

  def readonly? = true
end
