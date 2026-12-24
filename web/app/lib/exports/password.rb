# frozen_string_literal: true

require "securerandom"
require "zip"

module Exports
  # 出力の zip のパスワード（DS-12 7.7・決定 36。2026-12-22 のユーザーの決定）。zip は AES-256（WinZip の AE-2。7-Zip で開ける）で暗号化し、
  # パスワードは出力ごとに EDC が作る。ダミーデータは作った値なので付けない。DB（export_passwords）には Active Record Encryption で
  # 暗号化した値だけを置き、期限（完了から 7 日）を過ぎたら消す。表示は依頼した本人だけ（services/exports/password_view.rb）
  module Password
    # 書き写しと読み上げのため、見分けにくい字（0・O・1・I・L・U）を除く 30 字。5 字 × 4 組で約 98 ビット
    CHARS = "23456789ABCDEFGHJKMNPQRSTVWXYZ".chars.freeze
    GROUPS = 4
    GROUP_SIZE = 5
    PATTERN = /\A[2-9A-HJKMNP-TV-Z]{5}(?:-[2-9A-HJKMNP-TV-Z]{5}){3}\z/
    STRENGTH = Zip::AESEncryption::STRENGTH_256_BIT

    module_function

    def required?(kind) = kind != "dummy"
    def generate = Array.new(GROUPS) { Array.new(GROUP_SIZE) { CHARS[SecureRandom.random_number(CHARS.size)] }.join }.join("-")
    def encrypter(password) = Zip::AESEncrypter.new(password, STRENGTH)
    def encrypt(password) = ActiveRecord::Encryption.encryptor.encrypt(password)
    def decrypt(ciphertext) = ActiveRecord::Encryption.encryptor.decrypt(ciphertext)
  end
end
