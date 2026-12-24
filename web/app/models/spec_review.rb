# frozen_string_literal: true

# AI 生成要素のレビュー（DS-03 8.3）。画面・人だけ（DB の検査制約）。追記のみ。
# 承認（approved）は要素ごと、差し戻し（rejected）は要素を「前」の内容に戻した次の改訂といっしょに記録する（決定 13）
class SpecReview < ApplicationRecord
  include AppendOnly

  RESULTS = %w[approved rejected].freeze

  belongs_to :version, class_name: "StudyVersion"
  belongs_to :reviewer, class_name: "User", optional: true
  has_many :items, ->(r) { where(study_id: r.study_id) }, class_name: "SpecReviewItem", foreign_key: :review_id
end
