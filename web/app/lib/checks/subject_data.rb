# frozen_string_literal: true

module Checks
  # 1 症例分のデータ（DS-06 3 章の Context）。Visit の実施・フォームの記録・行・値を少ない問い合わせで読み、
  # 参照を評価単位の文脈で値に解決する（4.2）。Db::Scope の中で作る
  #
  #   data = Checks::SubjectData.load(study_id:, subject:)
  #   data.forms_of("VS")                       … その症例の VS の記録（Visit の実施の順）
  #   data.resolve("VS.WEIGHT@SCR", defn, form:) … 評価中のフォームの記録 form の文脈での値（型は 4.3）
  #
  # 値の型は評価に使う版（defn）の定義で決める。削除した行は行の一覧にも集計にも入れない。show_if で非表示の項目の値は、
  # そのフォームの記録の版の定義で表示条件を評価して不明（nil）にする。未実施は不明（決定 7）
  class SubjectData
    include Db::Connection

    EVENTS_SQL = "SELECT id, event_oid, repeat_no FROM event_instances WHERE study_id = $1 AND subject_id = $2 ORDER BY id"
    FORMS_SQL = <<~SQL.squish
      SELECT fi.id, fi.event_instance_id, fi.form_oid, fi.study_version_id, fi.entry_status
        FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE fi.study_id = $1 AND ei.subject_id = $2 ORDER BY ei.id, fi.id
    SQL
    ROWS_SQL = <<~SQL.squish
      SELECT r.form_instance_id, r.group_oid, r.row_no, r.removed_at IS NOT NULL, r.entry_status
        FROM item_group_rows r
        JOIN form_instances fi ON fi.study_id = r.study_id AND fi.id = r.form_instance_id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE r.study_id = $1 AND ei.subject_id = $2 ORDER BY r.form_instance_id, r.group_oid, r.row_no
    SQL
    DATA_SQL = <<~SQL.squish
      SELECT d.form_instance_id, d.group_oid, d.row_no, d.item_oid, d.value, d.state
        FROM item_data d
        JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE d.study_id = $1 AND ei.subject_id = $2
    SQL

    Event = Data.define(:id, :oid, :repeat_no)
    # row_statuses … 行ごとに入力完了にするフォーム（DS-05 決定 12）の行の状態 { [グループ, 行番号] => "in_progress" | "complete" }
    Form = Data.define(:id, :event, :form_oid, :version_id, :entry_status, :row_statuses) do
      def complete? = entry_status == "complete"

      # 評価単位の対象（チェックの対象の行）が入力完了か。行ごとに入力完了にするフォームは行の状態（DB の edc_query_target と同じ）
      def complete_at?(group_oid, row_no) = (row_statuses[[ group_oid, row_no ]] || entry_status) == "complete"
    end

    attr_reader :subject, :events, :forms

    def self.load(study_id:, subject:) = new(study_id, subject).tap(&:load!)

    def initialize(study_id, subject)
      @study_id = study_id
      @subject = subject
      @resolved = {}
      @hidden = {}
    end

    def load!
      args = [ @study_id, @subject.id ]
      @events = conn.select_rows(EVENTS_SQL, "Checks", args).to_h { |id, oid, n| [ id.to_i, Event.new(id: id.to_i, oid:, repeat_no: n.to_i) ] }
      @rows = Hash.new { |h, k| h[k] = Hash.new { |hh, kk| hh[kk] = [] } }
      statuses = Hash.new { |h, k| h[k] = {} }
      conn.select_rows(ROWS_SQL, "Checks", args).each do |fi, g, n, removed, status|
        @rows[fi.to_i][g] << [ n.to_i, removed ]
        statuses[fi.to_i][[ g, n.to_i ]] = status if status
      end
      @forms = conn.select_rows(FORMS_SQL, "Checks", args).map do |id, ei, form_oid, version_id, status|
        Form.new(id: id.to_i, event: @events.fetch(ei.to_i), form_oid:, version_id: version_id.to_i, entry_status: status,
                 row_statuses: statuses.fetch(id.to_i, {}).freeze)
      end
      @cells = Hash.new { |h, k| h[k] = {} }
      conn.select_rows(DATA_SQL, "Checks", args).each { |fi, g, n, item, value, state| @cells[fi.to_i][[ g, n.to_i, item ]] = { value:, state: } }
      self
    end

    def forms_of(form_oid) = @forms.select { _1.form_oid == form_oid }
    def form(id) = @forms.find { _1.id == id }

    # 削除していない行の番号（繰り返しでないグループは行 1）
    def live_rows(form, group_oid, repeating)
      return [ 1 ] unless repeating

      @rows[form.id][group_oid].reject(&:last).map(&:first)
    end

    def removed_rows(form, group_oid) = @rows[form.id][group_oid].select(&:last).map(&:first)

    def cell(form, group_oid, row_no, item_oid) = @cells[form.id][[ group_oid, row_no, item_oid ]]

    # 参照 1 つの値（4.2）。form は評価中のフォームの記録
    def resolve(ref, defn, form:)
      @resolved[[ ref, defn.version_id, form.id ]] ||= [ resolve!(ref, defn, form) ]
      @resolved[[ ref, defn.version_id, form.id ]].first
    end

    # 表示条件で非表示のセルか（フォームの記録の版の定義で評価する）
    def hidden?(form, group_oid, row_no, item_oid)
      hidden_cells(form).include?(DataCapture::Logic.cell_key(group_oid, row_no, item_oid))
    end

    private

    def resolve!(ref, defn, form)
      return system_value(ref) if ref.start_with?("SYS.")

      base, ev = ref.split("@", 2)
      f, i = base.split(".", 2)
      item = defn.item(f, i) or return nil
      source = source_form(defn, f, ev, form)
      return (item.repeating ? [] : nil) unless source

      values = live_rows(source, item.group_oid, item.repeating).map do |n|
        next nil if hidden?(source, item.group_oid, n, item.oid)

        DataCapture::Logic.typed(item, defn, cell(source, item.group_oid, n, item.oid))
      end
      item.repeating ? values : values.first
    end

    # 参照するフォームの記録（4.2 の表）
    def source_form(defn, form_oid, event_oid, current)
      if event_oid
        form_at(event_oid, form_oid)
      elsif form_oid == current.form_oid
        current
      elsif defn.event_forms(current.event.oid).any? { |f, _| f == form_oid }
        @forms.find { _1.event.id == current.event.id && _1.form_oid == form_oid } # 同じ Visit の実施（同じ回）
      else
        using = defn.events_using(form_oid)
        return nil unless using.size == 1 && using.first["repeating"] != true

        form_at(using.first["oid"], form_oid)
      end
    end

    # イベントの 1 回目のフォームの記録
    def form_at(event_oid, form_oid) = @forms.find { _1.event.oid == event_oid && _1.event.repeat_no == 1 && _1.form_oid == form_oid }

    def system_value(ref) = @subject.system_date(ref)&.iso8601

    def hidden_cells(form)
      @hidden[form.id] ||= begin
        defn = DataCapture::Definition.for_version(version(form.version_id))
        if defn.form(form.form_oid) && defn.items_of(form.form_oid).any?(&:show_if)
          context = DataCapture::Logic.external_refs(defn, form.form_oid).to_h { [ _1, resolve_plain(_1, defn, form) ] }
          DataCapture::Logic.evaluate(defn:, form_oid: form.form_oid, rows: logic_rows(defn, form), context:).hidden
        else
          Set.new
        end
      end
    end

    # 表示条件の文脈の値（ほかのフォームの値。そのフォームの表示条件は見ない。画面の FormState と同じ）
    def resolve_plain(ref, defn, form)
      return system_value(ref) if ref.start_with?("SYS.")

      base, ev = ref.split("@", 2)
      f, i = base.split(".", 2)
      item = defn.item(f, i) or return nil
      source = source_form(defn, f, ev, form)
      return (item.repeating ? [] : nil) unless source

      values = live_rows(source, item.group_oid, item.repeating).map { DataCapture::Logic.typed(item, defn, cell(source, item.group_oid, _1, item.oid)) }
      item.repeating ? values : values.first
    end

    def logic_rows(defn, form)
      groups = defn.form(form.form_oid)["item_groups"]
      groups.to_h do |g|
        repeating = g["repeating"] == true
        rows = live_rows(form, g["oid"], repeating).map do |n|
          values = @cells[form.id].select { |(gg, nn, _), _| gg == g["oid"] && nn == n }.to_h { |(_, _, item), c| [ item, c ] }
          { row_no: n, values: }
        end
        [ g["oid"], rows ]
      end
    end

    def version(id) = (@versions ||= {})[id] ||= StudyVersion.find(id)
  end
end
