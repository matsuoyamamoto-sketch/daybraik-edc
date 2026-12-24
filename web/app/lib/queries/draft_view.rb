# frozen_string_literal: true

module Queries
  # AI の下書きの承認の画面の読み取り（DS-07 7.2・11 章）。Db::Scope の中で呼ぶ。番号は D-<id>（クエリの Q-<id> と同じ考え）。
  # 下書きは試験の権限（query.approve_draft）で見るが、今の値はその施設の data.view があるときだけ出す（Queries::View と同じ）。
  #
  #   view = Queries::DraftView.new(ctx, study)
  #   view.list(status: "pending", page: 1)   # => { total:, page:, per_page:, rows: [...] }
  #   view.detail(id)                         # 文面（日本語・英語）・判断理由・根拠（AI が読んだ値・今の値・変わったか）・対象の今の値
  #   view.pending_summary                    # ホームの件数（承認待ちの件数と最も古い日数）
  class DraftView < View
    include RouteHelpers

    DRAFT_BASE_SQL = <<~SQL.squish
      FROM query_drafts d
      JOIN subjects s ON s.study_id = d.study_id AND s.id = d.subject_id
      JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
      JOIN event_instances ei ON ei.study_id = d.study_id AND ei.id = d.event_instance_id
      JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
      LEFT JOIN item_group_rows igr ON igr.study_id = d.study_id AND igr.form_instance_id = d.form_instance_id
                                   AND igr.group_oid = d.group_oid AND igr.row_no = d.row_no
      LEFT JOIN queries q ON q.study_id = d.study_id AND q.approved_draft_id = d.id
      WHERE d.study_id = $1 AND ($2::text[] IS NULL OR d.status = ANY($2::text[]))
    SQL
    DRAFT_COLUMNS = <<~SQL.squish
      d.id, d.number, d.status, d.text, d.reason, d.evidence, d.evidence_versions, d.related_check, d.priority, d.created_by,
      d.decided_by, d.reject_reason, d.expire_reason, d.mcp_plan_id, d.group_oid, d.row_no, d.item_oid, d.created_at, d.decided_at,
      floor(extract(epoch FROM (now() - d.created_at)) / 86400)::int AS age_days,
      s.id AS subject_id, s.subject_no, ss.site_code, ss.site_id, ss.status AS site_status,
      ei.id AS event_instance_id, ei.event_oid, ei.repeat_no, fi.form_oid, fi.study_version_id, fi.id AS form_instance_id,
      coalesce(igr.entry_status, fi.entry_status) AS entry_status, igr.entry_status IS NOT NULL AS entry_status_by_row,
      q.id AS query_id
    SQL
    EVIDENCE_SQL = <<~SQL.squish
      SELECT fi.id, fi.form_oid, fi.study_version_id, ei.event_oid, ei.repeat_no, ss.site_id, s.subject_no
        FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
        JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE fi.study_id = $1 AND fi.id = ANY($2::bigint[])
    SQL
    PRIORITY_ORDER = "CASE d.priority WHEN 'high' THEN 0 WHEN 'normal' THEN 1 ELSE 2 END"

    def list(status:, page: 1)
      page = [ page.to_i, 1 ].max
      statuses = status.to_s == "all" ? nil : "{#{(status.to_s.split(',') & QueryDraft::STATUSES).presence&.join(',') || 'pending'}}"
      binds = [ study.id, statuses ]
      total = conn.select_value("SELECT count(*) #{DRAFT_BASE_SQL}", "Queries::DraftView", binds).to_i
      rows = select("SELECT #{DRAFT_COLUMNS} #{DRAFT_BASE_SQL} ORDER BY #{PRIORITY_ORDER}, d.created_at, d.id " \
                    "LIMIT #{PER_PAGE} OFFSET #{(page - 1) * PER_PAGE}", binds)
      { total:, page:, per_page: PER_PAGE, rows: rows.map { draft_row(_1) } }
    end

    def detail(id)
      id = Integer(id.to_s, exception: false) or return nil
      r = select("SELECT #{DRAFT_COLUMNS} #{DRAFT_BASE_SQL} AND d.id = $3", [ study.id, nil, id ]).first or return nil
      text = json(r["text"])
      draft_row(r).merge(
        mcp_id: r["number"], mcp_plan_id: r["mcp_plan_id"], reason: r["reason"], text_ja: text["ja"], text_en: text["en"],
        value: current_value(r), evidence: evidence(json(r["evidence"]), json(r["evidence_versions"])),
        decided_by: user_name(r["decided_by"]), decided_at: iso(r["decided_at"]),
        actions: r["status"] == "pending" && ::Access::Policy.allowed?(ctx, "query.approve_draft", study: study.id) ? %w[approve reject] : [],
        urls: { approve: url_helpers.approve_query_draft_path(study.id, r["id"]), reject: url_helpers.reject_query_draft_path(study.id, r["id"]) }
      )
    end

    def pending_summary
      conn.select_rows("SELECT count(*), max(floor(extract(epoch FROM (now() - created_at)) / 86400))::int FROM query_drafts " \
                       "WHERE study_id = $1 AND status = 'pending'", "Queries::DraftView", [ study.id ]).first
          .then { |count, oldest| { count: count.to_i, oldest_days: oldest&.to_i } }
    end

    private

    def draft_row(r)
      id = r["id"].to_i
      text = json(r["text"])
      labels(r).merge(
        id:, label: QueryDraft.label(id), number: r["number"], subject_id: r["subject_id"].to_i, subject_no: r["subject_no"], site_code: r["site_code"],
        event_oid: r["event_oid"], form_oid: r["form_oid"],
        row: r["row_no"].to_i, item_oid: r["item_oid"], priority: r["priority"], priority_label: I18n.t("queries.drafts.priorities.#{r['priority']}"),
        status: r["status"], status_label: I18n.t("queries.drafts.statuses.#{r['status']}"),
        text: text(text), check: r["related_check"], age_days: r["age_days"].to_i, created_by: user_name(r["created_by"]),
        created_at: iso(r["created_at"]), reject_reason: r["reject_reason"],
        expire_reason: r["expire_reason"] && I18n.t("queries.drafts.expire_reasons.#{r['expire_reason']}"),
        query_label: r["query_id"] && Query.label(r["query_id"]),
        form_url: url_helpers.form_entry_path(study.id, r["subject_id"], r["event_instance_id"], r["form_oid"], **(r["query_id"] ? { query: r["query_id"] } : {}))
      ).merge(entry_status(r))
    end

    # 対象の今の入力の状態（DM は一時保存のデータにも下書きを作るため、承認の画面で分かるようにする。2026-12-15 のユーザーの要望）。
    # 行ごとに入力完了にするフォーム（DS-05 決定 12）は対象の行の状態
    def entry_status(r)
      st = r["entry_status"]
      label = I18n.t("queries.drafts.entry_statuses.#{st}")
      by_row = ActiveModel::Type::Boolean.new.cast(r["entry_status_by_row"])
      { entry_status: st, entry_status_label: by_row ? I18n.t("queries.drafts.entry_status_row", n: r["row_no"].to_i, status: label) : label }
    end

    # 根拠（AI が読んだ点と値）。今の値はその施設の data.view があるときだけ。changed は値の版が作ったときから変わったか（DS-07 決定 7）
    def evidence(list, refs)
      forms = conn.select_all(EVIDENCE_SQL, "Queries::DraftView", [ study.id, "{#{refs.map { _1['fi'] }.uniq.join(',')}}" ]).to_a
                  .index_by { _1["id"].to_i }
      list.each_with_index.map do |ev, i|
        ref = refs[i] || {}
        form = forms[ref["fi"].to_i]
        point = ev["point"] || {}
        now = form && current_value({ "site_id" => form["site_id"], "form_instance_id" => ref["fi"], "form_oid" => form["form_oid"],
                                      "study_version_id" => form["study_version_id"], "group_oid" => ref["g"], "row_no" => ref["r"],
                                      "item_oid" => ref["i"] })
        version = form && conn.select_value(Points::VERSION_SQL, "Queries::DraftView", [ study.id, ref["fi"], ref["g"], ref["r"], ref["i"] ]).to_i
        { point: point_label(point, form), seen: ai_text(ev["value_seen"]), now: now&.dig(:text), changed: version != ref["v"].to_i }
      end
    end

    def point_label(point, form)
      defn = form && defn_for(form["study_version_id"])
      item = defn&.item(point["form"], point["item"])
      parts = [ point["subject"], text(defn&.event(point["event"])&.dig("name")) || point["event"],
                text(defn&.form(point["form"])&.dig("name")) || point["form"], (item && text(item.spec["label"])) || point["item"] ]
      parts[1] = I18n.t("queries.event_repeat", name: parts[1], n: point["repeat"]) if point["repeat"].to_i > 1
      label = parts.compact.join(" ・ ")
      point["row"].to_i > 1 ? "#{label} ・ #{I18n.t("queries.index.row", n: point["row"])}" : label
    end

    # AI ビューの値（tools.yaml の AiValue）を画面の文にする
    def ai_text(value)
      case value
      when nil then I18n.t("queries.value_empty")
      when Array then value.map { ai_text(_1) }.join(", ")
      when Hash then ai_hash_text(value)
      else value.to_s
      end
    end

    def ai_hash_text(v)
      return "#{v['code']}: #{v['decode']}" if v.key?("code")
      return [ I18n.t("queries.drafts.ai.day", n: v["dy"]), v["time"] ].compact.join(" ") if v.key?("dy")
      return I18n.t("queries.drafts.ai.day_range", min: v["dy_min"], max: v["dy_max"]) if v.key?("dy_min")
      return I18n.t("queries.value_not_done") if v["not_done"]
      return I18n.t("queries.drafts.ai.unknown") if v["unknown"]
      return I18n.t("queries.drafts.ai.masked") if v["masked"]
      return I18n.t("queries.drafts.ai.redacted") if v["redacted"]

      v.to_json
    end
  end
end
