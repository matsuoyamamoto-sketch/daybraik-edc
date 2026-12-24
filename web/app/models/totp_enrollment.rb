# frozen_string_literal: true

# TOTP の登録画面に出すもの（DS-02 5.1）。登録途中の TOTP と、ログイン ID から作る
class TotpEnrollment
  attr_reader :uri, :secret

  def initialize(credential, login:)
    @uri = Identity::Totp.provisioning_uri(credential.secret, login)
    @secret = Identity::Totp.display_secret(credential.secret)
  end
end
