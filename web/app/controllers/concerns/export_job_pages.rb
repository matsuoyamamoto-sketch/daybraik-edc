# frozen_string_literal: true

# 出力の依頼の一覧・ダウンロード・依頼の欄（DS-12 7 章）。試験の出力の画面（ExportsController）と全体の監査証跡の画面の
# 「出力」のタブ（Admin::AuditTrailsController。試験 0。15-6）が使う。
# 監査証跡・アクセスログのタブの「出力」の窓（今の絞り込みのまま依頼する。DS-12 決定 18）の値も作る
module ExportJobPages
  extend ActiveSupport::Concern
  include Exports::Truthy
  include StoredFiles

  EXPORT_LIST_LIMIT = 50

  private

  # 自分の依頼の一覧（scope_id: 試験 ID、全体は 0）。file_url: ->(job_id, name) { URL }。password_url: ->(job_id) { URL }。unblinded: 割付群の出力（割付（非盲検）の画面。15-8）
  def export_jobs(scope_id, file_url, password_url, unblinded: false)
    Exports::JobsView.jobs(scope_id, Current.actor.id, EXPORT_LIST_LIMIT, unblinded:).map { export_job_props(_1, file_url, password_url) }
  end

  def export_job_props(r, file_url, password_url)
    options = JSON.parse(r["options"])
    status = export_job_status(r)
    files = status == "done" ? JSON.parse(r["files"].to_s.presence || "[]") : []
    {
      id: r["id"].to_i, number: r["number"], kind: r["kind"], kind_label: t("exports.kinds.#{r['kind']}", default: r["kind"]),
      formats: JSON.parse(r["formats"]).map { t("exports.formats.#{_1}", default: _1) },
      conditions: export_conditions(r["kind"], options, r["sites"]), identifiable: truthy(r["include_identifiable"]),
      status:, status_label: t("exports.statuses.#{status}"),
      requested_at: export_time_text(r["requested_at"]), snapshot_at: export_time_text(r["snapshot_at"], :seconds),
      elapsed: %w[queued recording].include?(status) ? r["elapsed"].to_i : nil, # 作成中の経過秒（画面が 1 秒ごとに進める）
      expires_at: export_time_text(r["expires_at"]),
      files: files.map { |f| # 置き場所は zip だけ（manifest.json と出力の記録は zip の中。決定 26）
        { name: f["name"], rows: f["rows"].to_i, bytes: f["bytes"].to_i, url: file_url.call(r["id"], f["name"]) }
      },
      # zip のパスワードの表示（7.7。ダミーデータにはない）。値は一覧に入れず、押したときだけ取りに行く
      password_url: (password_url.call(r["id"]) if status == "done" && Exports::Password.required?(r["kind"])),
      warnings: JSON.parse(r["warnings"].to_s.presence || "[]").size,
      error: r["error"]
    }
  end

  # 画面の状態: 処理待ち（running はトランザクションの外から見えない）・記録中（完了の記録の前。7.3）・完了・期限切れ・失敗
  def export_job_status(r)
    case r["status"]
    when "done" then r["audited_at"].nil? ? "recording" : (truthy(r["expired"]) ? "expired" : "done")
    when "failed" then "failed"
    else "queued"
    end
  end

  # 一覧の条件の文。施設は施設を選べる種類だけ、絞り込みは監査証跡・アクセスログだけ（15-6）
  def export_conditions(kind, options, sites)
    defn = Exports::Request::KINDS[kind] || {}
    parts = []
    parts << t("exports.langs.#{options['label_lang']}") if options["label_lang"]
    parts << t("exports.encodings.#{options['encoding']}") if options["encoding"]
    if options.key?("subjects")
      parts << t("exports.dummy_conditions", subjects: options["subjects"], sites: options["site_count"], rate: options["missing_rate"],
                                             seed: options["seed"])
    else
      if defn[:sites]
        codes = sites && JSON.parse(sites)
        parts << (codes.present? ? t("exports.sites_some", codes: codes.join(", ")) : t("exports.sites_all"))
      end
      Array(defn[:filters]).each do |key|
        parts << t("exports.filter_condition", label: t("exports.filters.#{key}"), value: options[key]) if options[key].present?
      end
      parts << t("exports.cutoff_condition", date: options["cutoff"]) if options["cutoff"]
      parts << t("exports.in_progress_condition") if options["include_in_progress"] == true
    end
    parts.join(t("exports.separator"))
  end

  def export_time_text(value, format = :long)
    value.present? ? helpers.local_time(value.is_a?(String) ? Time.zone.parse(value) : value, format:) : nil
  end

  # ダウンロード（DB の export_download が本人・期限・権限を確かめ、アクセスログ export_download を残してキーを返す）。
  # unblinded: 割付群の出力（割付（非盲検）の画面。15-8）は非盲検の接続で unblinded.export_download_assignments
  def send_export_file(studies, back, unblinded: false)
    id = params[:id].to_i
    name = params[:name].to_s
    key = if unblinded
      Db::Scope.unblinded(request_ctx, studies:) { |s| Exports::Download.unblinded_key(s.connection, id, name) }
    else
      Db::Scope.write(request_ctx, studies:) { Exports::Download.key(id, name) }
    end
    type = export_file_type(name)
    stored = Exports::Store.download(key, filename: name, type:) or return redirect_to(back, alert: t("exports.errors.file_missing"))

    send_stored(stored, filename: name, type:)
  rescue ActiveRecord::StatementInvalid => e
    se = Db::Errors.service_error(e) or raise
    redirect_to back, alert: se.message
  end

  # zip のパスワード（DS-12 7.7）。JSON で返す（ブラウザに残さない印はすべての応答に付く。ApplicationController#cache_no_store）
  def render_export_password(studies, unblinded: false)
    id = params[:id].to_i
    password = if unblinded
      Db::Scope.unblinded(request_ctx, studies:) { |s| Exports::PasswordView.unblinded(s.connection, id) }
    else
      Db::Scope.write(request_ctx, studies:) { Exports::PasswordView.call(id) }
    end
    render json: { password: }
  rescue ActiveRecord::StatementInvalid => e
    se = Db::Errors.service_error(e) or raise
    render json: { message: se.message }, status: :unprocessable_content
  end

  def export_file_type(name)
    { ".zip" => "application/zip", ".pdf" => "application/pdf" }.fetch(File.extname(name), "application/json")
  end

  # 依頼の条件（画面から受け取るキー）。監査証跡の画面の絞り込み（15-6）も
  def export_request_options
    params.fetch(:options, {}).permit(:label_lang, :encoding, :cutoff, :include_in_progress, :subjects, :site_count, :seed, :missing_rate,
                                      *Audit::Search::AUDIT_FILTERS, *Audit::Search::ACCESS_FILTERS, sites: []).to_h
  end

  # 監査証跡・アクセスログのタブの「出力」の窓（kind: audit_trail か access_log。url: 依頼の先）
  def audit_export_props(kind, url, identifiable:)
    {
      kind:, url:,
      formats: Exports::Request::RECORD_FORMATS.map { { value: _1, label: t("exports.formats.#{_1}") } },
      encodings: Exports::Settings::ENCODINGS.map { { value: _1, label: t("exports.encodings.#{_1}") } },
      langs: Exports::Settings::LANGS.map { { value: _1, label: t("exports.langs.#{_1}") } },
      defaults: { label_lang: Current.actor.locale.to_s == "en" ? "en" : "ja", encoding: "utf8" },
      can_identifiable: identifiable
    }
  end
end
