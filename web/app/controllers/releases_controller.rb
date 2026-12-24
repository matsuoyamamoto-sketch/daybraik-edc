# frozen_string_literal: true

# リリースの画面（DS-11 5〜11 章。ユーザーの決定 2026-12-11: サイドバーの「版」の下に「リリース」を置き、1 枚の画面に並べる）。
# 上から: 今の版（下書き・UAT・公開）→ 前提条件と変更の数 → 説明と「申請して送付」→ 送付したパッケージの結果の記録 →
# 版の履歴（承認者・移行の状態）・自動計算をやり直していないフォーム。release.request か release.approve を持つ人に見せる。
# 申請・送付・結果の記録は UAT（開発も同じ）で release.request。本番では承認待ちの公開の申請を並べる（承認は申請の画面）
class ReleasesController < ApplicationController
  include StudyPage
  include SpecChangeRows

  before_action :require_release_role, only: :show
  before_action(except: :show) { require_study_permission("release.request") }
  before_action { @nav_active = "release" }

  def show
    receive_results unless production?
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      render inertia: "Releases/Show", props: show_props
    end
  end

  # 公開の申請（パッケージの作成）と送付
  def create
    result = Release::BuildPackage.call(request_ctx, study: study_id, note: params[:note])
    return back_with_failure(result, release_path(study_id)) if result.failure?

    v = result.value
    flash_key = v[:sent] ? :notice : :alert
    redirect_to release_path(study_id), flash_key => t(v[:sent] ? "release.package.sent" : "release.package.not_sent",
                                                       package: v[:package_no], label: v[:expected_label])
  end

  # 送付し直す（前の送付が受け取り箱に置く前・記録の前に失敗した）
  def resend
    result = Release::SendPackage.call(request_ctx, study: study_id, package_no: params[:package_no])
    return redirect_to(release_path(study_id), notice: t("release.package.resent", package: params[:package_no])) if result.success?

    redirect_to release_path(study_id), alert: result.message
  end

  # 本番の結果（published・rejected）の記録
  def record_result
    result = Release::RecordResult.call(request_ctx, study: study_id, package_no: params[:package_no], confirm_package: params[:confirm_package],
                                                     confirmed: params[:confirmed], result: params[:result], label: params[:label], comment: params[:comment])
    return back_with_failure(result, release_path(study_id)) if result.failure?

    message = result.value ? t("release.result.published", label: result.value.label) : t("release.result.rejected")
    redirect_to release_path(study_id), notice: message
  end

  private

  # 本番の結果の知らせ（DS-11 9 章）を、この試験の分だけ記録してから画面を出す（ワーカーを待たずに結果が見える）。
  # 記録できない知らせは failed/ へ移り管理者に知らせる。ここでの想定外の誤りは画面を止めない
  def receive_results
    Release::ReceiveResults.run!(study_id:)
  rescue StandardError => e
    Rails.logger.error("[release] 結果の知らせの確かめに失敗しました: #{e.class}: #{e.message}")
  end

  def require_release_role
    return if can?("release.request") || can?("release.approve")

    require_study_permission("release.request")
  end

  def production? = Mcp::Settings.env == "production"

  def show_props
    latest = ->(kind) { StudyVersion.where(study_id:, kind:).order(seq: :desc).first&.label }
    { study: { id: @study.id, oid: @study.oid },
      production: production?,
      env_label: Mcp::Settings.env_label,
      versions: { draft: latest.call("draft"), uat: latest.call("uat"), published: latest.call("published") },
      plan: (plan_props unless production?),
      package: (package_props unless production?),
      packages: (past_packages unless production?),
      requests: (publish_requests if production?),
      migration: migration_props,
      held: held_props,
      history: history_rows,
      can_request: !production? && can?("release.request"),
      urls: { build: release_packages_path(study_id), versions: study_versions_path(study_id), requests: change_requests_path(study_id) } }
  end

  def plan_props
    plan = Release::PlanProduction.build(study_id:)
    # 移行の分類は公開版があるときだけ意味がある（最初の公開は既存のフォームがない）。公開前は操作（追加など）で数える
    counts =
      if plan.published
        plan.changes.group_by(&:migration).map { |m, cs| [ m ? t("study_build.migrations.#{m}") : "-", cs.size ] }
      else
        plan.changes.group_by(&:op).map { |op, cs| [ t("study_build.changes.ops.#{op}", default: op.to_s), cs.size ] }
      end
    { uat: plan.uat&.label, expected_label: plan.expected_label, base_label: plan.published&.version_label,
      applicable: plan.applicable?, breaking: plan.breaking?, recheck: plan.recheck?,
      preconditions: plan.preconditions.map do |p|
        { name: p["name"], label: t("release.preconditions.#{p['name']}.name"), ok: p["ok"], caution: plan.caution?(p),
          detail: plan.detail_text(p) }
      end,
      counts: counts.map { |label, n| { migration: label, count: n } },
      changes: change_rows_props(plan.changes.map(&:to_h)) }
  end

  def package_props
    pkg = ReleasePackage.includes(:creator, :sender).where(study_id:, result: nil).first or return nil

    m = pkg.manifest
    { package_no: pkg.package_no, expected_label: pkg.expected_label, base_label: m.dig("version", "base_label"),
      uat: "u#{m.dig('version', 'uat_seq')}", note: m["note"], requested_by: m["requested_by"], authors: Array(m["authors"]).join(", "),
      created_at: helpers.local_time(pkg.created_at), channel: t("study_build.channels.#{pkg.channel}"),
      sent: pkg.sent?, sent_at: pkg.sent_at && helpers.local_time(pkg.sent_at), storage_key: pkg.storage_key,
      manifest_sha256: pkg.manifest_sha256_hex, key_id: pkg.key_id, changes: Array(m["changes"]).size,
      urls: { resend: resend_release_package_path(study_id, pkg.package_no), record: record_release_package_path(study_id, pkg.package_no) } }
  end

  def past_packages
    rows = ReleasePackage.where(study_id:).where.not(result: nil).order(result_at: :desc).limit(20).to_a
    logins = User.where(id: rows.map(&:result_by)).pluck(:id, :login).to_h
    rows.map do |p|
      { package_no: p.package_no, expected_label: p.expected_label, result: t("release.results.#{p.result}"), result_code: p.result,
        recorded_at: helpers.local_time(p.result_at), comment: p.result_comment, source_code: p.result_source,
        source: result_source_text(p, logins) }
    end
  end

  # 記録の方法（DS-11 9 章）: 本番の知らせ（本番で決めた人。取り込めなかったときは決めた人なし）か、手で記録した人
  def result_source_text(pkg, logins)
    return t("release.page.sources.manual", by: logins[pkg.result_by] || "-") unless pkg.result_source == "receipt"

    pkg.result_decided_by ? t("release.page.sources.receipt", decided_by: pkg.result_decided_by) : t("release.page.sources.receipt_failed")
  end

  def publish_requests
    ChangeRequest.where(study_id:, kind: "publish").order(id: :desc).limit(20).map do |r|
      { label: r.label, url: change_request_path(study_id, r.id), status: t("change_requests.statuses.#{r.status}"), status_code: r.status,
        version_label: r.summary["version_label"], package: r.summary["package"], requested_by: r.summary["requested_by"],
        requested_at: helpers.local_time(r.requested_at) }
    end
  end

  # 最新の公開版（UAT は最新の UAT 版）の移行の状態
  def migration_props
    version = StudyVersion.where(study_id:, kind: production? ? "published" : "uat").order(seq: :desc).first or return nil
    rows = ReleaseMigration.where(study_id:, version_id: version.id)
    { label: version.label, done: rows.where(status: "done").count, total: rows.count }
  end

  # 自動計算をやり直していないフォーム（recheck の OID で、フリーズ・ロック中のもの。解除の後にシステムがやり直す）
  def held_props
    rows = Release::VersionsView.held_forms(study_id)
    viewable = can?("data.view")
    { count: rows.size,
      forms: (viewable ? rows.first(200) : []).map do |fi, oid, event_id, event_oid, repeat_no, subject_id, subject_no, level|
        { id: fi.to_i, subject_no:, event: repeat_no.to_i > 1 ? "#{event_oid}##{repeat_no}" : event_oid, form_oid: oid,
          level: t("release.held.levels.#{level}"), url: form_entry_path(study_id, subject_id, event_id, oid) }
      end }
  end

  def history_rows
    Release::VersionsView.history(study_id).map do |row|
      kind, seq, label, created_at, reason, created_by, draft_seq, package, requested_by, authors, approver, approver_login, approved_at, done, total = row
      { label: kind == "uat" ? "u#{seq}" : label, kind: t("study_build.kinds.#{kind}"), created_at: helpers.local_time(cast_time(created_at)),
        change_reason: reason, created_by:, draft: draft_seq && "r#{draft_seq}", package:, requested_by:,
        authors: authors.is_a?(String) ? JSON.parse(authors).join(", ") : Array(authors).join(", "),
        approver: approver && "#{approver}（#{approver_login}）", approved_at: approved_at && helpers.local_time(cast_time(approved_at)),
        migrations: total.to_i.positive? ? "#{done}/#{total}" : "-" }
    end
  end

  def cast_time(value) = value.is_a?(String) ? Time.zone.parse(value) : value
end
