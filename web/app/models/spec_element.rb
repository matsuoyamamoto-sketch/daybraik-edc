# frozen_string_literal: true

# 改訂ごとの要素とハッシュ（DS-03 5 章、8.1）。AI 支援・変更者は DB のトリガが決める。試験ごとのパーティション
class SpecElement < ApplicationRecord
  include AppendOnly

  self.primary_key = %i[study_id version_id element_key]

  def content_sha256_hex = content_sha256.unpack1("H*")
end
