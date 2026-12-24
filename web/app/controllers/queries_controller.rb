# frozen_string_literal: true

# クエリ（DS-07 11 章。画面は React・Mantine）: 一覧（絞り込み・CSV）、やりとりのパネル（JSON。フォーム入力の項目の印と一覧の行の
# 両方から開く。決定 13）、手動クエリの発行（その施設の query.raise）、やりとりの追記（回答・再質問・クローズ・「データは正しい」・
# 取り消し）。閲覧は query.read（施設を限った付与ではその施設のクエリだけ）。
# 発行・追記の後は、送った画面（return_to。この試験の画面の URL だけ）へ戻す
class QueriesController < InertiaController
  include QueryPages
  include ViewLog

  before_action { @nav_active = "queries" }
  before_action(only: %i[index threads stats]) { require_permission_or_head("query.read") }

  def index
    csv = nil
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      view = Queries::View.new(request_ctx, @study)
      next csv = send_csv(view) if request.format.csv?

      render inertia: "Queries/Index", props: index_props(view)
    end
    write_view("query_csv", subject_ids: csv.map { _1[:subject_id] }, filters: { conditions: csv_conditions, rows: csv.size }) if csv
  end

  # やりとりのパネル（JSON）: id か、項目（form_instance_id・group・row・item）
  def threads
    shown = []
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      view = Queries::View.new(request_ctx, @study)
      shown = if params[:id].present?
                view.threads(ids: [ params[:id] ])
      else
                view.threads(target: params.permit(:form_instance_id, :group, :row, :item).to_h.symbolize_keys)
      end
      render json: { threads: shown }
    end
    key = params[:id].present? ? "query/#{params[:id]}" : params.values_at(:form_instance_id, :group, :row, :item).join("/")
    log_thread_view(key:, subject_ids: shown.map { _1[:subject_id] }, forms: shown.map { "#{_1[:event_oid]}/#{_1[:form_oid]}" },
                    filters: { queries: shown.map { _1[:label] } })
  end

  # 集計（DS-07 10 章、7.3）: 1〜2 個の区分での件数、施設ごとの回答までの日数・再質問、AI の下書きの採用率と却下の理由
  def stats
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      sites = Sites::Visibility.site_ids(request_ctx, study_id, "query.read")
      stats = Queries::Stats.new(study_id, sites)
      group_by = (params[:group_by].to_s.split(",") & Queries::Stats::GROUPS.keys).first(2).presence || %w[site status]
      status = params[:status].presence || "open,answered"
      render inertia: "Queries/Stats", props: {
        study: { id: @study.id, oid: @study.oid }, tabs: query_tabs("stats"),
        filters: { group_by: group_by.join(","), status: },
        options: { groups: Queries::Stats::GROUPS.keys.map { { value: _1, label: t("queries.stats.groups.#{_1}") } },
                   statuses: status_options },
        groups: { keys: group_by.map { { key: _1, label: t("queries.stats.groups.#{_1}") } },
                  rows: stats.count_by(group_by, statuses: status == "all" ? nil : status.split(",")).map { stats_row(_1) } },
        sites: stats.sites,
        drafts: (can?("query.approve_draft") || can?("query.draft")) ? { counts: stats.drafts, reject_reasons: stats.reject_reasons(limit: 20) } : nil,
        urls: { stats: query_stats_path(study_id) }
      }
    end
  end

  # 手動クエリ・直した下書きの文面の確かめ（相対日・盲検語の警告。DS-07 8 章）。出す前に画面が呼ぶ（出すときもサーバが確かめる）
  def check_text
    return head(:not_found) unless can?("query.raise") || can?("query.approve_draft")

    within_read_scope([ study_id ]) do
      study = Study.find(study_id)
      version = DataCapture::Definition.current_version(study_id)
      warnings = Queries::TextCheck.warnings(study, version && DataCapture::Definition.for_version(version), params[:text].to_s)
      render json: { warnings: warnings.map { { code: _1, message: t("queries.warnings.#{_1}") } } }
    end
  end

  def create
    result = Queries::Raise.call(request_ctx, study: study_id, form_instance: params[:form_instance_id], group: params[:group],
                                              row: params[:row], item: params[:item], text: params[:text], check: params[:check],
                                              confirm_warnings: params[:confirm_warnings])
    if result.success?
      after_thread_action
      return redirect_to(return_to, notice: t("queries.raised", label: result.value.label))
    end

    back_with_failure(result, return_to)
  end

  def respond
    result = Queries::Respond.call(request_ctx, study: study_id, query: params[:id], action: params[:kind], body: params[:body])
    if result.success?
      after_thread_action
      return redirect_to(return_to, notice: t("queries.done.#{params[:kind]}", label: result.value.label))
    end

    back_with_failure(result, return_to)
  end

  private

  def status_options
    [ [ "open", t("queries.filters.open") ], [ "answered", t("queries.filters.answered") ],
      [ "open,answered", t("queries.filters.unresolved") ], [ "closed,cancelled", t("queries.filters.closed") ],
      [ "all", t("queries.filters.all") ] ].map { { value: _1, label: _2 } }
  end

  # 区分の値を画面の文にする（状態・発行元・経過日数・フォームの名前。チェックのない手動クエリは「なし」）
  def stats_row(row)
    labels = row["keys"].to_h do |key, value|
      label = case key
      when "status" then t("queries.statuses.#{value}")
      when "origin" then t("queries.origins.#{value}")
      when "age_bucket" then t("queries.stats.age_buckets.#{value}")
      when "form" then form_names[value] || value
      else value || t("queries.stats.none")
      end
      [ key, label ]
    end
    { labels:, count: row["count"] }
  end

  def form_names
    @form_names ||= begin
      version = DataCapture::Definition.current_version(study_id)
      defn = version && DataCapture::Definition.for_version(version)
      (defn&.spec&.dig("forms") || []).to_h { [ _1["oid"], DataCapture::Presenter.text(_1["name"]) || _1["oid"] ] }
    end
  end

  def filters
    status = params[:status].presence
    status = default_status if status.nil?
    { status: status == "all" ? [] : status.split(","), site: params[:site].presence, origin: params[:origin].presence&.split(","),
      form: params[:form].presence, subject: params[:subject].presence, min_age: params[:min_age].presence }
  end

  # 初めの絞り込み: 発行者側（query.raise）は確認待ち（回答済み）、施設は未回答
  def default_status = can?("query.raise") ? "answered" : "open"

  def index_props(view)
    f = filters
    version = DataCapture::Definition.current_version(study_id)
    defn = version && DataCapture::Definition.for_version(version)
    {
      study: { id: @study.id, oid: @study.oid }, tabs: query_tabs("list"),
      filters: { status: params[:status].presence || default_status, site: f[:site], origin: params[:origin].presence, form: f[:form],
                 subject: f[:subject], min_age: f[:min_age] }.compact,
      options: {
        statuses: status_options,
        sites: visible_sites(view).map { { value: _1.site_code, label: "#{_1.site_code} #{_1.display_name}" } },
        origins: Query::ORIGINS.map { { value: _1, label: t("queries.origins.#{_1}") } },
        forms: defn ? (defn.spec["forms"] || []).map { { value: _1["oid"], label: DataCapture::Presenter.text(_1["name"]) || _1["oid"] } } : []
      },
      list: view.list(f, page: params[:page]),
      open_query: Integer(params[:query].to_s, exception: false),
      urls: { index: queries_path(study_id), csv: queries_path(study_id, format: :csv, **request.query_parameters.except("page", "query")),
               threads: query_threads_path(study_id) }
    }
  end

  def visible_sites(view)
    ids = view.site_ids
    rel = StudySite.where(study_id:).selectable.order(:site_code)
    ids ? rel.where(site_id: ids) : rel
  end

  CSV_KEYS = %i[label number subject_no site_code event form item row origin_label status_label age_days raised_at answered_at closed_at
                check text].freeze

  # 閲覧の記録に残す CSV の絞り込み（指定したものだけ）
  def csv_conditions = filters.compact_blank.presence

  # 送った行を返す（閲覧の記録に使う）
  def send_csv(view)
    rows = view.csv_rows(filters)
    header = CSV_KEYS.map { t("queries.csv.#{_1}") }
    body = CsvText.generate([ header ] + rows.map { |r| CSV_KEYS.map { r[_1] } })
    send_data body, type: "text/csv; charset=utf-8", filename: "queries_#{@study.oid}_#{Time.current.strftime('%Y%m%d')}.csv"
    rows
  end
end
