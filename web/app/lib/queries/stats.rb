# frozen_string_literal: true

module Queries
  # クエリの集計（DS-07 10 章）と AI の下書きの採用率（7.3）。画面の集計と MCP の query_stats・query_draft_list の stats は同じ問い合わせ。
  # Db::Scope の中で使う。site_ids（nil は全施設）で施設を限った付与の人はその施設だけにする。
  #
  #   stats = Queries::Stats.new(study_id, site_ids)
  #   stats.count_by(%w[site status], statuses: %w[open answered])   # => [{ "keys" => { "site" => "11", "status" => "open" }, "count" => 3 }]
  #   stats.sites                                                  # 施設ごとの未解決・回答までの日数の中央値・再質問の平均
  #   stats.drafts(created_by: nil)                                # 下書きの状態ごとの件数・採用率・承認待ちの最も古い日数
  #   stats.reject_reasons                                         # 却下の理由（新しい順）
  class Stats
    include Db::Connection

    AGE = "floor(extract(epoch FROM (now() - q.raised_at)) / 86400)"
    AGE_BUCKETS = %w[0-7 8-14 15-30 31+].freeze
    GROUPS = {
      "site" => "ss.site_code", "form" => "fi.form_oid", "check" => "q.check_oid", "status" => "q.status", "origin" => "q.origin",
      "age_bucket" => "CASE WHEN #{AGE} <= 7 THEN '0-7' WHEN #{AGE} <= 14 THEN '8-14' WHEN #{AGE} <= 30 THEN '15-30' ELSE '31+' END"
    }.freeze
    BASE_SQL = <<~SQL.squish
      FROM queries q
      JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
      JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
      JOIN form_instances fi ON fi.study_id = q.study_id AND fi.id = q.form_instance_id
      WHERE q.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[]))
    SQL
    SITES_SQL = <<~SQL.squish
      SELECT ss.site_code, count(*) AS total,
             count(*) FILTER (WHERE q.status = 'open') AS open, count(*) FILTER (WHERE q.status = 'answered') AS answered,
             percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (a.first_at - q.raised_at)) / 86400) AS median_answer_days,
             avg(q.reopen_count) AS avg_reopen
        FROM queries q
        JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
        LEFT JOIN LATERAL (SELECT min(m.created_at) AS first_at FROM query_messages m
                            WHERE m.study_id = q.study_id AND m.query_id = q.id AND m.kind = 'answer') a ON true
       WHERE q.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[]))
       GROUP BY ss.site_code ORDER BY ss.site_code
    SQL
    DRAFTS_SQL = <<~SQL.squish
      SELECT d.status, count(*), max(floor(extract(epoch FROM (now() - d.created_at)) / 86400)) FILTER (WHERE d.status = 'pending')
        FROM query_drafts d JOIN subjects s ON s.study_id = d.study_id AND s.id = d.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE d.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[])) AND ($3::bigint IS NULL OR d.created_by = $3)
       GROUP BY d.status
    SQL
    REJECTS_SQL = <<~SQL.squish
      SELECT d.id, d.reject_reason, d.decided_at FROM query_drafts d
        JOIN subjects s ON s.study_id = d.study_id AND s.id = d.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE d.study_id = $1 AND ($2::bigint[] IS NULL OR ss.site_id = ANY($2::bigint[])) AND d.status = 'rejected'
       ORDER BY d.decided_at DESC, d.id DESC LIMIT $3
    SQL

    def initialize(study_id, site_ids)
      @study_id = study_id
      @sites = site_ids && "{#{site_ids.map(&:to_i).join(',')}}"
    end

    def count_by(group_by, statuses: nil)
      keys = Array(group_by).map(&:to_s).uniq & GROUPS.keys
      raise ArgumentError, "group_by がありません" if keys.empty?

      binds = [ @study_id, @sites ]
      where = ""
      if statuses.present?
        binds << "{#{(Array(statuses).map(&:to_s) & Query::STATUSES).join(',')}}"
        where = " AND q.status = ANY($3::text[])"
      end
      cols = keys.map { GROUPS.fetch(_1) }
      sql = "SELECT #{cols.each_with_index.map { |c, i| "#{c} AS k#{i}" }.join(', ')}, count(*) #{BASE_SQL}#{where} " \
            "GROUP BY #{cols.each_index.map { "k#{_1}" }.join(', ')} ORDER BY #{cols.each_index.map { "k#{_1} NULLS LAST" }.join(', ')}"
      rows = conn.select_rows(sql, "Queries::Stats", binds)
      rows.map { |r| { "keys" => keys.zip(r).to_h, "count" => r.last.to_i } }
          .sort_by { |r| keys.map { |k| sort_key(k, r["keys"][k]) } }
    end

    def sites
      conn.select_rows(SITES_SQL, "Queries::Stats", [ @study_id, @sites ]).map do |code, total, open, answered, median, reopen|
        { site_code: code, total: total.to_i, open: open.to_i, answered: answered.to_i,
          median_answer_days: median&.to_f&.round(1), avg_reopen: reopen&.to_f&.round(2) }
      end
    end

    # 採用率 =（承認 ＋ 修正して承認）÷（決定済み − 期限切れ）（7.3）。決定がなければ nil
    def drafts(created_by: nil)
      counts = QueryDraft::STATUSES.index_with { 0 }
      oldest = nil
      conn.select_rows(DRAFTS_SQL, "Queries::Stats", [ @study_id, @sites, created_by ]).each do |status, count, age|
        counts[status] = count.to_i
        oldest = age.to_i if status == "pending" && age
      end
      adopted = counts["approved"] + counts["edited_approved"]
      decided = adopted + counts["rejected"]
      counts.merge("adoption_rate" => decided.positive? ? (adopted.to_f / decided).round(3) : nil, "oldest_pending_days" => oldest)
    end

    def reject_reasons(limit: 50)
      conn.select_rows(REJECTS_SQL, "Queries::Stats", [ @study_id, @sites, limit ]).map do |id, reason, at|
        { id: id.to_i, label: QueryDraft.label(id), reason:, decided_at: at && Time.zone.parse(at.to_s).iso8601 }
      end
    end

    private

    # 経過日数の区分は短い順、ほかは文字の順（チェックのない手動クエリは最後）
    def sort_key(key, value)
      return [ AGE_BUCKETS.index(value) || 99, "" ] if key == "age_bucket"

      [ value.nil? ? 1 : 0, value.to_s ]
    end
  end
end
