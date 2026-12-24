# frozen_string_literal: true

require "openssl"

# ログインのセッション（DS-02 7 章）。Cookie の値は保存せず、SHA-256 だけを持つ
class UserSession < ApplicationRecord
  belongs_to :user

  scope :active, -> { where(ended_at: nil) }

  def self.digest(token) = OpenSSL::Digest::SHA256.digest(token.to_s)

  def active? = ended_at.nil?

  def end!(reason, now: Time.current)
    update!(ended_at: now, end_reason: reason)
  end
end
