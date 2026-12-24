# frozen_string_literal: true

# 監査証跡・アクセスログの検索の画面（DS-12 8.1〜8.3）。試験の画面（AuditTrailsController）と全体の画面
# （Admin::AuditTrailsController。試験 0）が使う。検索は必ず Audit::Search（DB の audit_search・access_log_search）を通り、
# 呼ぶたびにアクセスログ audit_view が残るため、書き込みの処理（Db::Scope.write）の中で行う。
# 「さらに読む」は同じ URL を JSON で呼ぶ（cursor = 続きの位置）。並びは新しい順が既定（2026-12-13 のユーザーの決定）
module AuditPages
  extend ActiveSupport::Concern

  ACCESS_EVENTS = %w[login_success login_failure logout session_timeout mfa_failure account_locked reauth_failure
                     permission_change data_read export_download export_password archive_download
                     unblinded_view emergency_unblind audit_view].freeze

  private

  # kind: :trail か :access。scope_id: 試験 ID（全体は 0）。studies: Db::Scope の試験。base: 画面ごとの値（タブ・URL など）
  def audit_search_page(kind, scope_id:, studies:, base:, defn: nil)
    filters = params.permit(*(kind == :trail ? Audit::Search::AUDIT_FILTERS : Audit::Search::ACCESS_FILTERS)).to_h
    desc = params[:order] != "asc"
    error = nil
    Db::Scope.write(request_ctx, studies:) do
      definition = defn&.call
      page = begin
        kind == :trail ? Audit::Search.audit(scope_id, filters:, cursor: params[:cursor], desc:) : Audit::Search.access(scope_id, filters:, cursor: params[:cursor], desc:)
      rescue Audit::Search::Invalid => e
        error = e.message
        Audit::Search::Page.new(rows: [], next_cursor: nil)
      end
      rows = page.rows.map { kind == :trail ? audit_row_props(_1, definition) : access_row_props(_1) }
      next render(json: { rows:, next_cursor: page.next_cursor, error: }) if request.format.json?

      options = kind == :trail ? trail_options(definition, scope_id) : access_options(scope_id)
      render inertia: kind == :trail ? "Audit/Trail" : "Audit/AccessLog",
             props: base.merge(filters: filters.merge("order" => desc ? "desc" : "asc"), options:, error:,
                               page: { rows:, next_cursor: page.next_cursor })
    end
  end

  def audit_row_props(row, defn)
    form = row["form_oid"] && defn&.form(row["form_oid"])
    item = row["item_oid"] && row["form_oid"] && defn&.item(row["form_oid"], row["item_oid"])
    event = row["event_oid"] && defn&.event(row["event_oid"])
    {
      seq: row["seq"], at: helpers.local_time(row["occurred_at"], format: :seconds), at_utc: row["occurred_at"]&.utc&.iso8601,
      actor: row["actor_login"], actor_name: row["actor_name"],
      channel: row["channel"], channel_label: t("audit.channels.#{row['channel']}", default: row["channel"]),
      origin: row["origin"], origin_label: t("audit.origins.#{row['origin']}", default: row["origin"]),
      action: row["action"], action_label: Audit.action_short_label(row["action"]), action_description: Audit.action_label(row["action"]),
      target_type: row["target_type"], target_ref: row["target_ref"], subject_no: row["subject_no"],
      event_oid: row["event_oid"], event: event && DataCapture::Presenter.text(event["name"]),
      form_oid: row["form_oid"], form: form && DataCapture::Presenter.text(form["name"]),
      item_oid: row["item_oid"], item: item && DataCapture::Presenter.text(item.spec["label"] || item.spec["name"]),
      row_no: row["row_no"], old_value: row["old_value"], new_value: row["new_value"], masked: row["masked"] == true,
      reason: row["reason"], request_id: row["request_id"], mcp_plan_id: row["mcp_plan_id"],
      test_role: row["test_role"] # テスト用の役の印（施設番号/ロールのコード。DS-01 5.7）
    }
  end

  def access_row_props(row)
    {
      id: row["id"], at: helpers.local_time(row["occurred_at"], format: :seconds), at_utc: row["occurred_at"]&.utc&.iso8601,
      event: row["event"], event_label: t("audit.events.#{row['event']}", default: row["event"]),
      actor: row["actor_login"], login_attempted: row["login_attempted"],
      channel: row["channel"], channel_label: t("audit.channels.#{row['channel']}", default: row["channel"]),
      tool: row["tool"], tool_label: row["tool"] && t("audit.tools.#{row['tool']}", default: row["tool"]),
      subjects: row["subject_nos"].to_s.split, forms: row["returned"].is_a?(Hash) ? Array(row["returned"]["forms"]) : [],
      filters: row["filters"], returned: row["returned"], request_id: row["request_id"],
      client_ip: row["client_ip"]&.to_s, user_agent: row["user_agent"]
    }
  end

  def trail_options(defn, scope_id)
    forms = defn ? defn.spec.fetch("forms", []).map { |f| { value: f["oid"], label: "#{DataCapture::Presenter.text(f['name'])}（#{f['oid']}）" } } : []
    items = defn ? defn.spec.fetch("forms", []).to_h do |f|
      [ f["oid"], defn.items_of(f["oid"]).map { |i| { value: i.oid, label: "#{DataCapture::Presenter.text(i.spec['label'] || i.spec['name'])}（#{i.oid}）" } }.uniq ]
    end : {}
    { forms:, items:, users: member_logins(scope_id) }
  end

  def access_options(scope_id)
    { events: ACCESS_EVENTS.map { { value: _1, label: t("audit.events.#{_1}") } }, users: member_logins(scope_id) }
  end

  # ユーザーの欄の候補（試験の付与のある人。全体は候補なし＝自由に入れる）
  def member_logins(scope_id)
    return [] if scope_id.zero?

    User.joins("JOIN role_assignments ra ON ra.user_id = users.id").where(ra: { study_id: scope_id }).distinct.order(:login).pluck(:login)
  end
end
