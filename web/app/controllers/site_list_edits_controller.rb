# frozen_string_literal: true

# 施設一覧の入力の形（DS-04 8 章。2026-12-16 のユーザーの決定）。site.manage
#
# 1. plan    … 一覧で変えた行（確認の印と状態だけ）を、一括取り込みと同じ照合（Sites::BulkPlan）にかけ、同じ確かめの画面
#               （SiteImports/Plan）に差分・エラー・警告・件数を出す（何も保存しない）。行は署名付きの値で画面に持たせる（30 分）
# 2. create  … 適用（Sites::ApplyBulk。経路は list。変更理由は登録再開・終了・中止・中止から戻すの行があるときだけ）
#
# 受け取るのは、一覧に出る試験の既存の施設（study_sites.id）の確認の印と状態だけ。施設の追加・ほかの項目は受け取らない
class SiteListEditsController < ApplicationController
  include StudyPage
  include SitePlanProps

  before_action { require_study_permission("site.manage") }
  before_action { @nav_active = "sites" }

  TOKEN_PURPOSE = :site_list_edit
  TOKEN_EXPIRES_IN = 30.minutes
  FIELDS = [ *StudySite::CHECKS, "status" ].freeze

  def plan
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      rows = list_rows
      next redirect_to(study_sites_path(study_id), alert: t("sites.list_edit.invalid")) unless rows

      build_plan(rows)
      render inertia: "SiteImports/Plan", props: plan_props
    end
  end

  def create
    data = verifier.verified(params[:token].to_s, purpose: TOKEN_PURPOSE)
    return redirect_to(study_sites_path(study_id), alert: t("sites.list_edit.expired")) unless data.is_a?(Hash) && data["study"] == study_id

    result = Sites::ApplyBulk.call(request_ctx, study: study_id, rows: data["rows"], change_reason: params[:change_reason].to_s,
                                                plan_digest: params[:plan_digest], source: { "kind" => "list" })
    if result.success?
      summary = result.value.summary.map { |k, n| "#{t("sites.summary.#{k}")} #{n}" }.join(t("sites.list_separator"))
      return redirect_to(study_sites_path(study_id), notice: t("sites.list_edit.applied", summary:))
    end

    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      build_plan(data["rows"])
      flash.now[:alert] = result.message
      render inertia: "SiteImports/Plan", status: :unprocessable_content, props: plan_props
    end
  end

  private

  # 送られた行を BulkPlan の行（施設番号と、送られた確認の印・状態）にする。一覧に出ない施設・同じ施設の 2 行・空は nil
  # （確認の印・状態の値の形は BulkPlan が確かめる）
  def list_rows
    raw = params.permit(rows: [ :id, *FIELDS ]).to_h.fetch("rows", [])
    raw = raw.values if raw.is_a?(Hash) # フォームの rows[0][id] の形
    return nil if raw.empty? || raw.size > Sites::BulkPlan::MAX_ROWS

    sites = visible_sites(raw.map { _1["id"].to_i })
    rows = raw.map do |r|
      ss = sites[r["id"].to_i] or return nil
      { "site" => ss.site_code, **r.slice(*FIELDS) }
    end
    rows.uniq { _1["site"] }.size == rows.size ? rows : nil
  end

  def visible_sites(ids)
    allowed = Sites::Visibility.site_ids(request_ctx, study_id)
    rel = StudySite.where(study_id:, id: ids)
    rel = rel.where(site_id: allowed) if allowed
    rel.index_by(&:id)
  end

  def plan_props
    sites = @rows.map { _1["site"] }
    { study: { id: @study.id, oid: @study.oid }, info: nil,
      plan: site_plan_props(@plan, row_sites: sites), applicable: @plan.applicable?, reason_required: @plan.reason_required?,
      token: @token, plan_digest: @plan.digest,
      urls: { apply: site_list_edit_path(study_id), back: study_sites_path(study_id) } }
  end

  def build_plan(rows)
    @rows = rows
    @plan = Sites::BulkPlan.build(request_ctx, study: study_id, rows:)
    @token = verifier.generate({ "study" => study_id, "rows" => rows }, purpose: TOKEN_PURPOSE, expires_in: TOKEN_EXPIRES_IN)
  end

  def verifier = Rails.application.message_verifier(TOKEN_PURPOSE)
end
