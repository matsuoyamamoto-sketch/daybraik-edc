# frozen_string_literal: true

# 多要素認証の TOTP（DS-02 5 章）。秘密鍵は Active Record Encryption で暗号化して保存する
class MfaCredential < ApplicationRecord
  belongs_to :user

  encrypts :secret_ciphertext
  alias_attribute :secret, :secret_ciphertext

  # 確定済みで、無効化していないもの（1 人 1 つ）
  scope :usable, -> { where(disabled_at: nil).where.not(confirmed_at: nil) }
end
