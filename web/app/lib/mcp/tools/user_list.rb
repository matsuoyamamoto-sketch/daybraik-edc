# frozen_string_literal: true

module Mcp
  module Tools
    # 試験の利用者と権限の一覧（DS-02 9 章）。有効な付与ごとに 1 行（テスト用の役の付与・取り消した付与は出さない）。
    # 施設を限った利用者の管理（標準では PI）ではその施設の施設単位のロールの行だけ（試験の利用者の画面と同じ）。
    # 本人確認待ちはアカウントがないため出さない（画面の試験の利用者の上に出る）
    module UserList
      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        rows = Tools.read(call) do
          rel = RoleAssignment.active.where(study_id:).includes(:user, :role).joins(:user, :role).order("users.login", "roles.code", :site_id)
          rel = rel.where(roles: { code: args["role"] }) if args["role"]
          managed = Access::ManagedSites.site_ids(call.ctx, study_id)
          rel = rel.where(site_id: managed, roles: { site_scoped: true }) if managed
          sites = StudySite.where(study_id:).to_h { [ _1.site_id, _1.site_code ] }
          if args["site"]
            site_id = sites.key(args["site"])
            rel = site_id ? rel.where(site_id:) : rel.none
          end
          rel.map do |a|
            { "login" => a.user.login, "name" => a.user.display_name, "site" => sites[a.site_id], "role" => a.role.code,
              "active" => a.user.status == "active" && a.role.active, "status" => a.user.status }
          end
        end
        conditions = { "study" => call.study.oid, "site" => args["site"], "role" => args["role"] }
        items, next_cursor = Pager.new(args, conditions:).page(rows)
        [ { "total" => rows.size, "next_cursor" => next_cursor, "items" => items },
          I18n.t("mcp.tools.user_list", study: call.study.oid, total: rows.size, count: items.size) ]
      end
    end
  end
end
