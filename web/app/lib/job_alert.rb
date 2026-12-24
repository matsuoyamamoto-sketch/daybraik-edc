# frozen_string_literal: true

# 毎日の検証・外部保管が最後まで流れなかったこと（誤り・時間切れ）を、全体の user.admin を持つ人（システム管理者）にメールで知らせる
# （運用設計書 5.3。2026-12-23 のユーザーの選択「検証が止まったら知らせる」）。不一致の知らせとは別: 検証をしていないので、
# 結果はどこにも残らず、知らせないと抜けたことに気づけない。本文は処理の名前・試験 OID・誤りの種類だけ（誤りの文には値が入りうるため、
# ログにだけ残す。DS-02 12 章）。1 回の処理で 1 通にまとめる
#
#   JobAlert.failed("audit_verify", { 12 => error, 0 => error })   # 試験 ID（全体の区画は 0）=> 例外
#   JobAlert.watch("sig_verify", study_id) { ... }                 # 誤りなら知らせてから、そのまま上げる
module JobAlert
  JOBS = %w[audit_verify audit_export sig_verify rand_verify].freeze
  OIDS_SQL = "SELECT id, oid FROM studies WHERE id = ANY ($1::bigint[])"

  module_function

  def failed(job, errors)
    raise ArgumentError, "知らない処理: #{job}" unless JOBS.include?(job)
    return if errors.empty?

    ids = errors.keys.reject(&:zero?)
    Db::Scope.write(RequestContext.system, studies: ids) do
      oids = ApplicationRecord.lease_connection.select_rows(OIDS_SQL, "JobAlert", [ "{#{ids.join(',')}}" ]).to_h { |id, oid| [ id.to_i, oid ] }
      items = errors.map { |id, error| { "study" => id.zero? ? nil : oids.fetch(id, "ID #{id}"), "error" => error.class.name } }
      Notify.admins(AuditMailer, :job_failed, job:, items:, at: Time.current.iso8601)
    end
  rescue StandardError => e
    # 知らせを送れなくても、残りの処理は続ける（管理タスクの終了コードとログには残る）
    Rails.logger.error("[JobAlert] #{job} の失敗を知らせられませんでした: #{e.class}: #{e.message}")
  end

  def watch(job, study_id)
    yield
  rescue StandardError => e
    failed(job, { study_id => e })
    raise
  end
end
