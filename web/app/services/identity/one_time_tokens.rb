# frozen_string_literal: true

require "securerandom"

module Identity
  # 招待・再設定のリンクの発行（DS-02 4.4、9 章）。同じ利用者・用途の未使用のリンクは無効にする（superseded）。
  # リンクの値（ランダム 32 バイト）を返す。DB には SHA-256 だけを保存する
  module OneTimeTokens
    module_function

    def issue!(user, purpose:, created_by:, valid_for:, now: Time.current)
      supersede!(user, purpose:, now:)
      raw = SecureRandom.urlsafe_base64(32)
      OneTimeToken.create!(user_id: user.id, purpose:, token_digest: OneTimeToken.digest(raw), created_at: now,
                           created_by: created_by.respond_to?(:id) ? created_by.id : created_by, expires_at: now + valid_for)
      raw
    end

    def supersede!(user, purpose:, now: Time.current)
      OneTimeToken.unused.where(user_id: user.id, purpose:).update_all(superseded_at: now)
    end
  end
end
