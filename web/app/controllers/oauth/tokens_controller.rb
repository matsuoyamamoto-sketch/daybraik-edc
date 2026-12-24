# frozen_string_literal: true

module Oauth
  # トークンの発行と失効（DS-02 11.3〜11.5）。Doorkeeper の処理の前後に EDC の規則を足す
  #
  # 認可コードの交換（grant_type=authorization_code）
  # - resource（RFC 8707）を送るなら、この環境の MCP の URL と一致すること（違えば invalid_target）
  # - 使用済みのコードが再び使われたら、そのコードから発行したトークンの認可（family）を失効させ（code_reuse）、
  #   アクセスログ token_reuse_detected と本人・管理者へのメール
  # - 交換に失敗したコードは使えなくする（code_verifier の総当たりを防ぐ）
  # - 新しい認可を作り、前の認可を superseded で失効させる（Identity::OauthGrants）。本人に「接続された」のメール
  #
  # リフレッシュ（grant_type=refresh_token）
  # - 失効済みのリフレッシュトークンが使われたら、認可ごと失効させる（refresh_reuse。回転の後の古いトークンの再利用）
  # - 認可の 7 日・24 時間を過ぎていれば失効させて invalid_grant
  # - 利用者が有効でない・ロック中・パスワードの期限切れなら invalid_grant（DS-02 4.3）
  #
  # 失効（/oauth/revoke。RFC 7009）: トークンの認可ごと失効させる（user_revoked。claude mcp logout など）
  class TokensController < Doorkeeper::TokensController
    include ServiceResponses

    before_action :set_current_request

    def create
      case params[:grant_type]
      when "authorization_code" then return if refuse_code_request
      when "refresh_token" then return if refuse_refresh_request
      end
      super
      after_create
    end

    def revoke
      super
      family = revocable_token&.token&.family
      return unless response.status == 200 && family && !family.revoked?

      Identity::OauthGrants.revoke!(family, "user_revoked")
      record(event: "token_revoked", user_id: family.user_id, filters: { reason: "user_revoked", via: "revoke_endpoint" })
    end

    private

    def set_current_request
      Current.request_id = request.request_id
      Current.client_ip = request.remote_ip
      Current.user_agent = request.user_agent
    end

    # ---- 認可コード
    def refuse_code_request
      return true if refuse_resource

      @grant = OauthAccessGrant.by_token(params[:code].to_s) if params[:code].present?
      @grant_was_revoked = @grant&.revoked?
      if @grant_was_revoked
        families = Identity::OauthGrants.revoke_from_code!(@grant)
        report_reuse(@grant.resource_owner_id, "code_reuse", families.size) if families.any?
      end
      Current.oauth_family = :new
      false
    end

    # ---- リフレッシュ
    def refuse_refresh_request
      return true if refuse_resource

      token = OauthAccessToken.by_refresh_token(params[:refresh_token].to_s) if params[:refresh_token].present?
      return false unless token # Doorkeeper が invalid_grant を返す

      family = token.family
      if token.revoked?
        report_reuse(family.user_id, "refresh_reuse", 1) if Identity::OauthGrants.revoke!(family, "refresh_reuse")
        return false # 失効済みなので Doorkeeper が invalid_grant を返す
      end
      return false if Identity::OauthGrants.expire_if_due!(family) # 失効させたので invalid_grant

      user = User.find(token.resource_owner_id)
      return grant_error(:invalid_grant, I18n.t("oauth.errors.user_unusable")) unless usable?(user)

      Current.oauth_family = family
      false
    end

    def usable?(user) = user.status == "active" && user.locked_at.nil? && !user.password_expired?

    # ---- 共通
    def refuse_resource
      given = params[:resource].to_s.delete_suffix("/")
      return false if given.empty? || given == Mcp::Settings.resource

      grant_error(:invalid_target, I18n.t("oauth.errors.invalid_target"))
      true
    end

    def grant_error(code, description)
      cache_no_store
      render json: { error: code, error_description: description }, status: :bad_request
      true
    end

    # 交換・リフレッシュの後
    def after_create
      if response.status == 200
        family = Current.oauth_new_family
        connected!(family) if family
      elsif @grant && !@grant_was_revoked
        @grant.revoke # 失敗したコードはもう使えない
      end
    end

    # 新しい認可: 前の認可の失効（superseded）をアクセスログに残し、本人に知らせる（DS-02 12 章）
    def connected!(family)
      superseded = family.superseded_ids.to_a
      user = User.find(family.user_id)
      with_scope do
        if superseded.any?
          AccessLog.write(ctx, event: "token_revoked", actor: user, filters: { reason: "superseded", families: superseded })
        end
        Notify.mail(IdentityMailer, :oauth_connected, **Identity::Recipient.of(user), client: family.application.name,
                                                       at: family.created_at)
      end
    end

    # 再利用の検出（漏えいの疑い）: アクセスログと、本人・管理者へのメール（DS-02 11.5）
    def report_reuse(user_id, reason, families)
      user = User.find(user_id)
      with_scope do
        AccessLog.write(ctx, event: "token_reuse_detected", actor: user, filters: { reason:, families_revoked: families })
        Notify.mail(IdentityMailer, :token_reuse_detected, **Identity::Recipient.of(user), at: Time.current)
        Notify.admins(IdentityMailer, :token_reuse_detected_admin, login: user.login, user_name: user.name_ja, at: Time.current)
      end
    end

    def record(event:, user_id:, filters:)
      user = User.find(user_id)
      with_scope { AccessLog.write(ctx, event:, actor: user, filters:) }
    end

    def with_scope(&) = Db::Scope.write(ctx, studies: [], &)

    # トークンの窓口は未ログインの処理（操作者はシステム利用者。アクセスログの actor は対象の利用者）
    def ctx
      @ctx ||= RequestContext.system(channel: "web", request_id: Current.request_id, client_ip: Current.client_ip,
                                     user_agent: Current.user_agent)
    end
  end
end
