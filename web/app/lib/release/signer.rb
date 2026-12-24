# frozen_string_literal: true

require "openssl"

module Release
  # 公開の受け渡しの署名と検証（DS-11 5.2、6 章の 1、9 章）。ECDSA（P-256・SHA-256。KMS の鍵の種類 ECC_NIST_P256・署名の方式
  # ECDSA_SHA_256 と同じ）。署名する側が 2 つある:
  #   uat        … パッケージの manifest.json。UAT アカウントの KMS で署名し、本番の設定に固定した公開鍵で検証する
  #   production … 結果の知らせの本文（2026-12-13）。本番アカウントの KMS で署名し、UAT の設定に固定した公開鍵で検証する
  # 本番・UAT（DS-01 10.7）: EDC_RELEASE_SIGN_KEY（KMS の鍵の ARN。その環境が署名する鍵）で署名し、相手の公開鍵は EDC_RELEASE_TRUSTED_KEYS
  # （PEM。鍵の交代の間は続けて 2 つ書ける）に固定する。手元（開発・テスト）は鍵ファイル:
  #   <鍵の場所>/uat_signing.pem・production_signing.pem   … 秘密鍵（なければ作る。0600）
  #   <鍵の場所>/trusted/*.pem・trusted_production/*.pem   … 受け取る側が信頼する公開鍵（秘密鍵を作るときに、その公開鍵を置く）
  #
  #   signature, key_id = Release::Signer.sign(bytes)                       # UAT の鍵
  #   Release::Signer.verify(bytes, signature)                               # => 信頼する UAT の鍵の ID か nil
  #   Release::Signer.sign(bytes, as: :production) / verify(bytes, signature, from: :production)
  module Signer
    ROLES = { uat: { private: "uat_signing.pem", trusted: "trusted" },
              production: { private: "production_signing.pem", trusted: "trusted_production" } }.freeze
    DIGEST = "SHA256"
    MUTEX = Mutex.new

    module_function

    def sign(bytes, as: :uat)
      ROLES.fetch(as)
      return kms_sign(bytes) if kms_key

      key = private_key(as)
      [ key.sign(DIGEST, bytes), key_id(key) ]
    end

    def verify(bytes, signature, from: :uat)
      trusted_keys(from).each do |pub|
        return key_id(pub) if pub.verify(DIGEST, signature, bytes)
      rescue OpenSSL::PKey::PKeyError
        next
      end
      nil
    end

    def kms_key = ENV["EDC_RELEASE_SIGN_KEY"].presence

    def kms_sign(bytes)
      kms = AwsCalls.kms
      AwsCalls.wrap("KMS の署名") do
        signature = kms.sign(key_id: kms_key, message: OpenSSL::Digest.digest(DIGEST, bytes), message_type: "DIGEST",
                             signing_algorithm: "ECDSA_SHA_256").signature
        pub = OpenSSL::PKey.read(kms.get_public_key(key_id: kms_key).public_key)
        [ signature, key_id(pub) ]
      end
    end

    # 鍵 ID: 公開鍵（SubjectPublicKeyInfo の DER）の SHA-256。送った側の記録と受け取った側の記録が同じ値になる
    def key_id(key) = "#{kms_key || pinned.present? ? 'kms' : 'local'}:ecdsa-p256:#{Digest::SHA256.hexdigest(key.public_to_der)}"

    def private_key(role = :uat)
      files = ROLES.fetch(role)
      MUTEX.synchronize do
        path = Settings.key_root.join(files[:private])
        return OpenSSL::PKey.read(File.read(path)) if path.exist?

        key = OpenSSL::PKey::EC.generate("prime256v1")
        FileUtils.mkdir_p(path.dirname)
        begin
          File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { _1.write(key.to_pem) }
        rescue Errno::EEXIST # 別のプロセスが先に作った
          return OpenSSL::PKey.read(File.read(path))
        end
        trust!(key, role)
        key
      end
    end

    def trust!(key, role = :uat)
      dir = Settings.key_root.join(ROLES.fetch(role)[:trusted])
      FileUtils.mkdir_p(dir)
      File.write(dir.join("#{Digest::SHA256.hexdigest(key.public_to_der)[0, 16]}.pem"), key.public_to_pem)
    end

    # 設定に固定した相手の公開鍵。KMS を使う環境で指定がなければ止める（手元の鍵のフォルダに落とさない）
    def pinned
      ENV["EDC_RELEASE_TRUSTED_KEYS"].presence || (raise KeyError, "EDC_RELEASE_TRUSTED_KEYS を設定してください" if kms_key)
    end

    def trusted_keys(role = :uat)
      if (pems = pinned)
        return pems.gsub("\\n", "\n").scan(/-----BEGIN PUBLIC KEY-----.+?-----END PUBLIC KEY-----/m).map { OpenSSL::PKey.read(_1) }
      end

      Dir[Settings.key_root.join(ROLES.fetch(role)[:trusted], "*.pem").to_s].sort.map { OpenSSL::PKey.read(File.read(_1)) }
    end
  end
end
