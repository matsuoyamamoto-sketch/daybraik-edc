# frozen_string_literal: true

module Admin
  # 全体の監査証跡・アクセスログ（DS-12 8.1。試験 0 = 試験に属さない記録: ログイン・利用者の管理など）。
  # 全体の audit.read_global を持つ人（全体の読み取りの文脈）。形は試験の監査証跡の画面と同じ（AuditPages）。
  # 「出力」のタブ（15-6。2026-12-16 のユーザーの決定）: 監査証跡・アクセスログのタブの「出力」から今の絞り込みで依頼し、
  # 自分の依頼の一覧でダウンロードする（試験の出力の画面と同じ部品。ExportJobPages）
  class AuditTrailsController < ApplicationController
    include AuditPages
    include ExportJobPages

    before_action { global_audit_user? || head(:forbidden) }
    before_action { @nav_active = "global_audit" }

    def index = audit_search_page(:trail, scope_id: 0, studies: [], base: base_props("trail"))
    def access = audit_search_page(:access, scope_id: 0, studies: [], base: base_props("access"))

    def exports
      Db::Scope.read(request_ctx, studies: []) do
        jobs = export_jobs(0, ->(id, name) { admin_audit_export_file_path(id, name) }, ->(id) { admin_audit_export_password_path(id) })
        render inertia: "Audit/Exports", props: base_props("exports").merge(jobs:, poll: jobs.any? { %w[queued recording].include?(_1[:status]) })
      end
    end

    def export
      result = Exports::Request.call(request_ctx, study: 0, kind: params[:kind], formats: params[:formats], options: export_request_options,
                                     include_identifiable: params[:include_identifiable]) # 全体には含められない（Request が断る）
      return redirect_to(params[:kind] == "access_log" ? admin_audit_access_logs_path : admin_audit_trails_path, alert: result.message) if result.failure?

      redirect_to admin_audit_exports_path, notice: t("exports.requested", number: result.value[:number])
    end

    def download = send_export_file([], admin_audit_exports_path)
    def password = render_export_password([])

    private

    def base_props(active)
      { scope: "global", study: nil,
        tabs: { active:, items: [ { key: "trail", label: t("audit.tabs.trail"), url: admin_audit_trails_path },
                                  { key: "access", label: t("audit.tabs.access"), url: admin_audit_access_logs_path },
                                  { key: "exports", label: t("audit.tabs.exports"), url: admin_audit_exports_path } ] },
        export: (audit_export_props(active == "trail" ? "audit_trail" : "access_log", admin_audit_exports_path, identifiable: false) if %w[trail access].include?(active)) }
    end
  end
end
