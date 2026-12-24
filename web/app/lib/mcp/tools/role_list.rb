# frozen_string_literal: true

module Mcp
  module Tools
    # 試験のロールと権限（公開のときに spec の roles から写したもの。MCP 設計書 4 章 E）
    module RoleList
      module_function

      def call(call)
        roles = Tools.read(call) { Role.where(study_id: call.study.id, active: true).order(:code).to_a }
        items = roles.map do |r|
          { "role" => r.code, "name" => Tools.name_of(r), "permissions" => r.permissions.sort, "blinded" => r.blinded,
            "site_scoped" => r.site_scoped }
        end
        [ { "roles" => items }, I18n.t("mcp.tools.role_list", study: call.study.oid, count: items.size) ]
      end
    end
  end
end
