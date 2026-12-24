# frozen_string_literal: true

module Mcp
  module Tools
    # 試験の施設の一覧（DS-04 9 章）。施設番号・名称・状態・症例数。施設を限った付与ではその施設だけ（画面の一覧と同じ）
    module SiteList
      SUBJECTS_SQL = "SELECT study_site_id, count(*) FROM subjects WHERE study_id = $1 GROUP BY 1"

      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        rows = Tools.read(call) do
          allowed = Sites::Visibility.site_ids(call.ctx, study_id)
          rel = StudySite.where(study_id:).order(:site_code)
          rel = rel.where(status: args["status"]) if args["status"]
          rel = rel.where(site_id: allowed) if allowed
          counts = ApplicationRecord.lease_connection.select_rows(SUBJECTS_SQL, "Mcp::SiteList", [ study_id ]).to_h { [ _1.to_i, _2.to_i ] }
          rel.map do |ss|
            { "site" => ss.site_code, "name" => Tools.name_of(ss), "status" => ss.status, "subjects" => counts[ss.id] || 0 }
          end
        end
        items, next_cursor = Pager.new(args, conditions: { "study" => call.study.oid, "status" => args["status"] }).page(rows)
        [ { "total" => rows.size, "next_cursor" => next_cursor, "items" => items },
          I18n.t("mcp.tools.site_list", study: call.study.oid, total: rows.size, count: items.size) ]
      end
    end
  end
end
