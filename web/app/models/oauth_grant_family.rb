# frozen_string_literal: true

# 認可の単位（DS-02 11.4）。1 回の同意から始まる一連のトークン。利用者 × クライアントで有効なものは 1 つ（DB の部分一意索引）。
# 最初の認可から 7 日（回転しても延びない）、最後の発行から 24 時間で失効する
class OauthGrantFamily < ApplicationRecord
  self.table_name = "oauth_grant_families"

  REVOKE_REASONS = %w[superseded user_revoked admin_revoked refresh_reuse code_reuse password_changed mfa_reset locked
                      disabled expired idle].freeze

  belongs_to :user
  belongs_to :application, class_name: "OauthApplication"
  has_many :tokens, class_name: "OauthAccessToken", foreign_key: :family_id, inverse_of: :family

  scope :active, -> { where(revoked_at: nil) }

  # 作ったときに superseded で失効させた前の認可の ID（保存しない。アクセスログ用）
  attr_accessor :superseded_ids

  def revoked? = !revoked_at.nil?
  def idle_at = last_refreshed_at + Mcp::Settings.grant_idle

  # 使えるか（失効・7 日・24 時間）。使えなければ失効の理由（expired / idle）か :revoked
  def unusable_reason(now = Time.current)
    return :revoked if revoked?
    return "expired" if now >= expires_at
    return "idle" if now >= idle_at

    nil
  end

  def last_used_at = tokens.maximum(:last_used_at)
  def scope_list = scopes.split
end
