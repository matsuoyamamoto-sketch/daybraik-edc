# frozen_string_literal: true

module Mcp
  module Tools
    # AI の下書きの承認の状況（DS-07 7.2・7.3、URS-QRY-005）。既定は自分が作った下書きだけ（mine_only）。stats は状態の絞り込みの前の
    # 件数と採用率（承認 ＋ 修正して承認）÷（決定済み − 期限切れ）。施設を限った付与の人はその施設の症例の下書きだけ。
    # 却下の理由は日付・番号を伏せて返す（MCP 設計書 6.4）
    module QueryDraftList
      extend Db::Connection

      SQL = <<~SQL.squish
        FROM query_drafts d
        JOIN subjects s ON s.study_id = d.study_id AND s.id = d.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
        JOIN event_instances ei ON ei.study_id = d.study_id AND ei.id = d.event_instance_id
        JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
        LEFT JOIN queries q ON q.study_id = d.study_id AND q.approved_draft_id = d.id
        WHERE d.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[]))
          AND ($3::text[] IS NULL OR d.status = ANY($3::text[])) AND ($4::bigint IS NULL OR d.created_by = $4)
      SQL
      COLUMNS = "d.number, d.status, d.reject_reason, d.expire_reason, d.item_oid, d.row_no, s.subject_no, ei.event_oid, ei.repeat_no, " \
                "fi.form_oid, q.number AS query_number"

      module_function

      def call(call)
        args = call.args
        mine = args.fetch("mine_only", true)
        conditions = { "study" => call.study.oid, "status" => args["status"], "mine_only" => mine }
        pager = Pager.new(args, conditions:, default_size: 20)
        items, total, stats = Tools.read(call) do
          sites = Sites::Visibility.site_ids(call.ctx, call.study.id, "query.read")
          site_array = sites && "{#{sites.join(',')}}"
          creator = mine ? call.ctx.actor.id : nil
          binds = [ call.study.id, site_array, args["status"] && "{#{args['status'].join(',')}}", creator ]
          total = conn.select_value("SELECT count(*) #{SQL}", "Mcp::Tools", binds).to_i
          rows = conn.select_all("SELECT #{COLUMNS} #{SQL} ORDER BY d.created_at, d.id LIMIT #{pager.size} OFFSET #{pager.offset}",
                                 "Mcp::Tools", binds).to_a
          stats = Queries::Stats.new(call.study.id, sites).drafts(created_by: creator).except("oldest_pending_days")
          [ rows.map { item(_1) }, total, stats ]
        end
        body = { "stats" => stats, "total" => total, "next_cursor" => pager.next_cursor(total), "items" => items }
        [ body, I18n.t("mcp.tools.query_draft_list", study: call.study.oid, total:, count: items.size, pending: stats["pending"]) ]
      end

      def item(r)
        target = { "subject" => r["subject_no"], "event" => r["event_oid"], "repeat" => r["repeat_no"].to_i, "form" => r["form_oid"],
                   "item" => r["item_oid"], "row" => r["row_no"].to_i }
        { "draft_id" => r["number"], "target" => target, "status" => r["status"],
          "reject_reason" => r["reject_reason"] && AiView::Transform.scrub(r["reject_reason"]), "expire_reason" => r["expire_reason"],
          "query_id" => r["query_number"] }.compact
      end
    end
  end
end
