# frozen_string_literal: true

# 公開の承認の電子署名（DS-11 7.1、決定 11）。追記のみ（release_approve だけが書く）
class ReleaseApproval < ApplicationRecord
  include AppendOnly

  belongs_to :study

  def content_sha256_hex = content_sha256.unpack1("H*")
end
