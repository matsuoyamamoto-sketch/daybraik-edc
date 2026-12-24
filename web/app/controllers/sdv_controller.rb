# frozen_string_literal: true

# SDV（DS-10 5 章。ユーザーの決定 2026-12-09: フォームの画面＋SDV の一覧）。一覧は sdv.record を持つ施設のフォーム
# （未了・一部・SDV 後に修正）。記録と取り消しはフォームの画面から（Inertia の POST。元のフォームの画面に戻る）。
# 一覧から開いたフォーム（return_to 付き）では、記録に成功したら一覧（同じ絞り込み・ページ）へ戻る（ユーザーの決定 2026-12-09）
class SdvController < InertiaController
  include ViewLog

  before_action { @nav_active = "sdv" }
  before_action(only: :index) { require_permission_or_head("sdv.record") }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      cfg = Signatures::Settings.for(study_id)
      filters = { status: params[:status].presence, site: params[:site].presence, q: params[:q].presence }
      worklist = cfg.sdv_enabled ? Sdv::Worklist.new(ctx: request_ctx, study_id:, filters:, page: params[:page]) : nil
      list = worklist&.call
      here = Sdv::ReturnTo.for_list(study_id, filters, params[:page])
      list&.fetch(:rows)&.each { _1[:href] = "#{_1[:href]}?#{{ return_to: here }.to_query}" } # フォームから一覧へ戻るため
      render inertia: "Sdv/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        settings: { enabled: cfg.sdv_enabled, full_first_subjects: cfg.full_first_subjects },
        filters: filters.compact,
        sites: sdv_sites(worklist&.site_ids),
        list:,
        urls: { index: sdv_records_path(study_id) }
      }
    end
  end

  # 記録（選んだ項目か、フォーム全体）
  def create
    ids = params[:scope] == "form" ? nil : Array(params[:item_data_ids])
    result = Sdv::Record.call(request_ctx, study: study_id, form_instance: params[:form_instance_id], item_data_ids: ids)
    finish(result, result.success? ? t("sdv.done", n: result.value) : nil, success_to: Sdv::ReturnTo.safe(study_id, params[:return_to]))
  end

  def revoke
    result = Sdv::Revoke.call(request_ctx, study: study_id, record: params[:record_id], reason: params[:reason])
    finish(result, t("sdv.revoked"))
  end

  private

  # 成功したら success_to（一覧から開いたときの一覧）か元の画面へ、失敗したら誤りを見せるため元の画面へ戻る
  def finish(result, notice, success_to: nil)
    redirect_with_errors(result, notice, back: safe_back, key: :sdv, success_to:) do
      code = result.details[:reason_code]
      code ? t("sdv.errors.#{code}", default: result.message) : result.message
    end
  end

  # 戻り先は同じ試験のフォームの画面だけ（開いたリダイレクトにしない）
  def safe_back = safe_back_to(sdv_records_path(study_id)) { _1.start_with?("/studies/#{study_id}/subjects/") }

  def sdv_sites(site_ids)
    rel = StudySite.where(study_id:).selectable.order(:site_code)
    rel = rel.where(site_id: site_ids) if site_ids
    rel.map { { id: _1.id, site_code: _1.site_code } }
  end
end
