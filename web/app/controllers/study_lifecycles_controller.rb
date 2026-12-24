# frozen_string_literal: true

# 「終了とアーカイブ」の画面（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの選択でサイドバーの独立した画面、キーオープンの下）。
# 試験全体の study.lifecycle（申請・自分の申請の取り下げ）か study.lifecycle_approve（承認・却下）を持つ人だけ。承認は電子署名
# （再認証。JSON・no-store。SignDialog）、申請・却下・取り下げ・アーカイブの作り直し（16-2）は Inertia の POST（この画面に戻る）
class StudyLifecyclesController < InertiaController
  before_action { @nav_active = "lifecycle" }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      view = StudyLifecycle::View.new(ctx: request_ctx, study: @study)
      return deny unless view.available?

      render inertia: "Lifecycle/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        lifecycle: view.props(first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session))
      }
    end
  end

  def create
    result = StudyLifecycle::Requests.request(request_ctx, study: study_id, kind: params[:kind], reason: params[:reason])
    finish(result, t("lifecycle.requested"))
  end

  def approve
    cache_no_store
    result = StudyLifecycle::Requests.approve(request_ctx, session: Current.user_session, study: study_id, request: params[:id],
                                                           comment: params[:comment], login: params[:login], password: params[:password])
    return head_denied(result.code) if denied?(result)
    return render(json: { ok: true, message: t("lifecycle.approved_#{result.value}") }) if result.success?

    render json: { ok: false, code: result.code, message: error_text(result), locked: result.details[:locked] == true,
                   first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session.reload) }
  end

  def reject
    result = StudyLifecycle::Requests.reject(request_ctx, study: study_id, request: params[:id], comment: params[:comment])
    finish(result, t("lifecycle.rejected"))
  end

  def withdraw
    result = StudyLifecycle::Requests.withdraw(request_ctx, study: study_id, request: params[:id])
    finish(result, t("lifecycle.withdrawn"))
  end

  # アーカイブの作り直し（16-2。DS-13 7.1 の 5）。失敗した後に新しい番号で依頼し、ワーカーを積む
  def retry_archive
    result = StudyLifecycle::Requests.retry_archive(request_ctx, study: study_id)
    finish(result, t("lifecycle.archive.retried", number: result.value))
  end

  private

  # 試験そのものに付与がなければ 404（存在を推測させない）、あれば 403（DS-01 3.2）
  def deny
    Access::Policy.authorize!(request_ctx, "study.read", study: study_id)
    head(:forbidden)
  rescue ServiceError
    head(:not_found)
  end

  def finish(result, notice) = redirect_with_errors(result, notice, back: study_lifecycle_path(study_id), key: :lifecycle) { error_text(_1) }

  def error_text(result)
    code = result.details[:reason_code]
    code ? t("lifecycle.errors.#{code}", default: result.message) : result.message
  end
end
