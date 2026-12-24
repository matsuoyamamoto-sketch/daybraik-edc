# frozen_string_literal: true

# クエリのやりとり（回答・再質問・クローズ・取り消し。DS-07 5 章）。追記のみ。書いた人・日時・経路は DB が入れる
class QueryMessage < ApplicationRecord
  self.primary_key = :id # id は全試験で一意の連番（追記のみ。Query と同じ）

  KINDS = %w[answer requery close cancel].freeze

  belongs_to :author, class_name: "User", optional: true
end
