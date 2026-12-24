# frozen_string_literal: true

module StudyLifecycle
  # 試験の終了・再開の申請と決定の知らせ（DS-13 6 章。2026-12-18 のユーザーの選択「メールとホームの数」。キーオープンと同じ形）。
  # 申請は試験全体の study.lifecycle_approve を持つ人（申請者を除く）に、承認・却下は申請した人に送る。理由・コメントは書かない
  # （宛先の SQL はロックの解除の知らせと同じ）。Db::Scope の中で積む（コミットの後に送る）
  module Notice
    module_function

    def queue_requested(study_id, kind:, by:)
      oid = Study.find(study_id).oid
      rows = ApplicationRecord.lease_connection.select_rows(Locks::Notice::APPROVERS_SQL, "StudyLifecycle",
                                                           [ study_id, Db::Scope.current.ctx.actor.id, "study.lifecycle_approve" ])
      rows.each do |email, locale, tz|
        Notify.mail(StudyLifecycleMailer, :requested, to: email, locale:, time_zone: tz, study: oid, kind:, by:, at: Time.current.iso8601,
                                                      url: url(study_id))
      end
      rows.size
    end

    def queue_decided(study_id, kind:, requester_id:, approve:, by:)
      email, locale, tz = ApplicationRecord.lease_connection.select_rows(Locks::Notice::USER_SQL, "StudyLifecycle", [ requester_id ]).first
      return 0 unless email

      Notify.mail(StudyLifecycleMailer, :decided, to: email, locale:, time_zone: tz, study: Study.find(study_id).oid, kind:,
                                                  decision: approve ? "approve" : "reject", by:, at: Time.current.iso8601, url: url(study_id))
      1
    end

    def url(study_id) = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.study_lifecycle_path(study_id)}"
  end
end
