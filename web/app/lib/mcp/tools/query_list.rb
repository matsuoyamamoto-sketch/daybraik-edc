# frozen_string_literal: true

module Mcp
  module Tools
    # クエリの一覧（DS-07 12 章、MCP 設計書 4.1 G）。施設を限った付与ではその施設のクエリだけ（query.read）。対象は DataPoint、
    # 日時は返さず経過日数で返す。文面は利用者の言語（無ければもう一方）。文面・やりとりの本文は日付・番号を伏せて返す（6.4。
    # 施設の回答文に加え、DM・モニターが書いた文面にも実日付がありうるため）。読み取りは mcp_record_read に残す（値は返さないので数えない）
    module QueryList
      extend Db::Connection

      FILTER_KEYS = %w[site subjects status].freeze
      BASE_SQL = <<~SQL.squish
        FROM queries q
        JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
        JOIN event_instances ei ON ei.study_id = q.study_id AND ei.id = q.event_instance_id
        JOIN form_instances fi ON fi.study_id = q.study_id AND fi.id = q.form_instance_id
        WHERE q.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[]))
          AND ($3::text IS NULL OR ss.site_code = $3) AND ($4::text[] IS NULL OR s.subject_no = ANY($4::text[]))
          AND ($5::text[] IS NULL OR q.status = ANY($5::text[])) AND ($6::text[] IS NULL OR q.origin = ANY($6::text[]))
          AND ($7::text IS NULL OR fi.form_oid = $7) AND ($8::int IS NULL OR q.raised_at <= now() - make_interval(days => $8::int))
      SQL
      COLUMNS = <<~SQL.squish
        q.id, q.number, q.status, q.origin, q.text, q.check_oid, q.group_oid, q.row_no, q.item_oid,
        floor(extract(epoch FROM (now() - q.raised_at)) / 86400)::int AS age_days,
        s.id AS subject_id, s.subject_no, ei.event_oid, ei.repeat_no, fi.form_oid
      SQL
      MESSAGES_SQL = <<~SQL.squish
        SELECT query_id, kind, close_kind, body, floor(extract(epoch FROM (now() - created_at)) / 86400)::int AS age_days
          FROM query_messages WHERE study_id = $1 AND query_id = ANY($2::bigint[]) ORDER BY id
      SQL

      module_function

      def call(call)
        args = call.args
        conditions = { "study" => call.study.oid }.merge(args.slice("site", "subjects", "status", "origin", "form", "min_age_days"))
        pager = Pager.new(args, conditions:, default_size: 20)
        lang = call.ctx.actor.locale.to_s == "en" ? "en" : "ja"
        items, total, subject_ids = Tools.read(call) do
          sites = Sites::Visibility.site_ids(call.ctx, call.study.id, "query.read")
          binds = [ call.study.id, sites && "{#{sites.join(',')}}", args["site"], array(args["subjects"]), array(args["status"]),
                    array(args["origin"]), args["form"], args["min_age_days"] ]
          total = conn.select_value("SELECT count(*) #{BASE_SQL}", "Mcp::Tools", binds).to_i
          rows = conn.select_all("SELECT #{COLUMNS} #{BASE_SQL} ORDER BY q.raised_at, q.id LIMIT #{pager.size} OFFSET #{pager.offset}",
                                 "Mcp::Tools", binds).to_a
          messages = messages(call.study.id, rows.map { _1["id"] })
          [ rows.map { item(_1, messages[_1["id"]] || [], lang) }, total, rows.map { _1["subject_id"].to_i } ]
        end
        ReadLog.record!(call, filters: conditions, subject_ids:, count: false)
        body = { "total" => total, "next_cursor" => pager.next_cursor(total), "items" => items }
        [ body, I18n.t("mcp.tools.query_list", study: call.study.oid, total:, count: items.size) ]
      end

      def item(r, messages, lang)
        text = r["text"].is_a?(String) ? JSON.parse(r["text"]) : r["text"]
        { "query_id" => r["number"], "target" => target(r), "check" => r["check_oid"], "status" => r["status"], "origin" => r["origin"],
          "text" => AiView::Transform.scrub((text[lang] || text.values.first).to_s),
          "responses" => messages.map { response(_1) }, "age_days" => r["age_days"].to_i }.compact
      end

      # by_role: 施設の回答は site、発行者側（DM・モニター）の再質問・クローズ・取り消しは reviewer、システムの自動クローズは system
      def response(m)
        role = if m["kind"] == "answer" then "site"
        elsif m["close_kind"] == "auto" then "system"
        else "reviewer"
        end
        { "kind" => m["close_kind"] ? "close_#{m['close_kind']}" : m["kind"], "by_role" => role,
          "text" => AiView::Transform.scrub(m["body"].to_s), "age_days" => m["age_days"].to_i }
      end

      def target(r)
        { "subject" => r["subject_no"], "event" => r["event_oid"], "repeat" => r["repeat_no"].to_i, "form" => r["form_oid"],
          "item" => r["item_oid"], "row" => r["row_no"].to_i }
      end

      def messages(study_id, ids)
        return {} if ids.empty?

        conn.select_all(MESSAGES_SQL, "Mcp::Tools", [ study_id, "{#{ids.join(',')}}" ]).to_a.group_by { _1["query_id"] }
      end

      def array(values) = values.presence && "{#{values.map { %("#{_1}") }.join(',')}}"
    end
  end
end
