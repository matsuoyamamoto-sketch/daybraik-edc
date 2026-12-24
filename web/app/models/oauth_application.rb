# frozen_string_literal: true

# OAuth の事前登録クライアント（DS-02 11.1）。公開クライアントだけ（シークレットなし。DB の oa_public_only）。
# 無効（active = false）のクライアントは、認可・トークンのどちらでも見つからないものとして扱う
class OauthApplication < ApplicationRecord
  self.table_name = "oauth_applications"
  include ::Doorkeeper::Orm::ActiveRecord::Mixins::Application

  def self.by_uid(uid) = find_by(uid: uid.to_s, active: true)

  # 登録が http://localhost なら、認可の要求の戻り先はどのポートでもよい（RFC 8252 7.3。DS-02 決定 2026-12-23）。
  # Claude Code は受け口に空いているポートを使う。ホスト（localhost だけ）とパスは登録と同じで、問い合わせ・利用者情報・# は付けられない
  # （Doorkeeper がポートを見ないのは 127.0.0.1 などの IP アドレスだけのため、ここで見る）
  def accepts_loopback?(url)
    own = URI(redirect_uri)
    return false unless own.scheme == "http" && own.host == "localhost" && own.query.nil?

    port, path = %r{\Ahttp://localhost:([1-9][0-9]{0,4})(/[^\s?#]*)\z}.match(url.to_s)&.captures
    port.to_i.between?(1, 65_535) && path == own.path
  end

  # 登録済みのリダイレクト URI のオリジン（同意の画面の CSP の form-action に入れる。DS-02 11.2）。localhost はどのポートでも
  def redirect_origin
    uri = URI(redirect_uri)
    return "http://localhost:*" if uri.scheme == "http" && uri.host == "localhost"

    port = uri.port == uri.default_port ? "" : ":#{uri.port}"
    "#{uri.scheme}://#{uri.host}#{port}"
  end
end
