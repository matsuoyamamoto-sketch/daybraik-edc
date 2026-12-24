# frozen_string_literal: true

# 試験の作成（DS-01 5.2。全体の study.create。本番環境は STUDY_CREATOR。段階 18）と試験の画面（試験の基本情報と、各画面への入口）
class StudiesController < ApplicationController
  def new
    return unless require_create

    render inertia: "Studies/New", props: {
      defaults: { retention_years: 15, regulatory_category: "gcp", blinding: "double" },
      categories: Studies::Create::CATEGORIES.map { { value: _1, label: t("studies.categories.#{_1}") } },
      blindings: Studies::Create::BLINDINGS.map { { value: _1, label: t("studies.blindings.#{_1}") } },
      uat_sites: (uat_sites_note if Studies::Create.uat_sites?),
      # 本番環境では、試験の枠だけを作り spec は UAT から届くこと・UAT の試験と同じ OID・区分・盲検化にすることを示す（段階 18）
      production: (t("studies.new.production") unless Studies::Create.uat_sites?),
      urls: { create: studies_path }
    }
  end

  def create
    return unless require_create

    form = params.permit(:oid, :name_ja, :name_en, :regulatory_category, :blinding, :retention_years, :dm_login,
                         :lead_login, :reason).to_h.symbolize_keys
    dm = User.find_by_login(form[:dm_login].to_s.strip)
    lead = User.find_by_login(form[:lead_login].to_s.strip)
    result = Studies::Create.call(request_ctx, oid: form[:oid], name_ja: form[:name_ja], name_en: form[:name_en],
                                               regulatory_category: form[:regulatory_category], blinding: form[:blinding],
                                               retention_years: form[:retention_years], dm_user: dm&.id, lead_user: lead&.id,
                                               reason: form[:reason])
    return back_with_failure(result, new_study_path) if result.failure?

    redirect_to root_path, notice: t("studies.create.created", oid: result.value.oid)
  end

  def show
    return unless require_study_permission("study.read")

    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      @nav_active = "study"
      render inertia: "Studies/Show", props: {
        study: { id: @study.id, oid: @study.oid, name: Localized.pick(@study.name_ja, @study.name_en),
                 status: t("studies.statuses.#{@study.status}", default: @study.status), status_code: @study.status,
                 regulatory_category: t("studies.categories.#{@study.regulatory_category}"),
                 blinding: t("studies.blindings.#{@study.blinding}"), retention_years: @study.retention_years },
        latest_draft: version_link(StudyVersion.latest_draft(study_id)),
        latest_published: version_link(StudyVersion.latest_published(study_id)),
        links: study_links,
        read_warning: read_warning_props,
        locks: Locks::View.new(ctx: request_ctx, study: @study).menu(target: Locks::Target.resolve(study_id, "study", nil)),
        **role_matrix(Role.where(study_id:).order(:id).to_a)
      }
    end
  end

  # MCP の 1 日の読み取りの警告の目安を変える（alert.receive。DS-08 7 章 6）
  def read_warning
    return unless require_study_permission(Studies::UpdateReadWarning::PERMISSION)

    form = params.permit(:limit, :lock_version, :reason)
    result = Studies::UpdateReadWarning.call(request_ctx, study: study_id, limit: form[:limit], lock_version: form[:lock_version],
                                                          reason: form[:reason])
    return back_with_failure(result, study_path(study_id)) if result.failure?

    redirect_to study_path(study_id), notice: t("studies.read_warning.saved")
  end

  private

  # 目安の欄は、警告を受け取る人だけに出す（データを読む DM が、自分への警告を緩められないように）
  def read_warning_props
    return unless can?(Studies::UpdateReadWarning::PERMISSION)

    { limit: @study.mcp_daily_read_warn, lock_version: @study.lock_version, url: study_read_warning_path(study_id),
      editable: Studies::UpdateReadWarning::OPEN_STATUSES.include?(@study.status) }
  end

  # ロールの表（横にロール、縦に権限を区分ごと）。試験のロールに全体の権限は入らない（DS-01 5.1）ため、全体の区分は
  # どれかのロールが持つときだけ出す（表に出ない権限を作らない）
  def role_matrix(roles)
    held = roles.flat_map(&:permissions).to_set
    groups = Access::Rules.permission_groups.filter_map do |group, perms|
      next if group == "global" && perms.none? { held.include?(_1) }

      { key: group, label: t("access.permission_groups.#{group}"),
        permissions: perms.map { { code: _1, label: t("access.permissions.#{_1}") } } }
    end
    roles = roles.map do |r|
      { code: r.code, name: Localized.pick(r.name_ja, r.name_en), active: r.active, permissions: r.permissions,
        flags: [ (t("studies.show.site_scoped") if r.site_scoped), (t("studies.show.unblinded") unless r.blinded),
                 (t("studies.show.inactive") unless r.active) ].compact }
    end
    { roles:, permission_groups: groups }
  end

  # 本番環境のほかでは、試験と一緒に UAT 用の施設を作ることを示す（DS-04 3.1）
  def uat_sites_note = t("studies.new.uat_sites", first: Studies::Create::UAT_SITES.first, last: Studies::Create::UAT_SITES.last)

  # 施設に限った付与の人には版の詳細へのリンクを付けない（開けないため。DS-03 11 章）
  def version_link(version) = version && { label: version.label, url: (study_version_path(study_id, version.label) if study_wide?) }

  # 試験の各画面への入口（権限に応じて）
  def study_links
    links = []
    links << [ :subjects, t("studies.show.subjects"), subjects_path(study_id) ] if can?("data.view")
    links << [ :versions, t("study_build.versions.title_short"), study_wide? ? study_versions_path(study_id) : study_crf_overview_path(study_id) ]
    links << [ :import, t("study_build.import.title_short"), new_spec_import_path(study_id) ] if can?("spec.define")
    links << [ :protocols, t("protocol_documents.title_short"), protocol_documents_path(study_id) ]
    links << [ :sites, t("sites.index.title_short"), study_sites_path(study_id) ]
    links << [ :check_runs, t("checks.runs.link"), study_check_runs_path(study_id) ] if Sites::Visibility.all_sites?(request_ctx, study_id)
    links << [ :members, t("members.link"), study_members_path(study_id) ] if can?("user.manage")
    links.map { |key, label, url| { key:, label:, url: } }
  end

  def require_create
    Access::Policy.authorize!(request_ctx, "study.create")
    true
  rescue ServiceError
    head(:forbidden)
    false
  end
end
