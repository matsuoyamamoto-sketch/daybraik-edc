# frozen_string_literal: true

# 申請の一覧・内容・決定（DS-04 7 章、8 章）。閲覧は試験の study.read（施設を限らない付与）、
# 決定は種類ごと: 施設の一括（本番の MCP が作る）は site.manage を持つ人が確かめて反映する（申請した本人も可。2026-12-12 の
# ユーザーの決定）、ユーザーの一括は user.manage を持つ人（申請した本人も可。2026-12-16）。取り下げは申請者本人。
# 公開の申請（publish。DS-11 7 章。本番だけ）は release.approve: 承認は電子署名（再認証と一緒に JSON。publish_approve）、
# 却下は理由 5 文字以上（Release::Reject）。ユーザーの決定 2026-12-11: 公開の承認も既存の「申請」の画面で行う
class ChangeRequestsController < ApplicationController
  include StudyPage
  include SitePlanProps
  include SpecChangeRows

  before_action { require_study_permission("study.read") }
  before_action :require_all_sites
  before_action { @nav_active = "requests" }

  SERVICES = { "approve" => ChangeRequests::Approve, "reject" => ChangeRequests::Reject, "withdraw" => ChangeRequests::Withdraw }.freeze

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      requests = ChangeRequest.where(study_id:).includes(:requester, :decider).order(id: :desc).map do |r|
        { id: r.id, label: r.label, url: change_request_path(study_id, r.id), kind: t("change_requests.kinds.#{r.kind}"),
          status: t("change_requests.statuses.#{r.status}"), status_code: r.status, summary: summary_text(r),
          requester: requester_text(r),
          requested_at: l(r.requested_at, format: :long), decider: r.decider && "#{r.decider.display_name} #{l(r.decided_at, format: :long)}" }
      end
      render inertia: "ChangeRequests/Index", props: { study: { id: @study.id, oid: @study.oid }, requests: }
    end
  end

  def show
    within_read_scope([ study_id ]) do
      load_request or next head(:not_found)
      render inertia: "ChangeRequests/Show", props: show_props
    end
  end

  def decide
    decision = params[:decision].to_s
    service = publish_request? ? { "reject" => Release::Reject }[decision] : SERVICES.fetch(decision)
    return head(:not_found) unless service

    result = service.call(request_ctx, study: study_id, request: params[:id], comment: params[:comment])
    return redirect_to(change_request_path(study_id, params[:id]), notice: t("change_requests.decided.#{decision}")) if result.success?

    back_with_failure(result, change_request_path(study_id, params[:id])) # コメントは画面に残る
  end

  # 公開の承認（電子署名。JSON）。再認証（そのセッションで最初の署名はログイン ID とパスワード）の後に release_approve
  def publish_approve
    cache_no_store
    result = Release::Approve.call(request_ctx, session: Current.user_session, study: study_id, request: params[:id],
                                                login: params[:login], password: params[:password], comment: params[:comment])
    return head_denied(result.code) if denied?(result)
    return render(json: { ok: true, message: t("release.approve.done", label: result.value.label) }) if result.success?

    code = result.details[:reason_code]
    render json: { ok: false, code: result.code, message: code ? t("release.errors.codes.#{code}", default: result.message) : result.message,
                   locked: result.details[:locked] == true,
                   first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session.reload) }
  end

  # UAT への結果の知らせを送り直す（DS-11 9 章。承認・却下の後に置けなかったとき。本番の release.approve）
  def publish_result
    return head(:not_found) unless publish_request? && Mcp::Settings.env == "production"

    result = Release::SendResult.call(request_ctx, study: study_id, request: params[:id])
    return redirect_to(change_request_path(study_id, params[:id]), notice: t("release.result_notice.sent")) if result.success?

    back_with_failure(result, change_request_path(study_id, params[:id]))
  end

  private

  # 一覧の要約。公開の申請は番号・パッケージ・影響の合計（申請者は manifest のログイン ID。取り込みはシステムが行うため）
  def summary_text(request)
    summary = request.summary.is_a?(Hash) ? request.summary : {}
    if request.kind == "publish"
      total = summary["impact"].is_a?(Hash) ? summary["impact"] : {}
      return t("release.publish.summary", label: summary["version_label"], package: summary["package"],
                                          forms: total["changed_forms"].to_i, subjects: total["changed_subjects"].to_i)
    end

    scope = request.kind == "user_bulk" ? "users.summary" : "sites.summary"
    summary.select { |k, n| (n.is_a?(Integer) || n.is_a?(String)) && n.to_i.positive? && k != "unchanged" }
           .map { |k, n| "#{t("#{scope}.#{k}", default: k)} #{n}" }.join(t("sites.list_separator"))
  end

  def requester_text(request)
    return t("release.publish.requester", login: request.summary["requested_by"]) if request.kind == "publish" && request.summary.is_a?(Hash)

    "#{request.requester&.display_name}（#{t("change_requests.channels.#{request.channel}")}）"
  end

  def publish_request?
    within_read_scope([ study_id ]) { ChangeRequest.exists?(study_id:, id: params[:id].to_i, kind: "publish") }
  end

  def require_all_sites
    return if Db::Scope.read(request_ctx, studies: [ study_id ]) { Sites::Visibility.all_sites?(request_ctx, study_id) }

    head(:forbidden)
  end

  def load_request
    @study = Study.find(study_id)
    @request = ChangeRequest.includes(:requester, :decider).find_by(study_id:, id: params[:id]) or return false
    rows = @request.payload.is_a?(Hash) ? Array(@request.payload["rows"]) : []
    plan_class = @request.kind == "user_bulk" ? Users::Plan : Sites::Plan
    @plan = plan_class.new(study: @study, rows:)
    if %w[site_bulk user_bulk].include?(@request.kind)
      Array(@request.payload.is_a?(Hash) ? @request.payload["changes"] : nil).each { @plan.add_change(_1) }
    end
    mine = @request.requested_by == Current.actor.id
    decidable = @request.pending? && ChangeRequest::DECIDABLE_KINDS.include?(@request.kind)
    approver = decidable && can?(@request.decider_permission) && (@request.self_decidable? || !mine)
    @actions = { approve: approver && ChangeRequest::APPROVABLE_KINDS.include?(@request.kind), reject: approver,
                 withdraw: decidable && mine }
    @publish_decider = @request.kind == "publish" && @request.pending? && Mcp::Settings.env == "production" && can?("release.approve")
    @actions[:reject] = true if @publish_decider
    true
  end

  def show_props
    r = @request
    payload = r.payload.is_a?(Hash) ? r.payload : {}
    { study: { id: @study.id, oid: @study.oid },
      request: { label: r.label, kind: t("change_requests.kinds.#{r.kind}"), status: t("change_requests.statuses.#{r.status}"),
                 status_code: r.status, change_reason: r.change_reason,
                 requester: "#{r.requester&.display_name}" \
                            "#{ListText.paren(ListText.join([ t("change_requests.channels.#{r.channel}"), t("change_requests.origins.#{r.origin}") ]))} " \
                            "#{l(r.requested_at, format: :long)}",
                 mcp_plan_id: r.mcp_plan_id, request_id: r.request_id, payload_sha256: r.payload_sha256_hex,
                 decider: r.decider && "#{r.decider.display_name} #{l(r.decided_at, format: :long)}",
                 decision_comment: (r.decision_comment || "-" if r.decider) },
      plan: (site_plan_props(@plan) if r.kind == "site_bulk") || (user_plan_props(@plan) if r.kind == "user_bulk"),
      publish: (publish_props(r) if r.kind == "publish"),
      actions: @actions.select { |_, allowed| allowed }.to_h { |decision, _|
        [ decision, { label: t("change_requests.actions.#{decision}"), url: decide_change_request_path(study_id, r.id, decision) } ]
      },
      pending: r.pending?,
      urls: { index: change_requests_path(study_id) } }
  end

  # 公開の申請の内容（DS-11 7.1 の 6）: パッケージ・申請者と作成者・UAT の試行とレビュー・変更の一覧・フォームごとの影響・
  # ロールの変更、承認の署名と移行の状態。承認できる人には署名のダイアログの値
  def publish_props(request)
    import = ReleaseImport.find_by(study_id:, change_request_id: request.id) or return nil
    m = import.manifest
    approval = ReleaseApproval.find_by(study_id:, import_id: import.id)
    sod = [ m["requested_by"], *Array(m["authors"]) ].compact.map(&:downcase).include?(Current.actor.login.downcase)
    { package: import.package_no, version_label: import.version_label, base_label: m.dig("version", "base_label"),
      uat: "u#{m.dig('version', 'uat_seq')}（r#{m.dig('version', 'draft_seq')}）", protocol_version: m.dig("version", "protocol_version"),
      requested_by: m["requested_by"], requested_at: m["requested_at"], authors: Array(m["authors"]).join(", "), note: m["note"],
      uat_trial: m["uat_trial"] && t("release.publish.trial", **m["uat_trial"].slice("evaluated", "mismatches", "finished_at").symbolize_keys),
      reviews: t("release.publish.reviews", count: m.dig("reviews", "count").to_i, reviewers: Array(m.dig("reviews", "reviewers")).join(", ")),
      documents: Array(m.dig("protocol_document", "documents")).map { "#{_1['file_name']}（#{_1['sha256'].to_s[0, 12]}…）" }.join(" / "),
      changes: change_rows_props(Array(m["changes"]).map do |c|
        { "path" => c["key"], "op" => c["op"], "summary" => c["summary"], "migration" => c["migration"], "breaking" => c["migration"] == "not_allowed" }
      end),
      impact_total: import.impact["total"] || {},
      impact_forms: Array(import.impact["forms"]).map { _1.merge("migration" => _1["migration"] && t("study_build.migrations.#{_1['migration']}")) },
      access: access_rows(import.impact["access"]),
      manifest_sha256: import.manifest_sha256_hex, key_id: import.key_id, imported_at: helpers.local_time(import.imported_at),
      approval: approval && { signer: "#{approval.signer_name}（#{approval.signer_login}）", signed_at: helpers.local_time(approval.signed_at),
                              meaning: t("release.publish.meaning"), content_sha256: approval.content_sha256_hex, comment: approval.comment },
      migration: import.published_version_id && migration_state(import.published_version_id),
      result_notice: result_notice_props(request, import),
      sod: @publish_decider && sod,
      sign: (if @publish_decider && !sod
               { url: publish_approve_change_request_path(study_id, request.id), meaning: t("release.publish.meaning"),
                 signer_name: "#{Current.actor.display_name}（#{Current.actor.login}）",
                 first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session),
                 target: t("release.publish.target", label: import.version_label, package: import.package_no) }
             end) }
  end

  # UAT への結果の知らせ（DS-11 9 章）。決まった申請だけ。送れていなければ release.approve の人に送り直しのボタン
  def result_notice_props(request, import)
    return nil if request.pending? || request.status == "withdrawn"

    { sent: import.result_sent_at.present?, sent_at: import.result_sent_at && helpers.local_time(import.result_sent_at),
      storage_key: import.result_storage_key,
      resend_url: (publish_result_change_request_path(study_id, request.id) if import.result_sent_at.nil? && can?("release.approve")) }
  end

  def access_rows(access)
    return [] unless access.is_a?(Hash)

    Array(access["roles"]).map { t("release.publish.access_role", code: _1["code"], op: _1["op"], grants: _1["grants"].to_i) }
  end

  def migration_state(version_id)
    rows = ReleaseMigration.where(study_id:, version_id:)
    { done: rows.where(status: "done").count, total: rows.count }
  end
end
