# frozen_string_literal: true

# レビューで承認・差し戻した要素（キーとハッシュ。DS-03 8.3）
class SpecReviewItem < ApplicationRecord
  include AppendOnly

  self.primary_key = %i[study_id review_id element_key]
end
