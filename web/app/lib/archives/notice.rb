# frozen_string_literal: true

module Archives
  # 全体のアーカイブの画面の知らせ（DS-13 6.4・11 章。段階 16 の 16-5）。廃棄・延長の申請は全体の archive.approve を持つ人（申請した人を
  # 除く）に、承認・却下は申請した人に、保存期間の満了前の通知（180 日前・30 日前。11.1）は全体の archive.manage・archive.approve を
  # 持つ人に送る。本文は試験 OID・アーカイブ番号・満了日と画面へのリンクだけ（理由・コメント・臨床データは書かない）。
  # Db::Scope.write の中で積む（コミットの後に送る。全体の付与を読むため全体の読み取りの文脈）
  module Notice
    HOLDERS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id IS NULL AND p.permission = ANY ($1::text[]) AND u.kind = 'human' AND u.email IS NOT NULL AND u.id <> $2
       ORDER BY u.email
    SQL

    module_function

    def queue_requested(study:, archive:, kind:, by:)
      rows = holders(%w[archive.approve], except: Db::Scope.current.ctx.actor.id)
      rows.each do |email, locale, tz|
        Notify.mail(ArchiveMailer, :requested, to: email, locale:, time_zone: tz, study:, archive:, kind:, by:, at: Time.current.iso8601,
                                               url: url(archive))
      end
      rows.size
    end

    def queue_decided(requester_id:, study:, archive:, kind:, approve:, by:)
      email, locale, tz = ApplicationRecord.lease_connection.select_rows(Locks::Notice::USER_SQL, "Archives", [ requester_id ]).first
      return 0 unless email

      Notify.mail(ArchiveMailer, :decided, to: email, locale:, time_zone: tz, study:, archive:, kind:, decision: approve ? "approve" : "reject",
                                           by:, at: Time.current.iso8601, url: url(archive))
      1
    end

    # 保存期間の満了前の通知（days は "180" か "30"）
    def queue_due(study:, archive:, retain_until:, days:)
      rows = holders(Access::Policy::ARCHIVE_PERMISSIONS, except: 0)
      rows.each do |email, locale, tz|
        Notify.mail(ArchiveMailer, :due, to: email, locale:, time_zone: tz, study:, archive:, retain_until:, days:, url: url(archive))
      end
      rows.size
    end

    def holders(permissions, except:)
      ApplicationRecord.lease_connection.select_rows(HOLDERS_SQL, "Archives", [ "{#{permissions.join(',')}}", except ])
    end

    def url(archive) = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.admin_archive_path(archive)}"
  end
end
