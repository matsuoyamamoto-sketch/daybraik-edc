# frozen_string_literal: true

module Mcp
  module Tools
    # 利用者が参加する試験の一覧（study.read を持つ試験だけ）。施設を限った付与でも試験の情報は返す（MCP 設計書 4 章 E）
    module StudyList
      module_function

      def call(call)
        args = call.args
        rows = Db::Scope.read(call.ctx, studies: :all) do
          rel = Study.order(:oid)
          rel = rel.where(status: args["status"]) if args["status"]
          rel = rel.where(regulatory_category: args["regulatory_category"]) if args["regulatory_category"]
          studies = rel.to_a.select { call.permissions[_1.id].include?("study.read") }
          roles = my_roles(call.ctx.actor, studies.map(&:id))
          studies.map { item(_1, roles[_1.id]) }
        end
        items, next_cursor = Pager.new(args, conditions: args.slice("status", "regulatory_category")).page(rows)
        [ { "total" => rows.size, "next_cursor" => next_cursor, "items" => items },
          I18n.t("mcp.tools.study_list", total: rows.size, count: items.size) ]
      end

      def item(study, roles)
        { "study" => study.oid, "name" => Tools.name_of(study), "regulatory_category" => study.regulatory_category,
          "blinding" => BLINDING.fetch(study.blinding), "status" => study.status, "my_roles" => roles || [] }
      end

      def my_roles(user, study_ids)
        RoleAssignment.active.where(user_id: user.id, study_id: study_ids).joins(:role).pluck(:study_id, "roles.code")
                      .group_by(&:first).transform_values { |rows| rows.map(&:last).uniq.sort }
      end
    end
  end
end
