# frozen_string_literal: true

module Queries
  # 施設への 1 日 1 回のまとめ（DS-07 9 章、決定 4）。毎時に流し（bin/rails edc:jobs:query_digest）、施設の時刻帯
  # （study_sites.timezone）で 8 時台の施設にだけ送る（施設の朝 8 時。同じ時台に 2 度流さない運用にする）。
  #   宛先: その施設に限った付与で query.answer を持つ有効な人（全施設の付与の人には送らない）
  #   条件: その施設に未回答（open）のクエリが 1 件以上
  #   本文: 試験・施設・件数（うち前日からの新規、最も古い経過日数）・クエリ一覧へのリンク。臨床データ・症例番号・文面は書かない
  #
  #   Queries::DailyDigest.run!(now: Time.current)   # => 送ったメールの数
  module DailyDigest
    extend Db::Connection

    HOUR = 8
    SITES_SQL = <<~SQL.squish
      SELECT ss.site_id, ss.site_code, ss.timezone, count(*) AS open_count,
             count(*) FILTER (WHERE q.raised_at >= $2::timestamptz - interval '1 day') AS new_count,
             max(floor(extract(epoch FROM ($2::timestamptz - q.raised_at)) / 86400))::int AS oldest
        FROM queries q JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE q.study_id = $1 AND q.status = 'open'
       GROUP BY ss.site_id, ss.site_code, ss.timezone ORDER BY ss.site_code
    SQL
    RECIPIENTS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.site_id = $2 AND p.permission = 'query.answer' AND u.kind = 'human' AND u.email IS NOT NULL
       ORDER BY u.email
    SQL

    module_function

    def run!(now: Time.current)
      Checks::Batch.study_ids.sum { |id| Db::Scope.write(RequestContext.system, studies: [ id ]) { send_study!(id, now) } }
    end

    def send_study!(study_id, now)
      study = Study.find(study_id)
      sent = 0
      conn.select_rows(SITES_SQL, "Queries", [ study_id, now ]).each do |site_id, site_code, tz, count, new_count, oldest|
        next unless now.in_time_zone(tz).hour == HOUR

        site = StudySite.find_by!(study_id:, site_id:)
        url = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.queries_path(study_id, status: 'open', site: site_code)}"
        conn.select_rows(RECIPIENTS_SQL, "Queries", [ study_id, site_id ]).each do |email, locale|
          Notify.mail(QueriesMailer, :daily_digest, to: email, locale:, study: study.oid,
                                                    site: "#{site_code} #{site.display_name(locale)}", count: count.to_i,
                                                    new: new_count.to_i, oldest: oldest.to_i, url:)
          sent += 1
        end
      end
      sent
    end
  end
end
