# frozen_string_literal: true

require "openssl"
require "securerandom"

module Identity
  # 復旧コード（DS-02 5.1・5.2、決定 3）。10 個、各 10 文字、各 1 回。DB には HMAC-SHA256 だけを保存する
  module RecoveryCodes
    # 紛らわしい文字（0・1・I・L・O）を除いた英大文字と数字
    ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"

    module_function

    # 前のコードをすべて無効にして、新しいコードを作る。表示用（XXXXX-XXXXX）の配列を返す（一度だけ表示する）
    def generate!(user, credential, now: Time.current)
      MfaRecoveryCode.usable.where(user_id: user.id).update_all(invalidated_at: now)
      codes = Set.new
      codes << random_code while codes.size < Settings.recovery_code_count
      codes.each do |code|
        MfaRecoveryCode.create!(user_id: user.id, credential_id: credential.id, code_hmac: hmac(code), created_at: now)
      end
      codes.map { display(_1) }
    end

    # 合えば使用済みにして残りの数を返す。合わなければ nil
    def use!(user, input, now: Time.current)
      return nil unless format?(input)

      code = MfaRecoveryCode.usable.lock.find_by(user_id: user.id, code_hmac: hmac(input)) or return nil
      code.update!(used_at: now)
      remaining(user)
    end

    def remaining(user) = MfaRecoveryCode.usable.where(user_id: user.id).count

    def format?(input) = normalize(input).match?(/\A[#{ALPHABET}]{#{Settings.recovery_code_length}}\z/o)

    def normalize(input) = input.to_s.upcase.gsub(/[\s-]/, "")

    def hmac(code) = OpenSSL::HMAC.hexdigest("SHA256", Settings.recovery_code_key, normalize(code))

    def display(code) = code.scan(/.{1,5}/).join("-")

    def random_code = Array.new(Settings.recovery_code_length) { ALPHABET[SecureRandom.random_number(ALPHABET.size)] }.join
  end
end
