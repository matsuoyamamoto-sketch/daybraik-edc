# frozen_string_literal: true

module Randomization
  # 割付の通知メール（DS-09 決定 3・10.3）。宛先はその試験で alert.receive を持つ人（試験の管理者）と rand.unblinded_view を
  # 持つ人（非盲検統計担当者）。本文に群・症例番号・理由を書かない（ユーザーの決定 20、2026-12-09。DS-02 12 章に合わせ、
  # 症例と理由は EDC で確かめる）
  #
  # リンクは、リンク先の画面を開ける人（opens: の権限を持つ人）にだけ付ける。開けない人には url を nil で渡し、本文で聞く相手を案内する
  #
  #   to = Randomization::Notice.recipients(study_id, opens: "data.view", site_id:)  # 主の接続の Db::Scope の中で読む（edc_unblinded は付与の表を読めない）
  #   Randomization::Notice.queue(to, :emergency_unblind, url:, study: "DEMO-003", site: "11", at:, by:)  # Db::Scope の中で積む
  module Notice
    RECIPIENTS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission IN ('alert.receive', 'rand.unblinded_view') AND u.kind = 'human'
         AND u.email IS NOT NULL
       ORDER BY u.email
    SQL
    # 権限 $2 を持つ人。施設 $3 があれば、施設を限らない付与か、その施設の付与だけ
    OPENERS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission = $2 AND ($3::bigint IS NULL OR p.site_id IS NULL OR p.site_id = $3) AND u.email IS NOT NULL
    SQL

    module_function

    def recipients(study_id, opens:, site_id: nil)
      conn = ApplicationRecord.lease_connection
      openers = conn.select_values(OPENERS_SQL, "Randomization", [ study_id, opens, site_id ])
      conn.select_rows(RECIPIENTS_SQL, "Randomization", [ study_id ]).map do |email, locale, tz|
        { to: email, locale:, time_zone: tz, opens: openers.include?(email) }
      end
    end

    def queue(recipients, action, url:, **params)
      recipients.each { |r| Notify.mail(RandomizationMailer, action, **params, **r.except(:opens), url: r[:opens] ? url : nil) }
      recipients.size
    end

    # キーオープン（DS-09 8.1）: 申請は試験全体の rand.key_open_approve を持つ人（申請者を除く）に、承認・却下は申請した人に送る
    # （宛先の SQL はロックの解除の知らせと同じ。群・理由は書かない。2026-12-15 のユーザーの選択「ロック解除と同じ」）
    def queue_key_open_requested(study_id, by:)
      study = Study.find(study_id).oid
      rows = ApplicationRecord.lease_connection.select_rows(Locks::Notice::APPROVERS_SQL, "Randomization",
                                                           [ study_id, Db::Scope.current.ctx.actor.id, "rand.key_open_approve" ])
      rows.each do |email, locale, tz|
        Notify.mail(RandomizationMailer, :key_open_requested, to: email, locale:, time_zone: tz, study:, by:, at: Time.current.iso8601,
                                                              url: url(Rails.application.routes.url_helpers.key_open_path(study_id)))
      end
      rows.size
    end

    def queue_key_open_decided(study_id, requester_id:, approve:, by:)
      email, locale, tz = ApplicationRecord.lease_connection.select_rows(Locks::Notice::USER_SQL, "Randomization", [ requester_id ]).first
      return 0 unless email

      Notify.mail(RandomizationMailer, :key_open_decided, to: email, locale:, time_zone: tz, study: Study.find(study_id).oid,
                                                          decision: approve ? "approve" : "reject", by:, at: Time.current.iso8601,
                                                          url: url(Rails.application.routes.url_helpers.key_open_path(study_id)))
      1
    end

    def url(path) = "#{Mcp::Settings.base_url}#{path}"
  end
end
