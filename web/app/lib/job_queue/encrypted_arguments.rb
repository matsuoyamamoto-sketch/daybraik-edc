# frozen_string_literal: true

module JobQueue
  # キューの表に入れる引数を暗号化する（AES-256-GCM。鍵は secret_key_base から作る）。招待・パスワードの再設定のリンクは、DB には
  # ハッシュしか残さない決まり（DS-02 4 章）なので、キューの表にも読める形で置かない。config/initializers/solid_queue.rb が
  # SolidQueue::Job の arguments に付ける。secret_key_base を替えると、替える前に積んだジョブは読めない（先に待ちを 0 にする）
  module EncryptedArguments
    PURPOSE = "job_queue.arguments"

    module_function

    def dump(value) = value.nil? ? nil : encryptor.encrypt_and_sign(value, purpose: PURPOSE)
    def load(text) = text.nil? ? nil : encryptor.decrypt_and_verify(text, purpose: PURPOSE)

    def encryptor
      @encryptor ||= ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key(PURPOSE, 32),
                                                         cipher: "aes-256-gcm", serializer: JSON)
    end
  end
end
