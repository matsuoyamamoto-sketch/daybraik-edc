# frozen_string_literal: true

module DataCapture
  # フォーム 1 つの読み込み（Db::Scope の中で呼ぶ）: 症例・Visit の実施・フォームの記録（まだなければ nil）・定義の版・保存済みの行と値、
  # 表示条件と自動計算が参照するほかのフォームの値（DS-06 4.2 の解決）。画面の描画・再評価・保存で同じものを使う
  #
  #   state = DataCapture::FormState.load(study_id:, event_instance_id:, form_oid:)
  #   state.rows      … { "GROUP" => [{ row_no:, removed:, remove_reason:, entry_status:, completed_at:, completed_by:, ever_completed:,
  #                                     values: { "ITEM" => { value:, state:, source:, version:, updated_at: } } }] }
  #                     entry_status は行ごとに入力完了にするフォーム（row_level?）の繰り返しの行だけ（ほかは nil。DS-05 決定 12）
  #                     ever_completed は行を一度でも入力完了にしたか（first_completed_at。取り消しても残る）
  #   state.reason_required?(row) … その行の保存済みの値を変える・行を削除するのに理由が要るか（DS-05 決定 13）
  #   state.context   … Logic に渡す別のフォームの値と SYS.*
  class FormState
    include Db::Connection

    ROWS_SQL = <<~SQL.squish
      SELECT r.group_oid, r.row_no, r.removed_at, r.remove_reason, r.entry_status, r.completed_at, u.name_ja, u.name_en,
             r.first_completed_at IS NOT NULL
        FROM item_group_rows r LEFT JOIN users u ON u.id = r.completed_by
       WHERE r.study_id = $1 AND r.form_instance_id = $2 ORDER BY r.group_oid, r.row_no
    SQL
    DATA_SQL = <<~SQL.squish
      SELECT group_oid, row_no, item_oid, value, state, source, version, updated_at FROM item_data
       WHERE study_id = $1 AND form_instance_id = $2
    SQL
    # 症例のほかのフォームの値（削除した行を除く）。参照されるフォームだけ
    OTHER_SQL = <<~SQL.squish
      SELECT ei.id AS event_instance_id, ei.event_oid, ei.repeat_no, fi.form_oid, d.group_oid, d.row_no, d.item_oid, d.value, d.state
        FROM item_data d
        JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
        JOIN item_group_rows r ON r.study_id = d.study_id AND r.form_instance_id = d.form_instance_id
                              AND r.group_oid = d.group_oid AND r.row_no = d.row_no
       WHERE d.study_id = $1 AND ei.subject_id = $2 AND fi.form_oid = ANY($3::text[]) AND r.removed_at IS NULL
       ORDER BY d.row_no
    SQL

    attr_reader :subject, :event, :form_instance, :defn, :form_oid, :rows

    def self.load(study_id:, event_instance_id:, form_oid:)
      event = EventInstance.find_by(study_id:, id: event_instance_id) or return nil
      subject = Subject.includes(:study_site, :registered_study_site).find_by(study_id:, id: event.subject_id) or return nil
      form_instance = FormInstance.find_by(study_id:, event_instance_id: event.id, form_oid:)
      version = form_instance ? StudyVersion.find(form_instance.study_version_id) : Definition.current_version(study_id)
      return nil unless version

      defn = Definition.for_version(version)
      return nil unless defn.form(form_oid) && defn.event_forms(event.event_oid).any? { |f, _| f == form_oid }

      new(subject:, event:, form_instance:, defn:, form_oid:)
    end

    def initialize(subject:, event:, form_instance:, defn:, form_oid:)
      @subject = subject
      @event = event
      @form_instance = form_instance
      @defn = defn
      @form_oid = form_oid
      @rows = form_instance ? load_rows : {}
    end

    def study_id = subject.study_id
    def row_level? = defn.row_level?(event.event_oid, form_oid)
    def form = defn.form(form_oid)

    # 保存済みの値（行 1 つ）: cell(group, row_no, item)
    def cell(group, row_no, item) = row(group, row_no)&.dig(:values, item)
    def row(group, row_no) = (rows[group] || []).find { _1[:row_no] == row_no }

    # その行の保存済みの値を変える・行を削除するのに理由が要るか（DS-05 決定 13。DB の edc_change_reason_required と同じ）:
    # 行ごとに入力完了にするフォームの繰り返しの行はその行を、ほかの行はフォームを、一度でも入力完了にしたか。新しい行は要らない
    def reason_required?(row)
      return false if row.nil? || row[:new]
      return row[:ever_completed] == true if row[:entry_status]

      form_instance&.first_completed_at.present? || false
    end

    # 表示条件の評価に使う行（削除した行を除く）。overrides は画面の入力（未保存）で置き換える
    def live_rows(overrides = nil)
      (overrides || rows).transform_values { |list| list.reject { _1[:removed] } }
    end

    # 表示条件・自動計算が参照する、ほかのフォームの値と SYS.*（DS-06 4.2）
    def context
      @context ||= build_context
    end

    private

    def load_rows
      out = Hash.new { |h, k| h[k] = [] }
      conn.select_rows(ROWS_SQL, "DataCapture", [ study_id, form_instance.id ]).each do |g, n, removed_at, reason, status, done_at, ja, en, ever|
        by = ja && Localized.pick(ja, en)
        out[g] << { row_no: n.to_i, removed: !removed_at.nil?, remove_reason: reason, entry_status: status,
                    completed_at: done_at && Time.zone.parse(done_at.to_s), completed_by: by,
                    ever_completed: ActiveModel::Type::Boolean.new.cast(ever), values: {} }
      end
      conn.select_rows(DATA_SQL, "DataCapture", [ study_id, form_instance.id ]).each do |g, n, item, value, st, source, version, updated_at|
        r = out[g].find { _1[:row_no] == n.to_i } or next
        r[:values][item] = { value:, state: st, source:, version: version.to_i, updated_at: }
      end
      out.default_proc = nil
      out
    end

    def build_context
      refs = Logic.external_refs(defn, form_oid)
      ctx = {}
      refs.select { _1.start_with?("SYS.") }.each { |r| ctx[r] = subject.system_date(r)&.iso8601 }
      item_refs = refs.reject { _1.start_with?("SYS.") }
      return ctx if item_refs.empty?

      forms = item_refs.map { _1.split("@").first.split(".").first }.uniq
      found = conn.select_rows(OTHER_SQL, "DataCapture", [ study_id, subject.id, "{#{forms.join(',')}}" ])
      item_refs.each { |r| ctx[r] = resolve(r, found) }
      ctx
    end

    # 参照 1 つの値。繰り返しグループの項目は全行のリスト
    def resolve(ref, found)
      base, event_oid = ref.split("@", 2)
      f, i = base.split(".", 2)
      item = defn.item(f, i) or return nil
      rows = if event_oid
               found.select { _1[1] == event_oid && _1[2].to_i == 1 && _1[3] == f }
      elsif defn.event_forms(event.event_oid).any? { |ef, _| ef == f }
               found.select { _1[0].to_i == event.id && _1[3] == f } # 同じ Visit の実施（同じ回）
      else
               using = defn.events_using(f)
               return nil unless using.size == 1 && using.first["repeating"] != true

               found.select { _1[1] == using.first["oid"] && _1[2].to_i == 1 && _1[3] == f }
      end
      values = rows.select { _1[6] == i && _1[4] == item.group_oid }
                   .map { Logic.typed(item, defn, { value: _1[7], state: _1[8] }) }
      item.repeating ? values : values.first
    end
  end
end
