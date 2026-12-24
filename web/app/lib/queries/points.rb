# frozen_string_literal: true

module Queries
  # MCP の DataPoint（症例・Visit・回・フォーム・項目・行。tools.yaml の $defs）とフォームの記録の対応（DS-07 7.1）。Db::Scope の中で使う。
  #
  #   points = Queries::Points.new(study_id:, defn:)      # defn は試験の今の版（相対日の起点の設定）
  #   point = points.resolve(data_point)                  # => Point か nil（症例・Visit・フォームの記録・項目がない、行の番号が合わない）
  #   points.version(point)                               # 値の版（item_data.version。値がなければ 0。DS-07 決定 7）
  #   points.ai_value(point)                              # 今の値の AI ビュー（form_data_get・data_listing と同じ変換）
  #
  # - 項目のグループは、そのフォームの記録の版の定義で決める（DataPoint にグループはない）。繰り返さないグループの行は 1。
  # - row_state: :present（行がある）・:absent（行がない。繰り返さないグループで値を一度も保存していない）・:removed（削除した行）
  class Points
    include Db::Connection

    Point = Data.define(:subject, :event_instance_id, :form_instance_id, :form_oid, :group, :row, :item, :repeating, :row_state, :record) do
      def ref(version) = { "fi" => form_instance_id, "g" => group, "r" => row, "i" => item, "v" => version }
      def locked? = record&.lock == "locked"
      def present? = row_state == :present
    end

    ROW_SQL = "SELECT removed_at FROM item_group_rows WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4"
    VERSION_SQL = <<~SQL.squish
      SELECT version FROM item_data WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4 AND item_oid = $5
    SQL

    attr_reader :reader

    def initialize(study_id:, defn:)
      @study_id = study_id
      @reader = AiView::Reader.new(study_id:, defn:)
      @subjects = {}
      @records = {}
      @anchors = {}
    end

    def subject(subject_no)
      key = subject_no.to_s
      @subjects.fetch(key) { @subjects[key] = Subject.find_by(study_id: @study_id, subject_no: key) }
    end

    def resolve(point)
      return nil unless point.is_a?(Hash)

      s = subject(point["subject"]) or return nil
      record = records(s).find do |r|
        r.event_oid == point["event"] && r.repeat_no == (point["repeat"] || 1) && r.form_oid == point["form"]
      end
      return nil unless record

      item = reader.definition(record.version_id).items_of(record.form_oid).find { _1.oid == point["item"] } or return nil
      row = point["row"] || 1
      return nil if !item.repeating && row != 1

      Point.new(subject: s, event_instance_id: record.event_instance_id, form_instance_id: record.form_instance_id,
                form_oid: record.form_oid, group: item.group_oid, row:, item: item.oid, repeating: item.repeating,
                row_state: row_state(record.form_instance_id, item.group_oid, row), record:)
    end

    def version(point)
      conn.select_value(VERSION_SQL, "Queries::Points",
                        [ @study_id, point.form_instance_id, point.group, point.row, point.item ]).to_i
    end

    def ai_value(point)
      data = reader.convert(point.record, anchor(point.subject), items: [ point.item ])
      value = if point.repeating
                data.dig("rows", point.group)&.find { _1["row"] == point.row }&.dig("values", point.item)
      else
                data.dig("values", point.item)
      end
      JSON.parse(JSON.generate([ value ])).first # AI に返すときと同じ形（キーは文字列）
    end

    # AI が読んだ値と今の値が同じか（数は 120 と 120.0 を同じとする）
    def same_value?(point, seen) = ai_value(point) == JSON.parse(JSON.generate([ seen ])).first

    private

    def records(subject) = @records[subject.id] ||= reader.forms(subject_ids: [ subject.id ])
    def anchor(subject) = (@anchors[subject.id] ||= reader.anchors([ subject ]).fetch(subject.id)).first

    def row_state(fi, group, row)
      found = conn.select_rows(ROW_SQL, "Queries::Points", [ @study_id, fi, group, row ]).first
      return :absent if found.nil?

      found.first ? :removed : :present
    end
  end
end
