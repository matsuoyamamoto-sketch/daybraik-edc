# frozen_string_literal: true

module Queries
  # クエリの画面の読み取り（DS-07 11 章）。Db::Scope の中で呼ぶ。施設を限った付与の人は、その施設のクエリだけ（query.read）。
  # 番号は Q-<id>（決定 11）、文面は利用者の言語（無ければもう一方。決定 10）、経過日数は最初の発行から（決定 1）。
  #
  #   view = Queries::View.new(ctx, study)
  #   view.list(filters, page:)                       # => { total:, page:, per_page:, rows: [...] }。filters: status・site・origin・form・subject・min_age
  #   view.csv_rows(filters)                          # 一覧の CSV（絞り込みは画面と同じ。上限 LIMIT_CSV 件）
  #   view.threads(ids: [12])                         # やりとりのパネル（クエリごと: 対象・文面・やりとり・今の値・できる操作）
  #   view.threads(target: { form_instance_id:, group:, row:, item: })   # 項目のクエリをすべて（未解決を先に）
  #   view.markers(form_instance_id)                  # フォームの項目ごとの件数（{ "GROUP.行.ITEM" => { open:, answered:, closed: } }）
  #   view.counts                                     # 未回答（query.answer の施設）・確認待ち（query.raise の施設）の件数
  class View
    include Db::Connection

    PER_PAGE = 50
    LIMIT_CSV = 20_000
    STATUSES = %w[open answered closed cancelled].freeze

    BASE_SQL = <<~SQL.squish
      FROM queries q
      JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
      JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
      JOIN event_instances ei ON ei.study_id = q.study_id AND ei.id = q.event_instance_id
      JOIN form_instances fi ON fi.study_id = q.study_id AND fi.id = q.form_instance_id
      WHERE q.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[]))
    SQL
    COLUMNS = <<~SQL.squish
      q.id, q.number, q.origin, q.status, q.close_kind, q.text, q.check_oid, q.check_result_id, q.group_oid, q.row_no, q.item_oid,
      q.raised_at, q.answered_at, q.closed_at, q.answer_count, q.reopen_count, q.raised_by,
      floor(extract(epoch FROM (now() - q.raised_at)) / 86400)::int AS age_days,
      s.id AS subject_id, s.subject_no, ss.site_code, ss.site_id, ss.status AS site_status,
      ei.id AS event_instance_id, ei.event_oid, ei.repeat_no, fi.form_oid, fi.study_version_id, fi.id AS form_instance_id
    SQL

    attr_reader :ctx, :study

    def initialize(ctx, study)
      @ctx = ctx
      @study = study
      @defns = {}
      @users = {}
    end

    def site_ids(permission = "query.read") = Sites::Visibility.site_ids(ctx, study.id, permission)

    # ------------------------------------------------------------ 一覧
    def list(filters, page: 1)
      page = [ page.to_i, 1 ].max
      where, binds = filter_sql(filters)
      total = conn.select_value("SELECT count(*) #{BASE_SQL} #{where}", "Queries::View", binds).to_i
      rows = select("SELECT #{COLUMNS} #{BASE_SQL} #{where} ORDER BY q.raised_at, q.id LIMIT #{PER_PAGE} OFFSET #{(page - 1) * PER_PAGE}", binds)
      { total:, page:, per_page: PER_PAGE, rows: rows.map { row_hash(_1) } }
    end

    def csv_rows(filters)
      where, binds = filter_sql(filters)
      select("SELECT #{COLUMNS} #{BASE_SQL} #{where} ORDER BY q.raised_at, q.id LIMIT #{LIMIT_CSV}", binds).map { row_hash(_1) }
    end

    # ------------------------------------------------------------ やりとりのパネル
    def threads(ids: nil, target: nil)
      binds = [ study.id, site_array ]
      sql = "SELECT #{COLUMNS} #{BASE_SQL}"
      if ids
        ids = Array(ids).map { Integer(_1.to_s, exception: false) }
        return [] if ids.empty? || ids.any?(&:nil?)

        sql += " AND q.id = ANY($3::bigint[])"
        binds << "{#{ids.join(',')}}"
      else
        fi, row = [ target[:form_instance_id], target[:row] ].map { Integer(_1.to_s, exception: false) }
        return [] unless fi && row

        sql += " AND q.form_instance_id = $3 AND q.group_oid = $4 AND q.row_no = $5 AND q.item_oid = $6"
        binds += [ fi, target[:group].to_s, row, target[:item].to_s ]
      end
      rows = select("#{sql} ORDER BY (q.status IN ('open', 'answered')) DESC, q.raised_at, q.id", binds)
      messages = load_messages(rows.map { _1["id"] })
      rows.map { thread_hash(_1, messages[_1["id"]] || []) }
    end

    # ------------------------------------------------------------ フォームの項目の印
    MARKERS_SQL = <<~SQL.squish
      SELECT group_oid, row_no, item_oid, status, count(*) FROM queries
       WHERE study_id = $1 AND form_instance_id = $2 GROUP BY group_oid, row_no, item_oid, status
    SQL

    def markers(form_instance_id)
      return {} unless form_instance_id

      conn.select_rows(MARKERS_SQL, "Queries::View", [ study.id, form_instance_id ]).each_with_object({}) do |(g, n, i, status, count), out|
        bucket = (out["#{g}.#{n}.#{i}"] ||= { open: 0, answered: 0, closed: 0 })
        bucket[status == "cancelled" ? :closed : status.to_sym] += count.to_i
      end
    end

    # ------------------------------------------------------------ ホームの件数（DS-07 9 章の画面の側）
    COUNT_SQL = <<~SQL.squish
      SELECT count(*) FROM queries q JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE q.study_id = $1 AND q.status = $2 AND ($3::bigint[] IS NULL OR ss.site_id = ANY($3::bigint[]))
    SQL

    def counts
      out = {}
      { "open" => "query.answer", "answered" => "query.raise" }.each do |status, permission|
        next unless ::Access::Policy.allowed?(ctx, permission, study: study.id)

        ids = site_ids(permission)
        out[status] = conn.select_value(COUNT_SQL, "Queries::View", [ study.id, status, ids && "{#{ids.join(',')}}" ]).to_i
      end
      out
    end

    private

    def site_array
      ids = site_ids
      ids && "{#{ids.join(',')}}"
    end

    def select(sql, binds) = conn.select_all(sql, "Queries::View", binds).to_a

    def filter_sql(filters)
      binds = [ study.id, site_array ]
      where = []
      statuses = Array(filters[:status]).map(&:to_s) & STATUSES
      if statuses.any?
        binds << "{#{statuses.join(',')}}"
        where << "q.status = ANY($#{binds.size}::text[])"
      end
      origins = Array(filters[:origin]).map(&:to_s) & Query::ORIGINS
      if origins.any?
        binds << "{#{origins.join(',')}}"
        where << "q.origin = ANY($#{binds.size}::text[])"
      end
      { site: "ss.site_code = $%d", form: "fi.form_oid = $%d" }.each do |key, cond|
        next if filters[key].blank?

        binds << filters[key].to_s
        where << format(cond, binds.size)
      end
      if filters[:subject].present?
        binds << "#{ApplicationRecord.sanitize_sql_like(filters[:subject].to_s.strip.upcase)}%"
        where << "s.subject_no LIKE $#{binds.size}"
      end
      if (age = Integer(filters[:min_age].to_s, exception: false)) && age.positive?
        binds << age
        where << "q.raised_at <= now() - make_interval(days => $#{binds.size}::int)"
      end
      [ where.map { " AND #{_1}" }.join, binds ]
    end

    def defn_for(version_id)
      @defns[version_id.to_i] ||= DataCapture::Definition.for_version(StudyVersion.find_by!(study_id: study.id, id: version_id))
    end

    def text(value) = DataCapture::Presenter.text(value)

    def labels(r)
      defn = defn_for(r["study_version_id"])
      event = text(defn.event(r["event_oid"])&.dig("name")) || r["event_oid"]
      event = I18n.t("queries.event_repeat", name: event, n: r["repeat_no"]) if r["repeat_no"].to_i > 1
      item = defn.item(r["form_oid"], r["item_oid"])
      { event:, form: text(defn.form(r["form_oid"])&.dig("name")) || r["form_oid"],
        item: (item && text(item.spec["label"])) || r["item_oid"] }
    end

    def json(value) = value.is_a?(String) ? JSON.parse(value) : value

    def row_hash(r)
      id = r["id"].to_i
      labels(r).merge(
        id:, label: Query.label(id), number: r["number"], subject_id: r["subject_id"].to_i, subject_no: r["subject_no"], site_code: r["site_code"],
        event_oid: r["event_oid"], form_oid: r["form_oid"], group: r["group_oid"], row: r["row_no"].to_i, item_oid: r["item_oid"],
        origin: r["origin"], origin_label: I18n.t("queries.origins.#{r['origin']}"),
        status: r["status"], status_label: status_label(r["status"], r["close_kind"]),
        text: text(json(r["text"])), check: r["check_oid"], age_days: r["age_days"].to_i,
        raised_at: iso(r["raised_at"]), answered_at: iso(r["answered_at"]), closed_at: iso(r["closed_at"]),
        form_url: form_url(r, id)
      )
    end

    def status_label(status, close_kind)
      return I18n.t("queries.close_kinds.#{close_kind}") if status == "closed" && close_kind
      I18n.t("queries.statuses.#{status}")
    end

    def form_url(r, id)
      Rails.application.routes.url_helpers.form_entry_path(study.id, r["subject_id"], r["event_instance_id"], r["form_oid"], query: id)
    end

    def iso(value) = value && Time.zone.parse(value.to_s).iso8601

    MESSAGES_SQL = <<~SQL.squish
      SELECT query_id, kind, close_kind, body, author_id, created_at FROM query_messages
       WHERE study_id = $1 AND query_id = ANY($2::bigint[]) ORDER BY id
    SQL

    def load_messages(ids)
      return {} if ids.empty?

      conn.select_all(MESSAGES_SQL, "Queries::View", [ study.id, "{#{ids.join(',')}}" ]).to_a.group_by { _1["query_id"] }
    end

    def user_name(id)
      return nil unless id

      @users[id.to_i] ||= begin
        u = User.find_by(id:)
        u && Localized.pick(u.name_ja, u.name_en)
      end
    end

    def thread_hash(r, messages)
      query = Query.new(study_id: study.id, id: r["id"], origin: r["origin"], status: r["status"])
      outcome = r["check_result_id"] && conn.select_value("SELECT outcome FROM check_results WHERE study_id = $1 AND id = $2",
                                                          "Queries::View", [ study.id, r["check_result_id"] ])
      actions = Permissions.actions(ctx, query, site_id: r["site_id"].to_i, site_status: r["site_status"], outcome:)
      row_hash(r).merge(
        mcp_id: r["number"], answer_count: r["answer_count"].to_i, reopen_count: r["reopen_count"].to_i,
        deviation: deviation?(r), outcome:,
        value: current_value(r),
        messages: [ { kind: "raise", label: I18n.t("queries.kinds.raise"), body: text(json(r["text"])), author: user_name(r["raised_by"]),
                      system: r["origin"] == "system", at: iso(r["raised_at"]) } ] +
                  messages.map do |m|
                    { kind: m["kind"], label: I18n.t(m["close_kind"] ? "queries.close_kinds.#{m['close_kind']}" : "queries.kinds.#{m['kind']}"),
                      body: m["body"], author: user_name(m["author_id"]), system: m["close_kind"] == "auto", at: iso(m["created_at"]) }
                  end,
        actions:,
        urls: { respond: Rails.application.routes.url_helpers.respond_query_path(study.id, r["id"]) }
      )
    end

    def deviation?(r)
      return false unless r["check_oid"] && r["origin"] == "system"

      defn_for(r["study_version_id"]).spec.fetch("edit_checks", []).find { _1["oid"] == r["check_oid"] }&.dig("deviation") == true
    end

    VALUE_SQL = <<~SQL.squish
      SELECT value, state FROM item_data WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4 AND item_oid = $5
    SQL

    # 今の値（その施設の data.view があるときだけ。選択肢はコードと表示）
    def current_value(r)
      return nil unless ::Access::Policy.allowed?(ctx, "data.view", study: study.id, site: r["site_id"].to_i)

      value, state = conn.select_rows(VALUE_SQL, "Queries::View", [ study.id, r["form_instance_id"], r["group_oid"], r["row_no"], r["item_oid"] ]).first
      return { state: "empty", text: I18n.t("queries.value_empty") } if state.nil?
      return { state:, text: I18n.t("queries.value_not_done") } if state == "not_done"

      defn = defn_for(r["study_version_id"])
      item = defn.item(r["form_oid"], r["item_oid"])
      shown = value.to_s
      if item&.codelist
        decodes = defn.codes(item.codelist).to_h { [ _1["code"], text(_1["decode"]) ] }
        shown = value.to_s.split(",").map { |c| decodes[c] ? "#{c}: #{decodes[c]}" : c }.join(", ")
      end
      unit = item && text(item.spec["unit"])
      { state:, text: [ shown, unit ].compact.join(" ") }
    end
  end
end
