# frozen_string_literal: true

module Mcp
  module Tools
    # 逸脱の一覧（DS-07 6 章・決定 9、MCP 設計書 4.1 F）。deviation: true のチェックのシステムクエリを「データは正しい」で閉じたもの。
    # 施設を限った付与ではその施設だけ（data.read_ai）。value はクエリの対象の項目の今の値（AI ビュー）、window はその Visit の回の
    # ウィンドウ（spec の events[].window。その Visit の起点（window.anchor）からの日数を、その症例の AI の起点の相対日に直したもの。
    # Visit の起点の日か AI の起点がなければ返さない。DS-05 7.2）。
    # 同意撤回でデータを使わない症例は値を返さない。読み取りは mcp_record_read に残す（値を返すので数える）
    module DeviationList
      extend Db::Connection

      FILTER_KEYS = %w[site subjects checks].freeze
      BASE_SQL = <<~SQL.squish
        FROM deviations dv
        JOIN queries q ON q.study_id = dv.study_id AND q.id = dv.query_id
        JOIN subjects s ON s.study_id = dv.study_id AND s.id = dv.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
        JOIN event_instances ei ON ei.study_id = dv.study_id AND ei.id = dv.event_instance_id
        JOIN form_instances fi ON fi.study_id = q.study_id AND fi.id = q.form_instance_id
        WHERE dv.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[]))
          AND ($3::text IS NULL OR ss.site_code = $3) AND ($4::text[] IS NULL OR s.subject_no = ANY($4::text[]))
          AND ($5::text[] IS NULL OR dv.check_oid = ANY($5::text[]))
      SQL
      COLUMNS = "dv.check_oid, s.subject_no, ss.site_code, ei.event_oid, ei.repeat_no, fi.form_oid, q.item_oid, q.row_no"

      module_function

      def call(call)
        args = call.args
        conditions = { "study" => call.study.oid }.merge(args.slice("site", "subjects", "checks"))
        pager = Pager.new(args, conditions:, default_size: 20)
        items, total, subject_ids, forms = Tools.read(call) do
          sites = Sites::Visibility.site_ids(call.ctx, call.study.id, "data.read_ai")
          binds = [ call.study.id, sites && "{#{sites.join(',')}}", args["site"], array(args["subjects"]), array(args["checks"]) ]
          total = conn.select_value("SELECT count(*) #{BASE_SQL}", "Mcp::Tools", binds).to_i
          rows = conn.select_all("SELECT #{COLUMNS} #{BASE_SQL} ORDER BY dv.recorded_at, dv.id LIMIT #{pager.size} OFFSET #{pager.offset}",
                                 "Mcp::Tools", binds).to_a
          defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(call.study.id))
          points = Queries::Points.new(study_id: call.study.id, defn:)
          items = rows.map { item(_1, points, defn) }
          returned = rows.reject { points.subject(_1["subject_no"]).withdrawal_data_use == "exclude" }
          [ items, total, returned.map { points.subject(_1["subject_no"]).id }, returned.map { "#{_1['event_oid']}/#{_1['form_oid']}" } ]
        end
        ReadLog.record!(call, filters: conditions, subject_ids:, forms:, count: true)
        body = { "total" => total, "next_cursor" => pager.next_cursor(total), "items" => items }
        [ body, I18n.t("mcp.tools.deviation_list", study: call.study.oid, total:, count: items.size) ]
      end

      def item(r, points, defn)
        subject = points.subject(r["subject_no"])
        out = { "subject" => r["subject_no"], "site" => r["site_code"], "check" => r["check_oid"], "event" => r["event_oid"],
                "repeat" => r["repeat_no"].to_i }
        return out if subject.withdrawal_data_use == "exclude"

        point = points.resolve({ "subject" => r["subject_no"], "event" => r["event_oid"], "repeat" => r["repeat_no"].to_i,
                                 "form" => r["form_oid"], "item" => r["item_oid"], "row" => r["row_no"].to_i })
        out["value"] = points.ai_value(point) if point
        window = window(defn, r["event_oid"], r["repeat_no"].to_i, subject, points)
        out["window"] = window if window
        out
      end

      # その回のウィンドウ（Visit の起点を Day 1 とした予定日の前後 minus・plus 日。Subjects::Schedule と同じ）を、その症例の AI の起点の相対日にする
      def window(defn, event_oid, repeat_no, subject, points)
        spec = defn.event(event_oid)&.dig("window")
        return nil unless spec.is_a?(Hash) && spec["target_day"]

        dates = Subjects::Schedule.new(study_id: subject.study_id, defn:).window_on(subject, event_oid, repeat_no) or return nil
        ai_anchor = points.reader.anchors([ subject ]).fetch(subject.id).first or return nil
        { "dy_min" => AiView::Transform.study_day(dates[1], ai_anchor), "dy_max" => AiView::Transform.study_day(dates[2], ai_anchor) }
      end

      def array(values) = values.presence && "{#{values.map { %("#{_1}") }.join(',')}}"
    end
  end
end
