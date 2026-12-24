# frozen_string_literal: true

module AiView
  # MCP のデータ読み取り（form_data_get・data_listing。DS-05 14 章、DS-08 8 章）のための読み込みと変換。Db::Scope の中で呼ぶ。
  #
  #   reader = AiView::Reader.new(study_id:, defn:)          # defn は試験の今の版（相対日の起点の設定）
  #   reader.anchors(subjects)                               # => { 症例 ID => [起点の Date か nil, "reference" | "fallback" | "none"] }
  #   records = reader.forms(subject_ids:, forms: nil, events: nil)
  #   reader.convert(record, anchor)                         # => { "values" => {ITEM => AiValue}, "rows" => {GROUP => [{row, values}]} }
  #
  # - フォームの値は、そのフォームの記録の定義の版で変換する（DS-05 5 章。項目の設定 identifiable・ai_exposure・コードリスト）。
  # - 削除した行は返さない。未実施は {not_done: true}。使用終了の項目は値があるときだけ返す。
  # - 起点は症例ごとに study.ai.reference_date、なければ reference_fallback（MCP 設計書 6.1）。起点の日付そのものは返さない
  class Reader
    include Db::Connection

    Record = Data.define(:form_instance_id, :subject_id, :event_instance_id, :event_oid, :repeat_no, :form_oid, :version_id,
                         :entry_status, :has_values, :lock_level, :signature_status, :sdv_status, :rows, :open_queries) do
      # 入力状態（DS-05 6.1）・フリーズとロック・署名・SDV（DS-10。tools.yaml の form_data_get の形）
      def status = entry_status == "complete" ? "complete" : (has_values ? "in_progress" : "not_started")
      def lock = { "lock" => "locked", "freeze" => "frozen" }.fetch(lock_level, "none")
      def signed? = signature_status == "signed"
      def sdv = { "not_required" => "not_required", "done" => "done" }.fetch(sdv_status, "pending")
      def label = "#{event_oid}/#{form_oid}"
    end

    FORMS_SQL = <<~SQL.squish
      SELECT fs.form_instance_id, fs.subject_id, fi.event_instance_id, fs.event_oid, fs.repeat_no, fs.form_oid, fi.study_version_id,
             fs.entry_status, fs.has_values, fs.lock_level, fs.signature_status, fs.sdv_status
        FROM form_states fs JOIN form_instances fi ON fi.study_id = fs.study_id AND fi.id = fs.form_instance_id
       WHERE fs.study_id = $1 AND fs.subject_id = ANY($2::bigint[])
         AND ($3::text[] IS NULL OR fs.form_oid = ANY($3::text[])) AND ($4::text[] IS NULL OR fs.event_oid = ANY($4::text[]))
    SQL
    # entry_status: 行ごとに入力完了にするフォーム（log の Visit のフォーム。DS-05 決定 12）の行の状態（ほかは NULL）
    ROWS_SQL = <<~SQL.squish
      SELECT form_instance_id, group_oid, row_no, entry_status FROM item_group_rows
       WHERE study_id = $1 AND form_instance_id = ANY($2::bigint[]) AND removed_at IS NULL ORDER BY form_instance_id, group_oid, row_no
    SQL
    DATA_SQL = <<~SQL.squish
      SELECT d.form_instance_id, d.group_oid, d.row_no, d.item_oid, d.value, d.state
        FROM item_data d JOIN item_group_rows r ON r.study_id = d.study_id AND r.form_instance_id = d.form_instance_id
                                               AND r.group_oid = d.group_oid AND r.row_no = d.row_no AND r.removed_at IS NULL
       WHERE d.study_id = $1 AND d.form_instance_id = ANY($2::bigint[])
    SQL
    QUERIES_SQL = <<~SQL.squish
      SELECT form_instance_id, item_oid, row_no, number FROM queries
       WHERE study_id = $1 AND form_instance_id = ANY($2::bigint[]) AND status IN ('open', 'answered') ORDER BY number
    SQL
    # 起点に使う項目の値（症例ごとに最初の実施・最初の行）
    ANCHOR_SQL = <<~SQL.squish
      SELECT DISTINCT ON (ei.subject_id) ei.subject_id, d.value
        FROM item_data d
        JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
        JOIN item_group_rows r ON r.study_id = d.study_id AND r.form_instance_id = d.form_instance_id
                              AND r.group_oid = d.group_oid AND r.row_no = d.row_no AND r.removed_at IS NULL
       WHERE d.study_id = $1 AND ei.subject_id = ANY($2::bigint[]) AND fi.form_oid = $3 AND d.item_oid = $4
         AND d.state = 'value' AND d.value IS NOT NULL
       ORDER BY ei.subject_id, ei.repeat_no, ei.id, d.row_no
    SQL

    attr_reader :defn

    def initialize(study_id:, defn:, lang: "ja")
      @study_id = study_id
      @defn = defn
      @lang = lang
      @versions = {}
      @codelists = {}
    end

    def study_ai = defn.study["ai"] || {}
    def randomization? = EdcSpec::Randomizations.any?(defn.spec)

    def anchors(subjects)
      keys = Transform.anchor_keys(study_ai, randomization?)
      ids = subjects.map(&:id)
      item_values = keys.reject { _1.start_with?("SYS.") }.to_h do |key|
        form_oid, item_oid = key.split(".", 2)
        [ key, conn.select_rows(ANCHOR_SQL, "AiView::Reader", [ @study_id, array(ids), form_oid, item_oid ]).to_h { [ _1.to_i, _2 ] } ]
      end
      subjects.to_h do |s|
        values = keys.select { _1.start_with?("SYS.") }.to_h { [ _1, s.system_date(_1)&.iso8601 ] }
        item_values.each { |key, by_subject| values[key] = by_subject[s.id] }
        [ s.id, Transform.resolve_anchor(study_ai, randomization?, values) ]
      end
    end

    # フォームの記録（行・値・未解決のクエリ付き）。並びは spec のイベント・回・イベントの中のフォームの順
    def forms(subject_ids:, forms: nil, events: nil)
      return [] if subject_ids.empty?

      base = conn.select_rows(FORMS_SQL, "AiView::Reader",
                              [ @study_id, array(subject_ids), forms && array(forms), events && array(events) ])
      ids = base.map { _1[0].to_i }
      rows = load_rows(ids)
      queries = conn.select_rows(QUERIES_SQL, "AiView::Reader", [ @study_id, array(ids) ]).group_by { _1[0].to_i }
      records = base.map do |fi, subject, ei, event_oid, repeat, form_oid, version, entry, has_values, lock, sig, sdv|
        Record.new(form_instance_id: fi.to_i, subject_id: subject.to_i, event_instance_id: ei.to_i, event_oid:, repeat_no: repeat.to_i,
                   form_oid:, version_id: version.to_i, entry_status: entry, has_values: [ true, "t" ].include?(has_values),
                   lock_level: lock, signature_status: sig, sdv_status: sdv, rows: rows[fi.to_i] || {},
                   open_queries: (queries[fi.to_i] || []).map { |_, item, row, number| { "item" => item, "row" => row.to_i, "query_id" => number } })
      end
      records.sort_by { order_key(_1) }
    end

    # フォーム 1 件の値を AI ビューにする。items を渡すとその項目だけ（data_listing）
    def convert(record, anchor, items: nil)
      version_defn = definition(record.version_id)
      codelists = codelists_of(version_defn)
      values = {}
      groups = {}
      version_defn.items_of(record.form_oid).each do |item|
        next if items && !items.include?(item.oid)

        list = record.rows[item.group_oid] || []
        next if item.retired? && list.none? { _1[:values].key?(item.oid) }

        if item.repeating
          list.each do |r|
            row = (groups[item.group_oid] ||= {})[r[:row_no]] ||= { "row" => r[:row_no], "values" => {} }
                                                                     .merge(r[:entry_status] ? { "status" => r[:entry_status] } : {})
            row["values"][item.oid] = ai_value(item, r[:values][item.oid], codelists, anchor)
          end
          groups[item.group_oid] ||= {}
        else
          values[item.oid] = ai_value(item, list.first&.dig(:values, item.oid), codelists, anchor)
        end
      end
      { "values" => values, "rows" => groups.transform_values(&:values) }
    end

    def ai_value(item, cell, codelists, anchor)
      value = cell && Transform.stored_value(item.spec, cell[:value])
      Transform.to_ai(value, item.spec, codelists, anchor, @lang, cell ? cell[:state] : "value")
    end

    def definition(version_id)
      @versions[version_id] ||= DataCapture::Definition.for_version(StudyVersion.find(version_id))
    end

    private

    def load_rows(ids)
      out = Hash.new { |h, k| h[k] = {} }
      conn.select_rows(ROWS_SQL, "AiView::Reader", [ @study_id, array(ids) ]).each do |fi, group, row_no, status|
        (out[fi.to_i][group] ||= []) << { row_no: row_no.to_i, entry_status: status, values: {} }
      end
      conn.select_rows(DATA_SQL, "AiView::Reader", [ @study_id, array(ids) ]).each do |fi, group, row_no, item, value, state|
        row = (out[fi.to_i][group] || []).find { _1[:row_no] == row_no.to_i } or next
        row[:values][item] = { value:, state: }
      end
      out
    end

    def order_key(record)
      events = defn.events.map { _1["oid"] }
      forms = defn.event_forms(record.event_oid).map(&:first)
      [ record.subject_id, events.index(record.event_oid) || events.size, record.event_oid, record.repeat_no,
        forms.index(record.form_oid) || forms.size, record.form_oid ]
    end

    def codelists_of(version_defn)
      @codelists[version_defn.version_id] ||= (version_defn.spec["codelists"] || []).index_by { _1["oid"] }
    end

    def array(values) = "{#{values.map { |v| v.is_a?(Integer) ? v : %("#{v}") }.join(',')}}"
  end
end
