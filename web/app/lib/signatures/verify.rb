# frozen_string_literal: true

module Signatures
  # 署名の完全性の毎晩の検証（DS-10 4.3、決定 9・10、DS-12 8.5。ユーザーの決定 2026-12-09: 今は毎晩のジョブだけ。一覧と
  # 「今すぐ検証する」は DS-12 の監査証跡の画面で作る）。worker（経路 system）が sig_verification_record(試験, 'nightly') を呼び、
  # 有効な署名の数と不一致の署名の ID を sig_verifications に残す。不一致があれば、その試験の audit.read を持つ人（QA）に
  # 件数と署名の ID だけをメールで知らせる（症例番号・臨床データは書かない。DS-02 12 章）
  #
  #   Signatures::Verify.run(study_id)   # => { id:, checked:, mismatches:, ids: [...] }
  #   Signatures::Verify.nightly!        # 試験ごとにジョブを積む。積んだ試験の数
  #   Signatures::Verify.manual(ctx, study_id)   # 監査証跡の画面の「今すぐ検証する」（audit.read を持つ人。種類 manual。DS-12 8.5）。
  #                                              # 結果は画面に出し、メールは送らない
  module Verify
    RECORD_SQL = "SELECT id, signatures_checked, mismatches, mismatch_ids::text FROM sig_verification_record($1, 'nightly')"
    MANUAL_SQL = "SELECT id, signatures_checked, mismatches, mismatch_ids::text FROM sig_verification_record($1, 'manual')"
    RECIPIENTS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission = 'audit.read' AND u.kind = 'human' AND u.email IS NOT NULL
       ORDER BY u.email
    SQL
    # 終了・アーカイブの後も DB から削除するまで毎晩記録する（決定 10）
    TIME_LIMIT = "1800s"
    STATUSES = %w[setup active closed archived].freeze

    module_function

    def run(study_id)
      ctx = RequestContext.system
      Db::Scope.write(ctx, studies: [ study_id ]) do
        conn = ApplicationRecord.lease_connection
        # 全例の署名を計算し直すため、アプリの接続の上限（30 秒）を監査証跡の連鎖の検証と同じ 30 分に延ばす（毎晩だけ。画面は 30 秒のまま）
        rows = Db::TimeLimit.extend(conn, TIME_LIMIT) { conn.select_rows(RECORD_SQL, "Signatures", [ study_id ]) }
        id, checked, mismatches, ids = rows.first
        ids = ids.to_s.delete("{}").split(",").map(&:to_i)
        notify(conn, study_id, ids) if mismatches.to_i.positive?
        { id: id.to_i, checked: checked.to_i, mismatches: mismatches.to_i, ids: }
      end
    end

    def manual(ctx, study_id)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        id, checked, mismatches, ids = ApplicationRecord.lease_connection.select_rows(MANUAL_SQL, "Signatures", [ study_id ]).first
        { id: id.to_i, checked: checked.to_i, mismatches: mismatches.to_i, ids: ids.to_s.delete("{}").split(",").map(&:to_i) }
      end
    end

    def nightly!
      ids = study_ids
      ids.each { VerifyJob.perform_later(_1) }
      ids.size
    end

    def study_ids
      conn = ApplicationRecord.lease_connection
      last = conn.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      Db::Scope.read(RequestContext.system(global_read: true), studies: (1..last).to_a) do
        Study.where(status: STATUSES).order(:id).pluck(:id)
      end
    end

    def notify(conn, study_id, ids)
      oid = Study.find(study_id).oid
      url = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.study_path(study_id)}"
      conn.select_rows(RECIPIENTS_SQL, "Signatures", [ study_id ]).each do |email, locale, tz|
        Notify.mail(SignaturesMailer, :verification_mismatch, to: email, locale:, time_zone: tz, study: oid, count: ids.size,
                                                              ids: ids.first(100), at: Time.current.iso8601, url:)
      end
    end
  end
end
