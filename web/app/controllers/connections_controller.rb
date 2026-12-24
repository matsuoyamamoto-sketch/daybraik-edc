# frozen_string_literal: true

# 「接続中のアプリ」（DS-02 11.7）: 本人の有効な OAuth の認可（Claude Code など）の一覧と失効
class ConnectionsController < ApplicationController
  before_action { @nav_active = "connections" }

  def index
    grants = Db::Scope.read(request_ctx, studies: []) do
      Identity::OauthGrants.active_for(Current.actor).map do |grant|
        { id: grant.id, client: grant.application.name, authorized_at: helpers.local_time(grant.created_at),
          last_used_at: grant.last_used_at&.then { helpers.local_time(_1) },
          expires_at: helpers.local_time([ grant.expires_at, grant.idle_at ].min), scopes: grant.scope_list.join(" "),
          revoke_url: revoke_connection_path(grant) }
      end
    end
    render inertia: "Connections/Index", props: { grants:, urls: { account: account_path } }
  end

  def revoke
    if Identity::OauthGrants.revoke_own!(request_ctx, params[:id])
      redirect_to connections_path, notice: t("connections.revoked")
    else
      redirect_to connections_path, alert: t("connections.not_found")
    end
  end
end
