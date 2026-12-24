# frozen_string_literal: true

module Mcp
  module Tools
    # 1 フォームの項目の症例横断の一覧（DS-05 14 章、DS-06 4 章、DS-08 8 章）。値は form_data_get と同じ規則で変換する。
    # 繰り返しグループの項目は行ごとに 1 件（row = 行番号）。where（EC-DSL）はサーバの評価エンジンで行を絞る（判定の記録は作らない）。
    # 施設・症例・イベントのどれかの指定が要る（filter_required）。同意撤回でデータを使わない症例（exclude）は返さない。
    #
    # where で参照できるのは、このフォームの、値をそのまま AI に返す項目（ai_exposure の実効値が pass）のうち数値・選択肢・時刻だけ。
    # 日付（相対日にする）・自由記載（伏せ字・秘匿）・伏せる項目・ほかのフォーム・SYS.* を条件に使えると、返さない値や実日付を
    # 条件の当てはめを繰り返して探れるため（2026-12-08 に本書で決めた。DS-08 18 章）
    module DataListing
      FILTER_KEYS = %w[site subjects events].freeze
      WHERE_TYPES = %w[integer float single_choice multi_choice time].freeze

      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        conditions = args.slice("form", "items", "site", "subjects", "events", "where").merge("study" => call.study.oid)
        pager = Pager.new(args, conditions:, default_size: 20)
        items, total = Tools.read(call) do
          version = DataCapture::Definition.current_version(study_id)
          defn = version && DataCapture::Definition.for_version(version)
          raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.form_not_found", form: args["form"])) unless defn&.form(args["form"])

          selected = selected_items(defn, args)
          group = listing_group(selected)
          node = where_node(defn, args["form"], args["where"])
          reader = AiView::Reader.new(study_id:, defn:)
          subjects = subjects(call, args)
          anchors = reader.anchors(subjects)
          by_id = subjects.index_by(&:id)
          records = reader.forms(subject_ids: subjects.map(&:id), forms: [ args["form"] ], events: args["events"])
          rows = records.flat_map { |r| entries(reader, r, selected.map(&:oid), group, node, anchors.fetch(r.subject_id), by_id) }
          [ rows[pager.offset, pager.size] || [], rows.size ]
        end
        returned = items.map { _1.delete(:subject_id) }.uniq
        ReadLog.record!(call, filters: conditions.compact, subject_ids: returned,
                              forms: items.map { "#{_1['event']}/#{args['form']}" }, count: true)
        [ { "total" => total, "next_cursor" => pager.next_cursor(total), "items" => items },
          I18n.t("mcp.tools.data_listing", study: call.study.oid, form: args["form"], total:, count: items.size) ]
      end

      # 指定の項目（なければ使用中の全項目）。フォームにない項目は INVALID_INPUT
      def selected_items(defn, args)
        all = defn.items_of(args["form"])
        return all.reject(&:retired?) unless args["items"]

        unknown = args["items"] - all.map(&:oid)
        if unknown.any?
          raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.items_not_in_form", form: args["form"], items: unknown.join(", ")))
        end

        all.select { args["items"].include?(_1.oid) }
      end

      # 行に展開する繰り返しグループ（なければ nil）。2 つ以上の繰り返しグループの項目は同時に一覧にできない
      def listing_group(selected)
        groups = selected.select(&:repeating).map(&:group_oid).uniq
        raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.listing_groups", groups: groups.join(", "))) if groups.size > 1

        groups.first
      end

      # where の構文木。参照できる項目は上のとおり（それ以外・構文の誤りは INVALID_INPUT）
      def where_node(defn, form_oid, src)
        return nil if src.blank?

        node, refs = DataCapture::Logic.parse(src)
        raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.where_syntax")) unless node

        bad = refs.reject do |ref|
          f, i = ref.split(".", 2)
          item = !ref.include?("@") && f == form_oid && defn.item(f, i)
          item && WHERE_TYPES.include?(item.data_type) && AiView::Transform.exposure_of(item.spec) == "pass"
        end
        raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.where_refs", refs: bad.uniq.join(", "))) if bad.any?

        node
      end

      # 絞り込みの症例（施設を限った付与ではその施設だけ。exclude の症例は除く）
      def subjects(call, args)
        rel = Tools.visible_subjects(call, "data.read_ai").where("withdrawal_data_use IS DISTINCT FROM 'exclude'")
        rel = rel.where(study_site_id: StudySite.where(study_id: call.study.id, site_code: args["site"]).select(:id)) if args["site"]
        rel = rel.where(subject_no: args["subjects"]) if args["subjects"]
        rel.includes(:study_site).order(:subject_no).to_a
      end

      # フォームの記録 1 件の行（繰り返しグループなら削除していない行ごと）。where が真の行だけ
      def entries(reader, record, item_oids, group, node, anchor_basis, by_id)
        anchor, basis = anchor_basis
        version_defn = reader.definition(record.version_id)
        data = node && eval_data(version_defn, record)
        converted = reader.convert(record, anchor, items: item_oids)
        group_rows = group ? (record.rows[group] || []) : [ nil ]
        group_rows.each_with_index.filter_map do |row, index|
          next if node && !match?(node, data, group, index)

          values = converted["values"].dup
          values.merge!(converted["rows"].fetch(group, []).find { _1["row"] == row[:row_no] }&.fetch("values") || {}) if row
          entry = { "subject" => by_id.fetch(record.subject_id).subject_no, "day_basis" => basis, "event" => record.event_oid,
                    "repeat" => record.repeat_no }
          entry["row"] = row[:row_no] if row
          entry.merge({ "values" => values, subject_id: record.subject_id })
        end
      end

      # EC-DSL の値（DS-06 4.3）。繰り返しグループの項目は削除していない行の値のリスト
      def eval_data(defn, record)
        data = { Ecdsl::CTX_GROUPS => defn.ecdsl_groups }
        defn.items_of(record.form_oid).each do |item|
          rows = record.rows[item.group_oid] || []
          values = rows.map { DataCapture::Logic.typed(item, defn, _1[:values][item.oid]) }
          data[item.key] = item.repeating ? values : values.first
        end
        data
      end

      def match?(node, data, group, index)
        scope = group ? data.merge(Ecdsl::CTX_ROW => index + 1, Ecdsl::CTX_TARGET_GROUP => group) : data
        Ecdsl.truthy?(Ecdsl.evaluate(node, scope))
      rescue Ecdsl::DslError
        false
      end
    end
  end
end
