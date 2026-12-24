# frozen_string_literal: true

module Mcp
  module Tools
    # 1 症例のフォームデータを AI ビューで返す（DS-05 14 章、DS-08 8 章、URS-MCP-007）。フォームの記録ごとに 1 件で、
    # 入力状態・フリーズとロック・署名・SDV と未解決のクエリを付ける。同意撤回でデータを使わない症例（exclude）は値を返さない。
    # 記録は mcp_record_read（返したフォームの症例を数える。決定 8）
    module FormDataGet
      FILTER_KEYS = %w[subject].freeze

      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        conditions = { "study" => call.study.oid, "subject" => args["subject"], "forms" => args["forms"], "events" => args["events"] }
        pager = Pager.new(args, conditions:, default_size: 20)
        subject, basis, items, total = Tools.read(call) do
          subject = Tools.visible_subjects(call, "data.read_ai").find_by(subject_no: args["subject"])
          raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.subject_not_found", subject: args["subject"])) unless subject
          next [ subject, "none", [], 0 ] if excluded?(subject)

          defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study_id))
          reader = AiView::Reader.new(study_id:, defn:)
          anchor, basis = reader.anchors([ subject ]).fetch(subject.id)
          records = reader.forms(subject_ids: [ subject.id ], forms: args["forms"], events: args["events"])
          page = records[pager.offset, pager.size] || []
          [ subject, basis, page.map { item(reader, _1, anchor) }, records.size ]
        end
        ReadLog.record!(call, filters: conditions.compact, subject_ids: items.any? ? [ subject.id ] : [],
                              forms: items.map { "#{_1['event']}/#{_1['form']}" }, count: true)
        body = { "subject" => subject.subject_no, "day_basis" => basis, "next_cursor" => pager.next_cursor(total), "items" => items }
        body["data_excluded"] = true if excluded?(subject)
        [ body, summary(call, subject, items, total) ]
      end

      def excluded?(subject) = subject.withdrawal_data_use == "exclude"

      def item(reader, record, anchor)
        data = reader.convert(record, anchor)
        { "event" => record.event_oid, "repeat" => record.repeat_no, "form" => record.form_oid, "status" => record.status,
          "lock" => record.lock, "signed" => record.signed?, "sdv" => record.sdv, "values" => data["values"],
          "rows" => data["rows"], "open_queries" => record.open_queries }
      end

      def summary(call, subject, items, total)
        return I18n.t("mcp.tools.form_data_get_excluded", subject: subject.subject_no) if excluded?(subject)

        I18n.t("mcp.tools.form_data_get", study: call.study.oid, subject: subject.subject_no, total:, count: items.size)
      end
    end
  end
end
