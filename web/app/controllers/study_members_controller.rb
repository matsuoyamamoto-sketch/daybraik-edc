# 試験の利用者と招待・付与の取り消し（DS-02 9 章、DS-01 5.6）。試験の user.manage を持つ人が使う。
# 施設を限って user.manage を付与された人（標準では PI）は、その施設の施設単位のロールの付与だけを見て、招待・取り消す
# （Access::ManagedSites。2026-12-16 のユーザーの決定）。
# AI の一括（MCP の user_apply、本番は申請の承認の後）で残った本人確認待ちは、一覧の上に出し、本人確認を記録して招待するか
# 取り消す（DS-02 9.2。2026-12-19 のユーザーの決定。施設を限った付与ではその施設の行だけ）
class StudyMembersController < ApplicationController
  before_action :authorize_manage

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      @nav_active = "members"
      managed = Access::ManagedSites.site_ids(request_ctx, study_id)
      sites = Sites::ListView.member_sites(study_id)
      sites = sites.select { |id, _, _| managed.include?(id) } if managed
      site_label = sites.to_h { |id, code, name| [ id, "#{code} #{name}" ] }
      cancelled = sites.filter_map { |id, _, _, status| id if status == "cancelled" } # 中止した施設は招待の選択肢に出さない（付与の表示には出す）
      assignments = RoleAssignment.active.where(study_id:)
      assignments = assignments.joins(:role).where(site_id: managed, roles: { site_scoped: true }) if managed
      roles = Role.where(study_id:, active: true)
      roles = roles.where(site_scoped: true) if managed
      members = assignments.includes(:user, :role).order(:granted_at).map do |a|
        { id: a.id, login: a.user.login, name: a.user.display_name, status: t("members.statuses.#{a.user.status}"), role: a.role.code,
          site: site_label[a.site_id] || t("members.all_sites"),
          resend_url: (resend_study_member_path(study_id, a.user_id) if a.user.invited?),
          revoke_url: revoke_study_member_path(study_id, a.id) }
      end
      render inertia: "StudyMembers/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        members:,
        pending: pending_rows(site_label),
        site_limited: !managed.nil?,
        roles: roles.order(:code).map { { value: _1.id.to_s, label: "#{_1.code}（#{_1.name_ja}）" } },
        sites: site_label.except(*cancelled).map { |id, label| { value: id.to_s, label: } },
        locales: [ { value: "ja", label: "日本語" }, { value: "en", label: "English" } ],
        verification_methods: User::VERIFICATION_METHODS.map { { value: _1, label: t("members.methods.#{_1}") } },
        urls: { create: study_members_path(study_id) }
      }
    end
  end

  def create
    result = Identity::Invite.call(request_ctx, study: study_id, **invite_params)
    if result.success?
      key = result.value[:invited] ? "invited" : "granted"
      redirect_to study_members_path(study_id), notice: t("identity.invite.#{key}", email: result.value[:user].email)
    else
      back_with_failure(result, study_members_path(study_id))
    end
  end

  def resend
    result = Identity::Invitation.resend(request_ctx, study: study_id, user: params[:id])
    return head(:not_found) if result.code == :NOT_FOUND

    flash_key, message = result.success? ? [ :notice, t("identity.invite.resent") ] : [ :alert, result.message ]
    redirect_to study_members_path(study_id), flash_key => message
  end

  # 付与の取り消し（理由が必須。DS-01 5.6）
  def revoke
    result = Access::Revoke.call(request_ctx, study: study_id, assignment: Integer(params[:id], exception: false) || 0,
                                              reason: params[:reason])
    return head(:not_found) if result.code == :NOT_FOUND

    flash_key, message = result.success? ? [ :notice, t("members.revoked") ] : [ :alert, result.message ]
    redirect_to study_members_path(study_id), flash_key => message
  end

  # 本人確認待ちを、本人確認を記録して招待する（氏名・英字の氏名・言語は直せる。画面の招待と同じ処理）
  def invite_pending
    p = params.permit(:name_ja, :name_en, :locale, :verification_method, :verification_note)
    result = Identity::InvitePending.call(request_ctx, study: study_id, pending: params[:id], name_ja: p[:name_ja], name_en: p[:name_en],
                                                       locale: p[:locale].presence || "ja", verification_method: p[:verification_method],
                                                       verification_note: p[:verification_note])
    return head(:not_found) if result.code == :NOT_FOUND
    return back_with_failure(result, study_members_path(study_id)) if result.failure?

    key = result.value[:invited] ? "invited" : "granted"
    redirect_to study_members_path(study_id), notice: t("identity.invite.#{key}", email: result.value[:user].email)
  end

  # 本人確認待ちを取り消す（理由が必須。アカウント・付与は作らない）
  def cancel_pending
    result = Identity::CancelPending.call(request_ctx, study: study_id, pending: params[:id], reason: params[:reason])
    return head(:not_found) if result.code == :NOT_FOUND

    flash_key, message = result.success? ? [ :notice, t("members.pending.cancelled") ] : [ :alert, result.message ]
    redirect_to study_members_path(study_id), flash_key => message
  end

  private

  def study_id = Integer(params[:study_id], exception: false) || 0

  # 本人確認待ちの行（Db::Scope の中で）。氏名は AI が入れた日本語の氏名（招待の欄の初めの値）
  def pending_rows(site_label)
    Identity::PendingInvitations.visible(request_ctx, study_id).map do |r|
      { id: r.id, label: r.label, email: r.email, name_ja: r.name_ja, role: "#{r.role.code}（#{r.role.name_ja}）",
        site: site_label[r.site_id] || t("members.all_sites"), reason: r.reason,
        created: "#{r.creator&.display_name}（#{t("members.pending.origins.#{r.channel}")}） #{l(r.created_at, format: :long)}",
        change_request: r.change_request&.label,
        invite_url: invite_pending_study_member_path(study_id, r.id), cancel_url: cancel_pending_study_member_path(study_id, r.id) }
    end
  end

  def authorize_manage
    Access::Policy.authorize!(request_ctx, "user.manage", study: study_id)
  rescue ServiceError => e
    head_denied(e.code)
  end

  def invite_params
    p = params.permit(:email, :name_ja, :name_en, :locale, :role_id, :site_id, :verification_method, :verification_note,
                      :reason)
    { email: p[:email], name_ja: p[:name_ja], name_en: p[:name_en], locale: p[:locale].presence || "ja",
      role: Integer(p[:role_id], exception: false) || 0, site_id: p[:site_id].presence,
      verification_method: p[:verification_method], verification_note: p[:verification_note], reason: p[:reason] }
  end
end
