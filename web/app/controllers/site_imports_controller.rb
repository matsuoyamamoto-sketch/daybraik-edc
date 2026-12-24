# frozen_string_literal: true

# 施設の一括取り込み（DS-04 6 章、8 章）。試験の site.manage
#
# 1. new      … テンプレート（CSV・Excel）の取得と、ファイルのアップロード
# 2. plan     … ファイルを読み（Sites::ImportFile）、差分・エラー・警告・件数を表示する（何も保存しない。ファイルも保存しない）。
#                読んだ行・ファイル名・SHA-256 は署名付きの値で画面に持たせる（30 分で期限切れ。改ざんすると適用できない）
# 3. create   … 適用（変更理由は登録再開・終了・中止の行があるときだけ。2026-12-16）。同じ行から plan を計算し直し、
#                確かめた plan_digest と同じなら書く（Sites::ApplyBulk）
class SiteImportsController < ApplicationController
  include StudyPage
  include SitePlanProps

  before_action { require_study_permission("site.manage") }
  before_action { @nav_active = "sites" }

  TOKEN_PURPOSE = :site_import
  TOKEN_EXPIRES_IN = 30.minutes

  def new
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      render inertia: "SiteImports/New", props: new_props
    end
  end

  def template
    respond_to do |format|
      format.csv { send_data Sites::Sheet.csv([]), type: "text/csv; charset=utf-8", filename: "sites_template.csv" }
      format.xlsx { send_data Sites::Sheet.xlsx([], template: true), type: Mime[:xlsx].to_s, filename: "sites_template.xlsx" }
    end
  end

  def plan
    file = params[:site_file]
    return redirect_to(new_site_import_path(study_id), alert: t("sites.import.no_file")) unless file.respond_to?(:read)

    read = Sites::ImportFile.read(file_name: file.original_filename, bytes: file.read(Sites::ImportFile::MAX_BYTES + 1))
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      if read.errors.any? # 読めないファイルはエラーの一覧を入力の画面に（URL は plan のため、再読み込みでは入力の画面に戻る）
        flash.now[:alert] = t("sites.import.file_errors")
        next render(inertia: "SiteImports/New", status: :unprocessable_content,
                    props: new_props(read.errors.map { { path: _1.path, message: _1.message } }))
      end
      build_plan(file_info(read), read.rows)
      render inertia: "SiteImports/Plan", props: plan_props
    end
  end

  def create
    data = verifier.verified(params[:token].to_s, purpose: TOKEN_PURPOSE)
    return redirect_to(new_site_import_path(study_id), alert: t("sites.import.expired")) unless data.is_a?(Hash) && data["study"] == study_id

    reason = params[:change_reason].to_s
    source = { "kind" => data["format"], "file_name" => data["file_name"], "file_sha256" => data["sha256"] }
    result = Sites::ApplyBulk.call(request_ctx, study: study_id, rows: data["rows"], change_reason: reason,
                                                plan_digest: params[:plan_digest], source:)
    if result.success?
      summary = result.value.summary.map { |k, n| "#{t("sites.summary.#{k}")} #{n}" }.join(t("sites.list_separator"))
      return redirect_to(study_sites_path(study_id), notice: t("sites.import.applied", summary:))
    end

    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      build_plan(data.slice("format", "file_name", "sha256"), data["rows"])
      flash.now[:alert] = result.message
      render inertia: "SiteImports/Plan", status: :unprocessable_content, props: plan_props
    end
  end

  private

  def new_props(file_errors = [])
    { study: { id: @study.id, oid: @study.oid }, rules: Array(t("sites.import.rules")), file_errors:,
      urls: { plan: plan_site_import_path(study_id), template_csv: site_import_template_path(study_id, format: :csv),
              template_xlsx: site_import_template_path(study_id, format: :xlsx), export_xlsx: study_sites_path(study_id, format: :xlsx),
              list: study_sites_path(study_id) } }
  end

  def plan_props
    { study: { id: @study.id, oid: @study.oid }, info: @info.slice("file_name", "sha256"),
      plan: site_plan_props(@plan, line_offset: 2), applicable: @plan.applicable?, reason_required: @plan.reason_required?,
      token: @token, plan_digest: @plan.digest,
      urls: { apply: site_import_path(study_id), back: new_site_import_path(study_id) } }
  end

  def file_info(file) = { "format" => file.format, "file_name" => file.file_name, "sha256" => file.sha256_hex }

  def build_plan(info, rows)
    @info = info
    @plan = Sites::BulkPlan.build(request_ctx, study: study_id, rows:)
    @token = verifier.generate(info.merge("study" => study_id, "rows" => rows), purpose: TOKEN_PURPOSE, expires_in: TOKEN_EXPIRES_IN)
  end

  def verifier = Rails.application.message_verifier(TOKEN_PURPOSE)
end
