# frozen_string_literal: true

module Identity
  # TOTP の登録（DS-02 5.1）。招待の有効化と、多要素認証のリセットの後のログインで使う
  module Mfa
    module_function

    # 登録途中の TOTP（なければ新しく作る。秘密鍵は 160 ビット）。既に確定した TOTP があれば STATE_CONFLICT
    def pending_credential!(user, now: Time.current)
      current = MfaCredential.lock.find_by(user_id: user.id, disabled_at: nil)
      return current if current && current.confirmed_at.nil?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.mfa.already_enrolled")) if current

      MfaCredential.create!(user_id: user.id, secret: ROTP::Base32.random, created_at: now)
    end

    # 認証アプリの 6 桁が合えば登録を確定し、復旧コード（表示用）を返す。合わなければ nil。
    # 監査証跡 user.mfa_enroll（事実と日時だけ。秘密鍵・コードは入れない）
    def confirm!(user, credential, code, now: Time.current)
      step = Totp.verify(credential.secret, code, after_step: nil, now:) or return nil

      credential.update!(confirmed_at: now, last_used_step: step)
      user.update!(mfa_reenroll_required: false) if user.mfa_reenroll_required
      codes = RecoveryCodes.generate!(user, credential, now:)
      Audit.record(action: "user.mfa_enroll", study: :global, target: user, target_ref: user.login,
                   new_value: { mfa_enrolled: true, recovery_codes: codes.size })
      codes
    end
  end
end
