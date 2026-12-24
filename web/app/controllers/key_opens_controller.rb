# frozen_string_literal: true

# キーオープン（DS-09 決定 21・8.1。2026-12-14・15 のユーザーの決定）。サイドバーの「キーオープン」の画面（2026-12-15 のユーザーの選択で
# フリーズとロックの画面から独立させた）。割付のある試験で rand.key_open_request（申請・自分の申請の取り下げ）か
# rand.key_open_approve（承認・却下）を持つ人だけ。申請と承認は電子署名（再認証。JSON・no-store。SignDialog）、却下と取り下げは
# Inertia の POST（この画面に戻る）
class KeyOpensController < InertiaController
  before_action { @nav_active = "key_open" }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      view = Randomization::KeyOpenView.new(ctx: request_ctx, study: @study)
      return deny unless view.available?

      render inertia: "KeyOpen/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        key_open: view.props(first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session))
      }
    end
  end

  def create
    cache_no_store
    result = Randomization::KeyOpen.request(request_ctx, session: Current.user_session, study: study_id, reason: params[:reason],
                                                         login: params[:login], password: params[:password])
    sign_json(result, t("randomization.key_open.requested"))
  end

  def approve
    cache_no_store
    result = Randomization::KeyOpen.approve(request_ctx, session: Current.user_session, study: study_id, key_open: params[:id],
                                                         comment: params[:comment], login: params[:login], password: params[:password])
    sign_json(result, t("randomization.key_open.approved"))
  end

  def reject
    result = Randomization::KeyOpen.reject(request_ctx, study: study_id, key_open: params[:id], comment: params[:comment])
    finish(result, t("randomization.key_open.rejected"))
  end

  def withdraw
    result = Randomization::KeyOpen.withdraw(request_ctx, study: study_id, key_open: params[:id])
    finish(result, t("randomization.key_open.withdrawn"))
  end

  private

  # 試験そのものに付与がなければ 404（存在を推測させない）、あれば 403（DS-01 3.2）
  def deny
    Access::Policy.authorize!(request_ctx, "study.read", study: study_id)
    head(:forbidden)
  rescue ServiceError
    head(:not_found)
  end

  def sign_json(result, message)
    return head_denied(result.code) if denied?(result)
    return render(json: { ok: true, message: }) if result.success?

    render json: { ok: false, code: result.code, message: error_text(result), locked: result.details[:locked] == true,
                   first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session.reload) }
  end

  def finish(result, notice) = redirect_with_errors(result, notice, back: key_open_path(study_id), key: :key_open) { error_text(_1) }

  def error_text(result)
    code = result.details[:reason_code]
    code ? t("randomization.key_open.errors.#{code}", default: result.message) : result.message
  end
end
