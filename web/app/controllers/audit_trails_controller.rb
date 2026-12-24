# frozen_string_literal: true

# 試験の監査証跡の画面（DS-12 8 章。audit.read。2026-12-13 のユーザーの決定で 1 つの画面にタブ）:
#   監査証跡・アクセスログ（検索は Audit::Search だけを通る。8.3 のアプリの規則。spec/lib/audit_read_rule_spec.rb）、
#   署名の検証の記録と「今すぐ検証する」（種類 manual。8.5）、MCP の plan の一覧（8.4）。
# 行を押すと右のパネルに詳しい内容（plan はパネルを開くときに JSON で読む）。
# 監査証跡・アクセスログのタブの「出力」は、今の絞り込みのまま出力の画面へ依頼する（DS-12 決定 18。15-6）
class AuditTrailsController < InertiaController
  include AuditPages
  include ExportJobPages

  PLAN_STATES = %w[active applied pending expired not_applicable all].freeze
  PLANS_PER_PAGE = 100
  VERIFICATIONS_PER_PAGE = 100
  CHANGES_MAX_CHARS = 20_000

  before_action { @nav_active = "audit" }
  before_action { require_permission_or_head("audit.read") }

  def index
    audit_search_page(:trail, scope_id: study_id, studies: [ study_id ], base: base_props("trail"),
                              defn: -> { (v = DataCapture::Definition.current_version(study_id)) && DataCapture::Definition.for_version(v) })
  end

  def access
    audit_search_page(:access, scope_id: study_id, studies: [ study_id ], base: base_props("access"))
  end

  def verifications
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      page = [ params[:page].to_i, 1 ].max
      total = Audit::TabsView.verification_count(study_id)
      rows = Audit::TabsView.verifications(study_id, limit: VERIFICATIONS_PER_PAGE, offset: (page - 1) * VERIFICATIONS_PER_PAGE)
      render inertia: "Audit/Verifications", props: base_props("verifications").merge(
        rows: rows.map { |id, kind, at, login, checked, mismatches, ids, result|
          { id:, kind:, kind_label: t("audit.verifications.kinds.#{kind}"), at: helpers.local_time(Time.zone.parse(at.to_s)),
            by: login, checked: checked.to_i, mismatches: mismatches.to_i, ids: ids.to_s.delete("{}").split(",").map(&:to_i),
            result:, result_label: t("audit.verifications.results.#{result}") }
        },
        list: { total:, page:, per_page: VERIFICATIONS_PER_PAGE },
        urls: { verify: audit_verifications_path(study_id), index: audit_verifications_path(study_id) }
      )
    end
  end

  def verify
    r = Signatures::Verify.manual(request_ctx, study_id)
    message = if r[:mismatches].zero?
                { notice: t("audit.verifications.done_match", checked: r[:checked]) }
    else
                { alert: t("audit.verifications.done_mismatch", checked: r[:checked], mismatches: r[:mismatches], ids: r[:ids].first(100).join(", ")) }
    end
    redirect_to audit_verifications_path(study_id), **message
  end

  def plans
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      filters = plan_filters
      rel = plan_scope(filters)
      page = [ params[:page].to_i, 1 ].max
      total = rel.count
      rows = rel.order(created_at: :desc, id: :desc).limit(PLANS_PER_PAGE).offset((page - 1) * PLANS_PER_PAGE)
                .select(:id, :number, :tool, :effect, :env, :applicable, :created_by, :created_at, :expires_at, :applied_at,
                        Arel.sql("jsonb_array_length(coalesce(validation -> 'errors', '[]')) AS error_count"),
                        Arel.sql("jsonb_array_length(coalesce(validation -> 'warnings', '[]')) AS warning_count"))
      logins = User.where(id: rows.map(&:created_by).uniq).pluck(:id, :login).to_h
      render inertia: "Audit/Plans", props: base_props("plans").merge(
        filters:, error: @plan_filter_error,
        options: { states: PLAN_STATES.map { { value: _1, label: t("audit.plans.states.#{_1}") } },
                   tools: Audit::TabsView.plan_tools,
                   users: member_logins(study_id) },
        rows: rows.map { plan_row(_1, logins) },
        list: { total:, page:, per_page: PLANS_PER_PAGE },
        urls: { index: audit_plans_path(study_id), plan: audit_plan_path(study_id, 0).sub(%r{/0\z}, "/:id") }
      )
    end
  end

  # plan の詳しい内容（パネル。JSON）: 検証の結果と計算した変更（長ければ先頭だけ）
  def plan
    within_read_scope([ study_id ]) do
      plan = McpPlan.find_by(study_id:, id: params[:id]) or next head(:not_found)
      validation = Audit::TabsView.plan_validation(plan.id)
      validation = JSON.parse(validation || "{}")
      text = JSON.pretty_generate(plan.plan_changes)
      render json: {
        plan: plan_row(plan, { plan.created_by => plan.creator&.login }).merge(
          client: plan.client, digest: plan.digest, request_id: plan.request_id, applied_request_id: plan.applied_request_id,
          expires_at: helpers.local_time(plan.expires_at),
          errors: Array(validation["errors"]).first(100), warnings: Array(validation["warnings"]).first(100),
          changes: text.first(CHANGES_MAX_CHARS), truncated: text.length > CHANGES_MAX_CHARS ? CHANGES_MAX_CHARS : nil
        )
      }
    end
  end

  private

  def base_props(active)
    @study ||= Db::Scope.active? ? Study.find(study_id) : within_read_scope([ study_id ]) { Study.find(study_id) }
    { scope: "study", study: { id: @study.id, oid: @study.oid }, tabs: audit_tabs(active),
      export: (if %w[trail access].include?(active)
                 audit_export_props(active == "trail" ? "audit_trail" : "access_log", exports_path(study_id),
                                    identifiable: active == "trail" && Access::Policy.allowed?(request_ctx, "export.identifiable", study: study_id))
               end) }
  end

  def audit_tabs(active)
    items = [ { key: "trail", label: t("audit.tabs.trail"), url: audit_trails_path(study_id) },
              { key: "access", label: t("audit.tabs.access"), url: audit_access_logs_path(study_id) },
              { key: "verifications", label: t("audit.tabs.verifications"), url: audit_verifications_path(study_id) },
              { key: "plans", label: t("audit.tabs.plans"), url: audit_plans_path(study_id) } ]
    { active:, items: }
  end

  # plan の一覧の条件。既定は「適用済み・有効期限内」の過去 30 日（DS-12 8.4）
  def plan_filters
    f = params.permit(:state, :tool, :creator, :from, :to, :number).to_h.transform_values { _1.to_s.strip }.reject { |_, v| v.empty? }
    f["state"] = "active" unless PLAN_STATES.include?(f["state"])
    f["from"] ||= (Time.current.in_time_zone(Current.actor.time_zone.presence || "Asia/Tokyo").to_date - 30).iso8601 unless params.key?(:from) || f["number"]
    %w[from to].each do |key|
      next unless f[key]
      next if f[key].match?(Audit::Search::DATE) && Date.valid_date?(*f[key].split("-").map(&:to_i))

      @plan_filter_error = t("audit.errors.date")
      f.delete(key)
    end
    f
  end

  def plan_scope(f)
    tz = Current.actor.time_zone.presence || "Asia/Tokyo"
    rel = McpPlan.where(study_id:)
    now = Time.current
    rel = case f["state"]
    when "active" then rel.where.not(applied_at: nil).or(rel.where(applied_at: nil, applicable: true).where("expires_at > ?", now))
    when "applied" then rel.where.not(applied_at: nil)
    when "pending" then rel.where(applied_at: nil, applicable: true).where("expires_at > ?", now)
    when "expired" then rel.where(applied_at: nil, applicable: true).where("expires_at <= ?", now)
    when "not_applicable" then rel.where(applied_at: nil, applicable: false)
    else rel
    end
    rel = rel.where(tool: f["tool"]) if f["tool"]
    rel = rel.where(number: f["number"]) if f["number"]
    rel = rel.where(created_by: User.where(login: f["creator"]).select(:id)) if f["creator"]
    rel = rel.where("created_at >= ?", Time.find_zone(tz).parse(f["from"]).beginning_of_day) if f["from"]
    rel = rel.where("created_at < ?", Time.find_zone(tz).parse(f["to"]).beginning_of_day + 1.day) if f["to"]
    rel
  end

  def plan_row(plan, logins)
    state = if plan.applied_at then "applied"
    elsif !plan.applicable then "not_applicable"
    elsif plan.expires_at > Time.current then "pending"
    else "expired"
    end
    { id: plan.id, number: plan.number, tool: plan.tool, effect: plan.effect, effect_label: t("audit.plans.effects.#{plan.effect}"),
      env: plan.env, creator: logins[plan.created_by], created_at: helpers.local_time(plan.created_at),
      applied_at: helpers.local_time(plan.applied_at), state:, state_label: t("audit.plans.states.#{state}"),
      error_count: plan.has_attribute?(:error_count) ? plan[:error_count].to_i : nil,
      warning_count: plan.has_attribute?(:warning_count) ? plan[:warning_count].to_i : nil }
  end
end
