# frozen_string_literal: true

module Locks
  # ロックの解除の申請と決定の通知メール（ユーザーの決定 2026-12-09: メールも送る）。申請は試験全体の form.unlock_approve を
  # 持つ人（申請者を除く）に、決定（承認・却下）は申請した人に送る。本文は試験・単位の種類・操作者・フリーズとロックの画面への
  # リンクだけ（症例番号・理由・臨床データは書かない。DS-02 12 章）。Db::Scope.write の中で積み、コミットの後に送る。
  # キーオープン（DS-09 8.1）の知らせは Randomization::Notice（宛先の SQL はここの APPROVERS_SQL・USER_SQL を使う）
  module Notice
    APPROVERS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission = $3 AND p.site_id IS NULL AND u.kind = 'human'
         AND u.email IS NOT NULL AND u.id <> $2
       ORDER BY u.email
    SQL
    USER_SQL = "SELECT email, locale, time_zone FROM users WHERE id = $1 AND kind = 'human' AND email IS NOT NULL"

    module_function

    def queue_requested(study_id, scope:, by:)
      conn = ApplicationRecord.lease_connection
      study = Study.find(study_id).oid
      rows = conn.select_rows(APPROVERS_SQL, "Locks", [ study_id, Db::Scope.current.ctx.actor.id, "form.unlock_approve" ])
      rows.each do |email, locale, tz|
        Notify.mail(LocksMailer, :release_requested, to: email, locale:, time_zone: tz, study:, scope:, by:,
                                                     at: Time.current.iso8601, url: url(study_id))
      end
      rows.size
    end

    def queue_decided(study_id, requester_id:, scope:, approve:, by:)
      email, locale, tz = ApplicationRecord.lease_connection.select_rows(USER_SQL, "Locks", [ requester_id ]).first
      return 0 unless email

      Notify.mail(LocksMailer, :release_decided, to: email, locale:, time_zone: tz, study: Study.find(study_id).oid, scope:,
                                                 decision: approve ? "approve" : "reject", by:, at: Time.current.iso8601, url: url(study_id))
      1
    end

    def url(study_id) = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.locks_path(study_id)}"
  end
end
