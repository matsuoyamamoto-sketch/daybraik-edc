# frozen_string_literal: true

# Visit の実施（DS-05 5 章）。追記のみ。定義にあること・繰り返しの上限・終了後の確認は DB のトリガが確かめる
class EventInstance < ApplicationRecord
  include AppendOnly

  belongs_to :study
  belongs_to :subject
  has_many :form_instances, -> { order(:id) }
end
