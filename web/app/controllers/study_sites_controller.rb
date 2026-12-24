# frozen_string_literal: true

# 試験の施設（DS-04 8 章）: 一覧（study.read。施設を限った付与ではその施設の行だけ）と CSV・Excel の書き出し、
# 施設の詳細・属性（施設名・医療機関コードを含む）の変更・状態の変更（site.manage）、個別の追加（site.manage。一括と同じ照合で、
# 準備中で追加。施設番号は自動の連番）。変更理由は登録再開・終了・中止だけ求める（2026-12-16 のユーザーの決定）。
# 一覧の入力の形（確認の印と状態）の確かめと適用は SiteListEditsController
class StudySitesController < ApplicationController
  include StudyPage

  before_action(only: %i[index show]) { require_study_permission("study.read") }
  before_action(only: %i[new create update status destroy institutions]) { require_study_permission("site.manage") }
  before_action { @nav_active = "sites" }

  BOOLEAN = ActiveModel::Type::Boolean.new
  EDITABLE = [ :site_code, :institution_code, :name_ja, :name_en, *StudySite::CHECKS, :timezone ].freeze

  def index
    within_read_scope([ study_id ]) do
      load_list
      respond_to do |format|
        format.html { render inertia: "StudySites/Index", props: index_props }
        format.csv { send_data Sites::Sheet.csv(Sites::Sheet.rows_for(@sites)), type: "text/csv; charset=utf-8", filename: export_name("csv") }
        format.xlsx { send_data Sites::Sheet.xlsx(Sites::Sheet.rows_for(@sites)), type: Mime[:xlsx].to_s, filename: export_name("xlsx") }
      end
    end
  end

  def show
    within_read_scope([ study_id ]) do
      load_site or next head(:not_found)
      render inertia: "StudySites/Show", props: show_props
    end
  end

  def new
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      render inertia: "StudySites/New", props: {
        study: { id: @study.id, oid: @study.oid }, defaults: { timezone: StudySite::DEFAULT_TIMEZONE },
        next_site_code: StudySite.next_site_code(StudySite.where(study_id:).pluck(:site_code).to_set),
        directory: Institutions::Directory.current&.then do |d|
          { code_as_of: d.code_as_of.iso8601, name_en_as_of: d.name_en_as_of&.iso8601, sources: Institutions::Directory.sources }
        end,
        urls: { create: study_sites_path(study_id), list: study_sites_path(study_id), institutions: study_site_institutions_path(study_id) }
      }
    end
  end

  # 施設名の補完の候補（医療機関の辞書。DS-04 21.3）。辞書は候補を示すだけで、選んだ値は追加の画面の欄に入るだけ
  def institutions
    within_read_scope([ study_id ]) { render json: { items: Institutions::Directory.search(params[:q].to_s.first(100)) } }
  end

  def create
    form = params.permit(:institution_code, :name_ja, :name_en, *StudySite::CHECKS, :timezone).to_h
    row = { "institution_code" => form["institution_code"],
            "name" => { "ja" => form["name_ja"], "en" => form["name_en"] }, "timezone" => form["timezone"],
            **StudySite::CHECKS.to_h { [ _1, BOOLEAN.cast(form[_1]) == true ] } }
    result = Sites::AddStudySite.call(request_ctx, study: study_id, row:)
    if result.success?
      ss, warnings = result.value
      flash[:alert] = warnings.map(&:message).join(" ") if warnings.any?
      # 追加したら施設一覧へ戻る（2026-12-18 のユーザーの依頼。続けて追加・確かめができる。前は追加した施設の詳細の画面）
      return redirect_to(study_sites_path(study_id), notice: t("sites.add.added", site: ss.site_code))
    end

    back_with_failure(result, new_study_site_path(study_id)) # 入力は画面に残る
  end

  def update
    p = params.permit(:lock_version, *EDITABLE)
    result = Sites::UpdateStudySite.call(request_ctx, study: study_id, study_site: params[:id], lock_version: p[:lock_version],
                                                      attrs: p.slice(*EDITABLE).to_h)
    finish(result, t("sites.edit.updated"))
  end

  def status
    p = params.permit(:lock_version, :to, :reason)
    result = Sites::ChangeStatus.call(request_ctx, study: study_id, study_site: params[:id], lock_version: p[:lock_version],
                                                   to: p[:to], reason: p[:reason])
    finish(result, t("sites.status.changed", status: t("sites.statuses.#{p[:to]}", default: p[:to].to_s)))
  end

  # 施設の削除（DS-04 決定 11）: 消したら一覧へ、消せなければ詳細へ戻す
  def destroy
    p = params.permit(:lock_version, :reason)
    result = Sites::DeleteStudySite.call(request_ctx, study: study_id, study_site: params[:id], lock_version: p[:lock_version],
                                                      reason: p[:reason])
    return redirect_to(study_sites_path(study_id), notice: t("sites.delete.deleted", site: result.value.site_code)) if result.success?

    back_with_failure(result, study_site_path(study_id, params[:id]))
  end

  private

  # 失敗は元の画面へ（入力は画面に残る。lock_version は開いた時のままのため、ほかの人の変更の後は開き直すまで送れない）
  def finish(result, notice) = redirect_result(result, study_site_path(study_id, params[:id])) { notice }

  def index_props
    { study: { id: @study.id, oid: @study.oid },
      sites: @sites.map do |ss|
        { id: ss.id, site_code: ss.site_code, url: study_site_path(study_id, ss.id), name: ss.display_name, institution_code: ss.institution_code,
          status: t("sites.statuses.#{ss.status}"), status_code: ss.status, **Sites::Status.checks_of(ss),
          pi: @pi_sites.include?(ss.site_id) ? t("sites.index.pi_yes") : t("sites.index.pi_no"),
          subjects: @subjects[ss.id] || 0, open_queries: @open_queries[ss.id] || 0, edit: (list_edit_props(ss) if @can_manage) }
      end,
      limited: !@all_sites,
      pending_requests: (t("sites.index.pending_requests", count: @pending_requests) if @pending_requests.positive?),
      urls: { new: (new_study_site_path(study_id) if @can_manage), import: (new_site_import_path(study_id) if @can_manage),
              list_edit: (plan_site_list_edit_path(study_id) if @can_manage),
              requests: (change_requests_path(study_id) if @all_sites),
              csv: study_sites_path(study_id, format: :csv), xlsx: study_sites_path(study_id, format: :xlsx) } }
  end

  # 一覧の入力の形の欄: 確認の印は終了・中止の施設では変えられない。状態は今の状態と、そこから移れる状態（4.1）
  def list_edit_props(ss)
    { checks: !ss.closed? && !ss.cancelled?,
      statuses: [ ss.status, *StudySite::TRANSITIONS.fetch(ss.status) ].map { { value: _1, label: t("sites.statuses.#{_1}") } } }
  end

  def show_props
    ss = @site
    info = { site_code: ss.site_code, name: [ ss.name_ja, ss.name_en.presence ].compact.join(" / "),
             institution_code: ss.institution_code, status: t("sites.statuses.#{ss.status}"), status_code: ss.status,
             status_changed: t("sites.show.status_changed", at: l(ss.status_changed_at, format: :long), by: ss.status_changer&.display_name || "-"),
             **Sites::Status.checks_of(ss), timezone: ss.timezone, pi: @has_pi ? t("sites.index.pi_yes") : t("sites.index.pi_no"), subjects: @subjects,
             open_queries: @open_queries }
    manage = if @can_manage && !ss.closed?
               { lock_version: ss.lock_version, site_code_editable: ss.pending?, editable: !ss.cancelled?, # 中止の間は戻すだけ
                 values: { site_code: ss.site_code, institution_code: ss.institution_code, name_ja: ss.name_ja, name_en: ss.name_en.to_s,
                           **Sites::Status.checks_of(ss), timezone: ss.timezone },
                 transitions: @transitions.map do |to, missing|
                   { to:, label: t("sites.statuses.#{to}"), ready: missing.empty?,
                     reason_required: StudySite.reason_required?(ss.status, to),
                     message: missing.empty? ? t("sites.status.ready") : Sites::Status.message(missing, from: ss.status, to:) }
                 end,
                 urls: { status: study_site_status_path(study_id, ss.id), update: study_site_path(study_id, ss.id) },
                 delete: delete_props(ss) }
    end
    { study: { id: @study.id, oid: @study.oid }, site: info, manage:, closed: ss.closed?, cancelled: ss.cancelled?,
      urls: { list: study_sites_path(study_id) } }
  end

  # 施設の削除の欄（準備中の施設だけ出す。DS-04 決定 11）: 消せないとき（付与の記録がある）はその理由
  def delete_props(ss)
    return nil unless ss.pending?

    blocker = Sites::DeleteStudySite.blocker(ss)
    { url: study_site_path(study_id, ss.id), lock_version: ss.lock_version,
      blocked: blocker && t("sites.delete.blocked.#{blocker}") }
  end

  def load_list
    @study = Study.find(study_id)
    allowed = Sites::Visibility.site_ids(request_ctx, study_id)
    rel = StudySite.where(study_id:).order(:site_code)
    rel = rel.where(site_id: allowed) if allowed
    @sites = rel.to_a
    @all_sites = allowed.nil?
    @subjects = Sites::ListView.subject_counts(study_id)
    @open_queries = Sites::ListView.open_query_counts(study_id)
    @pi_sites = Sites::ListView.pi_site_ids(study_id)
    @pending_requests = @all_sites ? ChangeRequest.pending.where(study_id:).count : 0
    @can_manage = can?("site.manage")
  end

  # 施設を限った付与では、その施設だけ（ほかの施設は 404）
  def load_site
    @study = Study.find(study_id)
    @site = StudySite.includes(:status_changer).find_by(study_id:, id: params[:id]) or return false
    allowed = Sites::Visibility.site_ids(request_ctx, study_id)
    return false if allowed && !allowed.include?(@site.site_id)

    @subjects = Sites::ListView.subject_counts(study_id)[@site.id] || 0
    @open_queries = Sites::ListView.open_query_counts(study_id)[@site.id] || 0
    @has_pi = Sites::Status.pi?(study_id, @site.site_id)
    @can_manage = can?("site.manage")
    @transitions = StudySite::TRANSITIONS.fetch(@site.status).to_h do |to|
      [ to, Sites::Status.missing(study: @study, site_id: @site.site_id, study_site: @site, from: @site.status, to:,
                                  checks: Sites::Status.checks_of(@site)) ]
    end
    true
  end

  def export_name(ext) = "#{@study.oid}_sites_#{Time.current.utc.strftime('%Y%m%dT%H%M%SZ')}.#{ext}"
end
