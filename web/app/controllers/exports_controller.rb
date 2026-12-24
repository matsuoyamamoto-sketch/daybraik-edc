# frozen_string_literal: true

# 出力の画面（DS-12 7 章。2026-12-13 のユーザーの決定で試験のサイドバーに 1 つの画面）: 上で種類・形式・条件を選んで依頼し、
# 下に自分の依頼の一覧（状態・抽出時点・期限・ファイル）とダウンロード。依頼した本人だけが完了から 7 日までダウンロードできる（決定 8）。
# ダウンロードは DB の export_download が本人・期限・権限を確かめ、アクセスログ export_download を残してキーを返す。
# S3 なら 5 分の署名付き URL に移し、手元のフォルダならアプリがファイルを返す（StoredFiles）。
# 記録の出力（15-6。2026-12-16 のユーザーの決定）: 種類ごとに画面で見られる権限で依頼できるので、どれかの種類を依頼できる人が開ける
# （施設を限った付与の人は、その施設のクエリ・逸脱・署名と版の履歴）。監査証跡の画面の「出力」も、ここへ依頼する
class ExportsController < InertiaController
  include StudyPage
  include ExportJobPages

  before_action { @nav_active = "exports" }
  before_action { allowed_kinds.any? || require_permission_or_head("export.blinded") }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      jobs = export_jobs(study_id, ->(id, name) { export_file_path(study_id, id, name) }, ->(id) { export_password_path(study_id, id) })
      all_sites = Exports::JobsView.sites(study_id).map { |code, ja, en| { value: code, label: "#{code} #{Localized.pick(ja, en)}" } }
      render inertia: "Exports/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        kinds: allowed_kinds.map { kind_props(_1, all_sites) },
        encodings: Exports::Settings::ENCODINGS.map { { value: _1, label: t("exports.encodings.#{_1}") } },
        langs: Exports::Settings::LANGS.map { { value: _1, label: t("exports.langs.#{_1}") } },
        defaults: { label_lang: Current.actor.locale.to_s == "en" ? "en" : "ja", encoding: "utf8" },
        dummy: Exports::Request::DUMMY.to_h { |k, (default, range)| [ k, { default:, min: range.min, max: range.max } ] }
                                      .merge("seed_max" => Exports::Request::SEED_MAX),
        key_open: allowed_kinds.include?("data") && Exports::JobsView.key_open?(study_id),
        jobs:,
        poll: jobs.any? { %w[queued recording].include?(_1[:status]) },
        urls: { create: exports_path(study_id) }
      }
    end
  end

  def create
    result = Exports::Request.call(request_ctx, study: study_id, kind: params[:kind], formats: params[:formats],
                                                options: export_request_options, include_identifiable: params[:include_identifiable])
    return redirect_failure(result, exports_path(study_id)) if result.failure?

    redirect_to exports_path(study_id), notice: t("exports.requested", number: result.value[:number])
  end

  def download = send_export_file([ study_id ], exports_path(study_id))
  def password = render_export_password([ study_id ])

  private

  def allowed_kinds = @allowed_kinds ||= Exports::Request.allowed_kinds(request_ctx, study_id)

  # 種類ごとの選択肢: 形式・条件の欄（sites・cutoff・period など）・施設の選択肢（施設を限った付与なら、その施設だけ）・identifiable
  def kind_props(kind, all_sites)
    d = Exports::Request::KINDS.fetch(kind)
    fields = d[:options] - %w[label_lang encoding]
    fields = (fields - Audit::Search::AUDIT_FILTERS - Audit::Search::ACCESS_FILTERS) + [ "period" ] if d[:filters] # 出力の画面は期間だけ
    {
      value: kind, label: t("exports.kinds.#{kind}"), help: t("exports.kind_help.#{kind}"),
      formats: d[:formats].map { { value: _1, label: t("exports.formats.#{_1}") } }, required: d[:required],
      record: Exports::Request::RECORDS.include?(kind), fields:,
      sites: d[:sites] ? site_options(d[:permission], all_sites) : [],
      identifiable: d[:identifiable] == true && can?("export.identifiable")
    }
  end

  def site_options(permission, all_sites)
    ids = Sites::Visibility.site_ids(request_ctx, study_id, permission)
    return all_sites if ids.nil?

    codes = StudySite.where(study_id:, site_id: ids).pluck(:site_code)
    all_sites.select { codes.include?(_1[:value]) }
  end

  # 画面の状態の分け方（spec が呼ぶ）
  def job_status(r) = export_job_status(r)
end
