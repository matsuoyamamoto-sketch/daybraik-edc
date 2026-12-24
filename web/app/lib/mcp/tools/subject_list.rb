# frozen_string_literal: true

module Mcp
  module Tools
    # 症例の一覧（DS-05 4 章、7 章、9 章、14 章）。施設か状態の指定が要る（filter_required）。割付群は返さない（DS-08 8 章）。
    # 施設を限った data.read_ai の付与ではその施設の症例だけ。記録は mcp_record_read（数えない。決定 8）
    module SubjectList
      FILTER_KEYS = %w[site status].freeze

      SUBJECT_SQL = <<~SQL.squish
        SELECT s.id, count(*) FILTER (WHERE fs.signature_status IN ('unsigned', 'invalidated'))::integer,
               count(*) FILTER (WHERE fs.sdv_status IN ('pending', 'partial'))::integer
          FROM subjects s LEFT JOIN form_states fs ON fs.study_id = s.study_id AND fs.subject_id = s.id
         WHERE s.study_id = $1 AND s.id = ANY($2::bigint[]) GROUP BY s.id
      SQL
      STATES_SQL = <<~SQL.squish
        SELECT fs.subject_id, fi.event_instance_id, fs.form_oid, fs.has_values
          FROM form_states fs JOIN form_instances fi ON fi.study_id = fs.study_id AND fi.id = fs.form_instance_id
         WHERE fs.study_id = $1 AND fs.subject_id = ANY($2::bigint[])
      SQL
      QUERIES_SQL = <<~SQL.squish
        SELECT subject_id, count(*) FROM queries WHERE study_id = $1 AND subject_id = ANY($2::bigint[]) AND status IN ('open', 'answered')
         GROUP BY subject_id
      SQL
      # 症例の単位（又は試験の単位）のフリーズ・ロック、症例の単位の有効な署名（DS-10 4 章、6.1）
      LOCK_SQL = "SELECT id, edc_lock_level(study_id, id, NULL) FROM subjects WHERE study_id = $1 AND id = ANY($2::bigint[])"
      SIGNED_SQL = <<~SQL.squish
        SELECT DISTINCT g.target_id FROM signatures g
         WHERE g.study_id = $1 AND g.target_type = 'subject' AND g.target_id = ANY($2::bigint[]) AND g.meaning = 'responsibility'
           AND g.invalidated_at IS NULL AND edc_sig_settings($1) ->> 'level' = 'subject' AND (edc_sig_settings($1) ->> 'enabled')::boolean
      SQL

      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        conditions = { "study" => call.study.oid, "site" => args["site"], "status" => args["status"] }
        pager = Pager.new(args, conditions:, default_size: 20)
        total, items, ids = Tools.read(call) do
          defn = DataCapture::Definition.current_version(study_id)&.then { DataCapture::Definition.for_version(_1) }
          rel = Tools.visible_subjects(call, "data.read_ai")
          rel = rel.where(study_site_id: StudySite.where(study_id:, site_code: args["site"]).select(:id)) if args["site"]
          rel = rel.where(status: args["status"]) if args["status"]
          total = rel.count
          subjects = rel.includes(:study_site).order(:subject_no).offset(pager.offset).limit(pager.size).to_a
          [ total, defn ? rows(study_id, defn, subjects) : [], subjects.map(&:id) ]
        end
        next_cursor = pager.next_cursor(total)
        ReadLog.record!(call, filters: conditions.compact, subject_ids: ids, count: false)
        [ { "total" => total, "next_cursor" => next_cursor, "items" => items },
          I18n.t("mcp.tools.subject_list", study: call.study.oid, total:, count: items.size) ]
      end

      def rows(study_id, defn, subjects)
        return [] if subjects.empty?

        ids = "{#{subjects.map(&:id).join(',')}}"
        conn = ApplicationRecord.lease_connection
        anchors = AiView::Reader.new(study_id:, defn:).anchors(subjects)
        counts = conn.select_rows(SUBJECT_SQL, "Mcp::SubjectList", [ study_id, ids ]).to_h { [ _1.to_i, [ _2.to_i, _3.to_i ] ] }
        states = conn.select_rows(STATES_SQL, "Mcp::SubjectList", [ study_id, ids ]).group_by { _1[0].to_i }
        queries = conn.select_rows(QUERIES_SQL, "Mcp::SubjectList", [ study_id, ids ]).to_h { [ _1.to_i, _2.to_i ] }
        locks = conn.select_rows(LOCK_SQL, "Mcp::SubjectList", [ study_id, ids ]).to_h { [ _1.to_i, _2 ] }
        signed = conn.select_values(SIGNED_SQL, "Mcp::SubjectList", [ study_id, ids ]).to_set(&:to_i)
        events = EventInstance.where(study_id:, subject_id: subjects.map(&:id)).group_by(&:subject_id)
        subjects.map do |s|
          entered, missing = form_counts(defn, events[s.id] || [], states[s.id] || [])
          unsigned, sdv_pending = counts.fetch(s.id, [ 0, 0 ])
          last = (events[s.id] || []).max_by { [ _1.opened_at, _1.id ] }
          { "subject" => s.subject_no, "site" => s.study_site.site_code, "status" => s.status, "day_basis" => anchors[s.id][1],
            "last_event" => last && { "event" => last.event_oid, "repeat" => last.repeat_no },
            "forms_entered" => entered, "forms_missing" => missing, "open_queries" => queries[s.id] || 0,
            "data_excluded" => s.withdrawal_data_use == "exclude",
            "lock" => { "lock" => "locked", "freeze" => "frozen" }.fetch(locks[s.id], "none"),
            "signed" => signed.include?(s.id), "forms_unsigned" => unsigned, "forms_sdv_pending" => sdv_pending }.compact
        end
      end

      # 入力済み = 値のあるフォームの記録。未入力 = 開いた Visit の、spec のそのイベントの（使用中の）フォームのうち、記録がないか値がないもの
      # （症例 × Visit の表と同じ数え方。Subjects::Grid）
      def form_counts(defn, instances, states)
        by_event = states.group_by { _1[1].to_i }
        entered = 0
        missing = 0
        instances.each do |ei|
          recorded = (by_event[ei.id] || []).to_h { [ _1[2], [ true, "t" ].include?(_1[3]) ] }
          expected = defn.event_forms(ei.event_oid).reject { |_, retired| retired }.map(&:first) | recorded.keys
          expected.each { |f| recorded[f] ? entered += 1 : missing += 1 }
        end
        [ entered, missing ]
      end
    end
  end
end
