# frozen_string_literal: true

module Oauth
  # 認可（同意）の画面（DS-02 11.1、11.2）
  #
  # 1. 要求を先に確かめる（ログインより前。誤った要求のためにログインさせない）
  #    - 未登録のクライアント・リダイレクト URI の不一致: リダイレクトせずにエラーの画面（攻撃者の URL へ送らない）
  #    - resource がこの環境の MCP の URL と違う: invalid_target で戻す。PKCE なし・plain・スコープ不正: Doorkeeper のエラーで戻す
  #      （どれも登録済みのリダイレクト先へ error・state・iss を付けて戻す）
  # 2. ログイン（多要素認証済みのセッション）がなければ、ログインの後にこの画面へ戻るよう覚えてからログインの画面へ
  # 3. パスワードの期限切れなら、変更の画面だけ（DS-02 4.3）
  # 4. 同意の画面: クライアント名・環境名・スコープ。スコープは要求 ∩ 利用者のロールで使えるもの（MCP 設計書 3 章）に絞る。
  #    同意を記憶しない（毎回求める）
  # 5. 承認でコード（60 秒・1 回）を発行し、code・state・iss（RFC 9207）を付けて戻す。拒否は access_denied
  #
  # 画面には X-Frame-Options: DENY と CSP（form-action にリダイレクト先のオリジン。承認の後のリダイレクトにも効くため）を付ける
  class AuthorizationsController < Doorkeeper::AuthorizationsController
    skip_before_action :authenticate_resource_owner!
    skip_before_action :require_login, :require_unexpired_password
    before_action :default_resource
    before_action :refuse_invalid_request, only: %i[new create]
    before_action :require_oauth_login
    before_action :require_unexpired_password
    after_action :frame_deny
    helper_method :pre_auth_params

    content_security_policy do |policy|
      policy.form_action :self, *redirect_origins
    end

    def new
      @client = pre_auth.client.application
      @scopes = granted_scopes
      @not_granted = pre_auth.scopes.to_a - @scopes
      return redirect_with_error("access_denied", t("oauth.errors.no_scopes")) if @scopes.empty?

      render inertia: "Oauth/Consent", props: consent_props
    end

    def create
      scopes = granted_scopes
      return redirect_with_error("access_denied", t("oauth.errors.no_scopes")) if scopes.empty?

      params[:scope] = scopes.join(" ")
      @pre_auth = nil # 絞ったスコープで作り直す
      super
      record("oauth_authorized", scopes:) if authorize_response.is_a?(Doorkeeper::OAuth::CodeResponse)
    end

    def destroy
      super
      record("oauth_denied") if response.redirect? && pre_auth.client_valid?
    end

    private

    # Doorkeeper は利用者を覚える（memo）が、ログインの確認より前に要求を確かめるため、毎回 Current から読む
    def current_resource_owner = Current.actor

    # 同意の画面（React。中央のカード）。承認・拒否は通常のフォームで /oauth/authorize へ送る（hidden の値は Doorkeeper の
    # pre_auth_params。承認では、絞ったスコープを送る）
    def consent_props
      fields = pre_auth_params.to_h.transform_values(&:to_s)
      { env_label: Mcp::Settings.env_label, client: @client.name,
        scopes: @scopes.map { { scope: _1, label: t("oauth.scopes.#{_1}") } }, not_granted: @not_granted,
        approve: { action: oauth_authorization_path, method: "post", fields: fields.except("scope").merge("scope" => @scopes.join(" ")) },
        deny: { action: oauth_authorization_path, method: "delete", fields: } }
    end

    # 認可の要求の誤りの画面（Doorkeeper の誤りの ERB の代わり。外へ戻すか・ここに出すかは Doorkeeper が決める）
    def render_error_response(error_response)
      render inertia: "Auth/Message", props: { title: t("oauth.error.title"), message: t("oauth.error.lead"),
                                               code: error_response.name.to_s, note: t("oauth.error.contact") },
             status: error_response.status
    end

    # resource を省いた要求は、この環境の MCP を対象とみなす（DB の resource は必須）
    def default_resource
      params[:resource] = Mcp::Settings.resource if params[:resource].blank?
    end

    def refuse_invalid_request
      return if refuse_invalid_client?
      return redirect_with_error("invalid_target", t("oauth.errors.invalid_target")) if resource_mismatch?

      render_error unless pre_auth.authorizable?
    end

    def resource_mismatch? = params[:resource].to_s.delete_suffix("/") != Mcp::Settings.resource

    def require_oauth_login
      require_login
      return unless performed? # ログインの画面へ。ログインの後に、この要求の画面へ戻る

      write_temp_cookie(Mcp::Settings.return_cookie, oauth_authorization_path(pre_auth_params.to_h),
                        expires: Mcp::Settings.return_for.from_now)
    end

    # 要求したスコープのうち、利用者の今のロールで使えるもの
    def granted_scopes = pre_auth.scopes.to_a & Mcp::Policy.reachable_scopes(request_ctx)

    # Doorkeeper の応答に iss を付けてリダイレクトする（RFC 9207）
    def redirect_or_render(auth)
      return super unless auth.redirectable? && !pre_auth.form_post_response?

      redirect_to with_iss(auth.redirect_uri), allow_other_host: true
    end

    def redirect_with_error(code, description)
      uri = URI(pre_auth.redirect_uri)
      query = URI.decode_www_form(uri.query.to_s) + [ [ "error", code ], [ "error_description", description ] ]
      query << [ "state", params[:state] ] if params[:state].present?
      uri.query = URI.encode_www_form(query)
      redirect_to with_iss(uri.to_s), allow_other_host: true
    end

    def with_iss(url)
      uri = URI(url)
      uri.query = URI.encode_www_form(URI.decode_www_form(uri.query.to_s) + [ [ "iss", Mcp::Settings.issuer ] ])
      uri.to_s
    end

    def record(event, scopes: nil)
      filters = { client: pre_auth.client.application.uid, scopes: }.compact
      Db::Scope.write(request_ctx, studies: []) { AccessLog.write(request_ctx, event:, filters:) }
    end

    def redirect_origins
      app = OauthApplication.by_uid(params[:client_id])
      app ? [ app.redirect_origin ] : []
    end

    def frame_deny = response.headers["X-Frame-Options"] = "DENY"
  end
end
