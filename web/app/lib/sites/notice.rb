# frozen_string_literal: true

module Sites
  # 施設の登録開始・登録終了・登録再開のメール（DS-04 4.4。2026-12-15・16 のユーザーの決定）。
  #   宛先: Visit の予定のまとめメール（Subjects::ScheduleDigest）と同じ。その施設に限った付与で data.entry を持つ人と、
  #         その施設の責任医師（ロール PI）。全施設の付与の人には送らない
  #   送るとき: 準備中 → 登録中（登録開始）、登録中 → 登録終了、登録終了 → 登録中（登録再開）。終了・中止・中止から戻す（準備中へ）では送らない
  #   本文: 試験・施設・日時・その施設の症例一覧へのリンクだけ（変更理由・症例番号・臨床データは書かない。DS-02 12 章）
  # 画面の個別の変更・一括の取り込み・MCP の site_apply（UAT）・申請の反映のどれでも、状態を変えた Db::Scope.write の中で積み、
  # コミットの後に送る（Notify）
  #
  #   Sites::Notice.queue_status(study, study_site, from: "pending", to: "enrolling")   # => 積んだメールの数
  module Notice
    EVENTS = { %w[pending enrolling] => "opened", %w[enrolling enrollment_closed] => "closed",
               %w[enrollment_closed enrolling] => "reopened" }.freeze

    module_function

    def queue_status(study, study_site, from:, to:)
      event = EVENTS[[ from.to_s, to.to_s ]] or return 0

      url = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.subjects_path(study.id, site: study_site.id)}"
      at = Time.current.iso8601
      rows = ApplicationRecord.lease_connection.select_rows(Subjects::ScheduleDigest::RECIPIENTS_SQL, "Sites::Notice",
                                                            [ study.id, study_site.site_id ])
      rows.each do |email, locale, time_zone|
        Notify.mail(SitesMailer, :status_changed, to: email, locale:, time_zone:, event:, study: study.oid,
                                                  site: "#{study_site.site_code} #{study_site.display_name(locale)}", at:, url:)
      end
      rows.size
    end
  end
end
