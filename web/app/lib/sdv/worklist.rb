# frozen_string_literal: true

module Sdv
  # SDV の一覧（ユーザーの決定 2026-12-09: 未了・一部・SDV 後に修正のフォーム。修正は前の値 → 今の値を示す）。
  # 行はフォームの記録。見えるのは sdv.record を持つ施設の行だけ。Db::Scope の中で呼ぶ
  #
  #   Sdv::Worklist.new(ctx:, study_id:, filters: { status:, site:, q: }, page:).call
  #   # => { total:, page:, per_page:, rows: [{ form_label:, sdv_status:, required:, done:, modified: [{ label:, previous:, current: }] }] }
  #
  # 絞り込み status: todo（既定。未了・一部・SDV 後に修正）・modified（SDV 後に修正だけ）・done（SDV 済み）・all（SDV の対象のあるフォーム）
  class Worklist
    include Db::Connection
    include RouteHelpers

    PER_PAGE = 100
    STATUSES = %w[todo modified done all].freeze

    # 施設・症例番号・状態で絞ったフォーム。数は DB の sdv_form_counts がまとめて数える（対象のないフォームは返らない）
    COUNTS_SQL = <<~SQL.squish
      FROM sdv_form_counts($1, ARRAY(SELECT ss.id FROM study_sites ss WHERE ss.study_id = $1
                                        AND ($2::bigint[] IS NULL OR ss.site_id = ANY ($2::bigint[])) AND ($3::bigint IS NULL OR ss.id = $3))) c
      WHERE ($4::text IS NULL OR c.subject_no LIKE $4)
    SQL
    ROWS_SQL = <<~SQL.squish
      SELECT fs.form_instance_id, fs.subject_id, fs.subject_no, fs.event_oid, fs.repeat_no, fs.form_oid, fs.entry_status, fs.sdv_status,
             fs.sdv_required, fs.sdv_done, fs.lock_level, fi.study_version_id, fi.event_instance_id, ss.site_code, ss.timezone, s.is_test,
             (SELECT max(v.verified_at) FROM sdv_records v WHERE v.study_id = fs.study_id AND v.form_instance_id = fs.form_instance_id
                 AND v.revoked_at IS NULL) AS last_verified_at
        FROM form_states fs
        JOIN form_instances fi ON fi.study_id = fs.study_id AND fi.id = fs.form_instance_id
        JOIN subjects s ON s.study_id = fs.study_id AND s.id = fs.subject_id
        JOIN study_sites ss ON ss.study_id = fs.study_id AND ss.id = fs.study_site_id
       WHERE fs.study_id = $1 AND fs.form_instance_id = ANY ($2::bigint[])
    SQL
    # 未了・一部は、SDV 後に修正を含む（修正した項目は今の版の記録がない）
    WHERE = { "todo" => "c.done < c.required", "modified" => "c.modified > 0", "done" => "c.done = c.required", "all" => "true" }.freeze
    MODIFIED_SQL = <<~SQL.squish
      SELECT st.form_instance_id, st.item_data_id, st.group_oid, st.row_no, st.item_oid, d.value, d.state, prev.item_version
        FROM sdv_item_status st
        JOIN item_data d ON d.study_id = st.study_id AND d.id = st.item_data_id
        JOIN LATERAL (SELECT v.item_version FROM sdv_records v WHERE v.study_id = st.study_id AND v.item_data_id = st.item_data_id
                         AND v.revoked_at IS NULL AND v.item_version < st.version ORDER BY v.item_version DESC LIMIT 1) prev ON true
       WHERE st.study_id = $1 AND st.form_instance_id = ANY ($2::bigint[]) AND st.required AND st.sdv_record_id IS NULL
       ORDER BY st.form_instance_id, st.group_oid, st.row_no, st.item_oid
    SQL

    def initialize(ctx:, study_id:, filters: {}, page: 1)
      @ctx = ctx
      @study_id = study_id
      @filters = filters
      @status = STATUSES.include?(filters[:status]) ? filters[:status] : "todo"
      @page = [ page.to_i, 1 ].max
      @defns = {}
    end

    def call
      return { total: 0, page: 1, per_page: PER_PAGE, rows: [] } if site_ids&.empty?

      total, counts = page_counts
      found = conn.select_all(ROWS_SQL, "Sdv::Worklist", [ @study_id, "{#{counts.keys.join(',')}}" ]).index_by { _1["form_instance_id"].to_i }
      rows = counts.filter_map { |id, modified| found[id]&.merge("modified" => modified) }
      modified = modified_items(rows)
      { total:, page: @page, per_page: PER_PAGE, rows: rows.map { row(_1, modified[_1["form_instance_id"].to_i] || []) } }
    end

    # 未了・一部・SDV 後に修正のフォームの数（ホームの件数）
    def todo_count
      return 0 if site_ids&.empty?

      count("todo", binds)
    end

    def site_ids = defined?(@site_ids) ? @site_ids : (@site_ids = Sites::Visibility.site_ids(@ctx, @study_id, "sdv.record"))

    private

    def binds(site: nil, q: nil)
      [ @study_id, site_ids && "{#{site_ids.join(',')}}", site.presence&.to_i, q.present? ? "#{Subject.sanitize_sql_like(q.to_s.upcase)}%" : nil ]
    end

    def count(status, values) = conn.select_value("SELECT count(*) #{COUNTS_SQL} AND #{WHERE.fetch(status)}", "Sdv::Worklist", values).to_i

    # [全体の件数, { フォームの記録の ID => SDV 後に修正した項目の数 }]。並びは症例番号・Visit・回・フォーム
    def page_counts
      values = binds(**@filters.slice(:site, :q))
      sql = "SELECT c.form_instance_id, c.modified, count(*) OVER () #{COUNTS_SQL} AND #{WHERE.fetch(@status)} " \
            "ORDER BY c.subject_no, c.event_oid COLLATE \"C\", c.repeat_no, c.form_oid COLLATE \"C\" " \
            "LIMIT #{PER_PAGE} OFFSET #{(@page - 1) * PER_PAGE}"
      list = conn.select_rows(sql, "Sdv::Worklist", values)
      total = list.empty? && @page > 1 ? count(@status, values) : list.dig(0, 2).to_i
      [ total, list.to_h { |id, modified, _| [ id.to_i, modified.to_i ] } ]
    end

    def row(r, modified)
      defn = defn_for(r["study_version_id"])
      { form_instance_id: r["form_instance_id"].to_i, subject_id: r["subject_id"].to_i, subject_no: r["subject_no"], is_test: r["is_test"],
        site_code: r["site_code"], form_label: Signatures::Display.form_label(defn, r["event_oid"], r["repeat_no"], r["form_oid"]),
        entry_status: r["entry_status"], sdv_status: r["modified"].to_i.positive? ? "modified" : r["sdv_status"],
        required: r["sdv_required"].to_i, done: r["sdv_done"].to_i, lock_level: r["lock_level"],
        last_verified_at: Signatures::Display.time(r["last_verified_at"], r["timezone"]), modified:,
        href: url_helpers.form_entry_path(@study_id, r["subject_id"], r["event_instance_id"], r["form_oid"]) }
    end

    # SDV の後に修正された項目: 項目名・SDV した値・今の値
    def modified_items(rows)
      ids = rows.select { _1["modified"].to_i.positive? }.map { _1["form_instance_id"].to_i }
      return {} if ids.empty?

      forms = rows.to_h { [ _1["form_instance_id"].to_i, _1 ] }
      list = conn.select_rows(MODIFIED_SQL, "Sdv::Worklist", [ @study_id, "{#{ids.join(',')}}" ])
      previous = Modified.values(@study_id, list.to_h { [ _1[1].to_i, _1[7].to_i ] })
      list.each_with_object({}) do |(fi_id, item_id, _group, row_no, item_oid, value, state, _), out|
        f = forms[fi_id.to_i]
        defn = defn_for(f["study_version_id"])
        item = defn&.item(f["form_oid"], item_oid)
        prev = previous[item_id.to_i]
        label = DataCapture::Presenter.text(item&.spec&.dig("label")) || item_oid
        (out[fi_id.to_i] ||= []) << { label: item&.repeating ? "#{label} (#{row_no})" : label,
                                      previous: prev && Modified.format(defn, f["form_oid"], item_oid, prev[:value], prev[:state]),
                                      current: Modified.format(defn, f["form_oid"], item_oid, value, state) }
      end
    end

    def defn_for(version_id)
      @defns[version_id.to_i] ||= (v = StudyVersion.find_by(id: version_id)) && DataCapture::Definition.for_version(v)
    end
  end
end
