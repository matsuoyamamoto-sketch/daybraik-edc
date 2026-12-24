# frozen_string_literal: true

require "openssl"

# 招待・再設定のリンク（DS-02 4.4、9 章）。リンクの値は保存せず、SHA-256 だけを持つ。
# 未使用で有効なものは 1 人・用途ごとに 1 つ（作り直すと前のものは superseded）
class OneTimeToken < ApplicationRecord
  PURPOSES = %w[invitation password_reset].freeze

  belongs_to :user

  scope :unused, -> { where(used_at: nil, superseded_at: nil) }

  def self.digest(token) = OpenSSL::Digest::SHA256.digest(token.to_s)

  # 使える状態のリンク（未使用・置き換えられていない・期限内）
  def self.find_usable(token, purpose:, now: Time.current)
    return nil if token.blank? || token.to_s.length > 128

    unused.where(purpose:).where("expires_at > ?", now).find_by(token_digest: digest(token))
  end

  def usable?(now = Time.current) = used_at.nil? && superseded_at.nil? && expires_at > now
end
