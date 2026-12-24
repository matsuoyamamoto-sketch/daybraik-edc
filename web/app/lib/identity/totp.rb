# frozen_string_literal: true

module Identity
  # TOTP（RFC 6238、SHA-1、6 桁、30 秒。DS-02 5 章）
  module Totp
    module_function

    # 合えば時刻ステップの番号、合わなければ nil。前後 1 ステップまで。after_step 以前のステップは受け付けない（再使用の拒否）
    def verify(secret, code, after_step:, now: Time.current)
      code = code.to_s.gsub(/\s/, "")
      return nil unless code.match?(/\A\d{6}\z/)

      totp = ROTP::TOTP.new(secret)
      drift = Settings.totp_drift_seconds
      at = totp.verify(code, drift_behind: drift, drift_ahead: drift, after: after_step && (after_step * totp.interval),
                             at: now)
      at && (at / totp.interval)
    end

    # 認証アプリの登録用（otpauth://totp/EDC-<環境>:<ログイン ID>?secret=…&issuer=EDC-<環境>）
    def provisioning_uri(secret, login) = ROTP::TOTP.new(secret, issuer: Settings.totp_issuer).provisioning_uri(login)

    # 手入力用（4 文字ごとに区切る）
    def display_secret(secret) = secret.scan(/.{1,4}/).join(" ")
  end
end
