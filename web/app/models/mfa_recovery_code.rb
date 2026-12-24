# frozen_string_literal: true

# 復旧コード（DS-02 5.1・5.2）。コードは保存せず、HMAC-SHA256 だけを持つ。各 1 回
class MfaRecoveryCode < ApplicationRecord
  belongs_to :user
  belongs_to :credential, class_name: "MfaCredential"

  scope :usable, -> { where(used_at: nil, invalidated_at: nil) }
end
