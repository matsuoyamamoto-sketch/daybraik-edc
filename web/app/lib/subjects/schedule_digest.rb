# frozen_string_literal: true

module Subjects
  # Visit の予定の週 1 回のまとめ（DS-05 7.2。2026-12-14・15 のユーザーの決定「毎日はスパムみたい」）。毎時に流し
  # （bin/rails edc:jobs:visit_digest）、施設の時刻帯（study_sites.timezone）で月曜の 8 時台の施設にだけ送る（同じ時台に 2 度流さない
  # 運用にする。クエリのまとめと同じ）。画面の印は開くたびに今の状態で出す
  #   宛先: その施設に限った付与で data.entry を持つ人と、その施設の責任医師（ロール PI）。全施設の付与の人には送らない
  #         （施設の登録開始・登録終了・登録再開のメール（Sites::Notice）も同じ宛先。2026-12-16 のユーザーの決定）
  #   条件: その施設の症例（テスト症例を除く）に、期限切れ（Subjects::Schedule の overdue）の Visit の回が 1 件以上。終了した施設には送らない
  #   本文: 試験・施設・件数・入力の猶予日数・その施設の症例一覧へのリンク。症例番号・日付は書かない
  #
  #   Subjects::ScheduleDigest.run!(now: Time.current)   # => 送ったメールの数
  module ScheduleDigest
    extend Db::Connection

    WDAY = 1
    HOUR = 8
    RECIPIENTS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.site_id = $2 AND (p.permission = 'data.entry' OR p.role_code = 'PI')
         AND u.kind = 'human' AND u.email IS NOT NULL
       ORDER BY u.email
    SQL

    module_function

    def run!(now: Time.current)
      Checks::Batch.study_ids.sum { |id| Db::Scope.write(RequestContext.system, studies: [ id ]) { send_study!(id, now) } }
    end

    def send_study!(study_id, now)
      sites = StudySite.where(study_id:).where.not(status: "closed").order(:site_code).select { due_hour?(now, _1.timezone) }
      return 0 if sites.empty?

      version = DataCapture::Definition.current_version(study_id) or return 0
      defn = DataCapture::Definition.for_version(version)
      subjects = Subject.where(study_id:, study_site_id: sites.map(&:id), is_test: false).where.not(status: Subject::ENDED).to_a
      slots = Schedule.new(study_id:, defn:).call(subjects, now:)
      counts = subjects.group_by(&:study_site_id).transform_values { |list| list.sum { |s| slots[s.id].count { _1.status == "overdue" } } }
      study = Study.find(study_id)
      sites.sum { |ss| send_site!(study, ss, counts[ss.id].to_i, defn.entry_grace_days) }
    end

    def due_hour?(now, timezone)
      local = now.in_time_zone(timezone)
      local.wday == WDAY && local.hour == HOUR
    end

    def send_site!(study, study_site, count, grace)
      return 0 if count.zero?

      url = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.subjects_path(study.id, site: study_site.id)}"
      recipients = conn.select_rows(RECIPIENTS_SQL, "Subjects", [ study.id, study_site.site_id ])
      recipients.each do |email, locale|
        Notify.mail(SubjectsMailer, :visit_digest, to: email, locale:, study: study.oid,
                                                   site: "#{study_site.site_code} #{study_site.display_name(locale)}", count:, grace:, url:)
      end
      recipients.size
    end
  end
end
