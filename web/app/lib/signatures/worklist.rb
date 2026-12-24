# frozen_string_literal: true

module Signatures
  # 署名の画面の一覧（ユーザーの決定 2026-12-09: 署名待ち・要再署名の症例の一覧。まとめて署名する対象を選ぶ）。
  # 行は、症例単位の試験では症例、フォーム単位の試験では forms のフォームの記録。見えるのは form.sign を持つ施設の行だけ。
  # Db::Scope の中で呼ぶ
  #
  #   Signatures::Worklist.new(ctx:, study_id:, cfg:, defn:, filters: { status:, site:, q: }, page:).call
  #   # => { total:, page:, per_page:, rows: [{ target_id:, subject_no:, …, state:, ready: }] }
  #
  # 状態（state）: ready（署名できる: 全フォームが入力完了、ロックなし）・resign（要再署名で署名できる）・in_progress（入力完了でない
  # フォームがある）・locked（ロック中）・signed（有効な署名あり）。絞り込み status: pending（既定。signed 以外）・signed・all
  class Worklist
    include Db::Connection
    include RouteHelpers

    PER_PAGE = 100
    STATUSES = %w[pending signed all].freeze

    SUBJECT_SQL = <<~SQL.squish
      SELECT s.id AS target_id, s.id AS subject_id, s.subject_no, s.status AS subject_status, s.is_test, ss.site_code, ss.status AS site_status,
             ss.timezone, NULL::bigint AS event_id, NULL::text AS event_oid, NULL::integer AS repeat_no, NULL::text AS form_oid,
             (SELECT count(*) FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
               WHERE ei.study_id = s.study_id AND ei.subject_id = s.id)::integer AS forms,
             (SELECT count(*) FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
               WHERE ei.study_id = s.study_id AND ei.subject_id = s.id AND fi.entry_status <> 'complete')::integer AS incomplete,
             (SELECT count(*) FROM queries q WHERE q.study_id = s.study_id AND q.subject_id = s.id AND q.status IN ('open', 'answered'))::integer
               AS open_queries,
             (SELECT g.signed_at FROM signatures g WHERE g.study_id = s.study_id AND g.target_type = 'subject' AND g.target_id = s.id
                 AND g.meaning = 'responsibility' AND g.invalidated_at IS NULL) AS signed_at,
             EXISTS (SELECT 1 FROM signatures g WHERE g.study_id = s.study_id AND g.target_type = 'subject' AND g.target_id = s.id
                        AND g.meaning = 'responsibility') AS ever_signed,
             edc_lock_level(s.study_id, s.id, NULL) AS lock_level,
             EXISTS (SELECT 1 FROM data_locks l JOIN form_instances fi ON fi.study_id = l.study_id AND fi.id = l.form_instance_id
                       JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
                      WHERE l.study_id = s.study_id AND l.scope = 'form' AND l.level = 'lock' AND l.released_at IS NULL
                        AND ei.subject_id = s.id) AS form_locked
        FROM subjects s JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE s.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY ($2::bigint[]))
         AND ($3::bigint IS NULL OR ss.id = $3) AND ($4::text IS NULL OR s.subject_no LIKE $4)
    SQL
    FORM_SQL = <<~SQL.squish
      SELECT fi.id AS target_id, s.id AS subject_id, s.subject_no, s.status AS subject_status, s.is_test, ss.site_code,
             ss.status AS site_status, ss.timezone, ei.id AS event_id, ei.event_oid, ei.repeat_no, fi.form_oid,
             1 AS forms, CASE WHEN fi.entry_status = 'complete' THEN 0 ELSE 1 END AS incomplete,
             (SELECT count(*) FROM queries q WHERE q.study_id = fi.study_id AND q.form_instance_id = fi.id AND q.status IN ('open', 'answered'))::integer
               AS open_queries,
             (SELECT g.signed_at FROM signatures g WHERE g.study_id = fi.study_id AND g.target_type = 'form_instance' AND g.target_id = fi.id
                 AND g.meaning = 'responsibility' AND g.invalidated_at IS NULL) AS signed_at,
             EXISTS (SELECT 1 FROM signatures g WHERE g.study_id = fi.study_id AND g.target_type = 'form_instance' AND g.target_id = fi.id
                        AND g.meaning = 'responsibility') AS ever_signed,
             edc_lock_level(fi.study_id, s.id, fi.id) AS lock_level, false AS form_locked
        FROM form_instances fi
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
        JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE fi.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY ($2::bigint[]))
         AND ($3::bigint IS NULL OR ss.id = $3) AND ($4::text IS NULL OR s.subject_no LIKE $4) AND fi.form_oid = ANY ($5::text[])
    SQL

    def initialize(ctx:, study_id:, cfg:, defn:, filters: {}, page: 1)
      @ctx = ctx
      @study_id = study_id
      @cfg = cfg
      @defn = defn
      @filters = filters
      @status = STATUSES.include?(filters[:status]) ? filters[:status] : "pending"
      @page = [ page.to_i, 1 ].max
    end

    def call
      return { total: 0, page: 1, per_page: PER_PAGE, rows: [] } if site_ids&.empty?

      where = { "pending" => "signed_at IS NULL", "signed" => "signed_at IS NOT NULL", "all" => "true" }.fetch(@status)
      base = "SELECT * FROM (#{@cfg.subject_level? ? SUBJECT_SQL : FORM_SQL}) x WHERE #{where}"
      binds = [ @study_id, site_ids && "{#{site_ids.join(',')}}", @filters[:site].presence&.to_i,
                @filters[:q].present? ? "#{Subject.sanitize_sql_like(@filters[:q].to_s.upcase)}%" : nil ]
      binds << "{#{@cfg.forms.join(',')}}" if @cfg.form_level?
      total = conn.select_value("SELECT count(*) FROM (#{base}) c", "Signatures::Worklist", binds).to_i
      rows = conn.select_all("#{base} ORDER BY subject_no, event_oid COLLATE \"C\", repeat_no, form_oid COLLATE \"C\" " \
                             "LIMIT #{PER_PAGE} OFFSET #{(@page - 1) * PER_PAGE}", "Signatures::Worklist", binds).to_a
      { total:, page: @page, per_page: PER_PAGE, rows: rows.map { row(_1) } }
    end

    # 署名できる（全フォームが入力完了・ロックなし・有効な署名なし）行の数（ホームの件数）
    def ready_count
      return 0 if site_ids&.empty?

      sql = "SELECT count(*) FROM (#{@cfg.subject_level? ? SUBJECT_SQL : FORM_SQL}) x WHERE signed_at IS NULL AND forms > 0 AND incomplete = 0 "             "AND lock_level IS DISTINCT FROM 'lock' AND NOT form_locked"
      binds = [ @study_id, site_ids && "{#{site_ids.join(',')}}", nil, nil ]
      binds << "{#{@cfg.forms.join(',')}}" if @cfg.form_level?
      conn.select_value(sql, "Signatures::Worklist", binds).to_i
    end

    # form.sign を持つ施設（nil は全施設）
    def site_ids = defined?(@site_ids) ? @site_ids : (@site_ids = Sites::Visibility.site_ids(@ctx, @study_id, "form.sign"))

    private

    def row(r)
      locked = r["lock_level"] == "lock" || r["form_locked"] == true
      state = if r["signed_at"] then "signed"
      elsif locked then "locked"
      elsif r["forms"].to_i.zero? || r["incomplete"].to_i.positive? then "in_progress"
      elsif r["ever_signed"] then "resign"
      else "ready"
      end
      ready = %w[ready resign].include?(state) && Queries::Permissions::ENTRY_SITE_STATUSES.include?(r["site_status"])
      { target_id: r["target_id"].to_i, subject_id: r["subject_id"].to_i, subject_no: r["subject_no"], subject_status: r["subject_status"],
        is_test: r["is_test"], site_code: r["site_code"], forms: r["forms"].to_i, incomplete: r["incomplete"].to_i,
        open_queries: r["open_queries"].to_i, lock_level: r["lock_level"], state:, ready:,
        signed_at: Display.time(r["signed_at"], r["timezone"]),
        form_label: r["form_oid"] && Display.form_label(@defn, r["event_oid"], r["repeat_no"], r["form_oid"]),
        href: r["form_oid"] ? url_helpers.form_entry_path(@study_id, r["subject_id"], r["event_id"], r["form_oid"]) :
                              url_helpers.subject_path(@study_id, r["subject_id"]) }
    end
  end
end
