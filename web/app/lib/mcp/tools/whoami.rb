# frozen_string_literal: true

module Mcp
  module Tools
    # 接続確認（MCP 設計書 4 章 A）。作業の最初に呼び、接続先の環境を確かめる
    module Whoami
      module_function

      def call(call)
        user = call.ctx.actor
        body = { "env" => Settings.env, "user" => { "login" => user.login, "name" => user.name_ja },
                 "scopes" => call.auth.scopes.sort, "server_version" => Endpoint::VERSION }
        [ body, I18n.t("mcp.tools.whoami", env: Settings.env_label, login: user.login) ]
      end
    end
  end
end
