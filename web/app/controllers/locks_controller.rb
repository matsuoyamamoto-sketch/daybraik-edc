# frozen_string_literal: true

# フリーズとロック（DS-10 6 章。ユーザーの決定 2026-12-09: 各画面のメニュー＋一覧、解除の申請と決定はメールでも知らせる）。
# 一覧は form.lock 又は form.unlock_approve を持つ人。かける・フリーズの解除・ロックの解除の申請はフォーム・症例・試験の画面のメニューと
# この一覧から（Inertia の POST。元の画面に戻る）、承認・却下はこの一覧から（試験全体の form.unlock_approve、申請者と別の人）
class LocksController < InertiaController
  include ViewLog

  before_action { @nav_active = "locks" }
  before_action(only: :index) { require_any_or_head(%w[form.lock form.unlock_approve]) }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      view = Locks::View.new(ctx: request_ctx, study: @study)
      render inertia: "Locks/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        **view.list,
        study_menu: view.menu(target: Locks::Target.resolve(study_id, "study", nil)),
        key_open_done: view.key_open_done?, # キーオープンの後の試験単位のロックの解除の申請に案内を出す（DS-09 8.1）
        urls: { decide: decide_locks_path(study_id), release: release_locks_path(study_id), request: request_release_locks_path(study_id) }
      }
    end
  end

  def create
    result = Locks::Apply.call(request_ctx, study: study_id, scope: params[:scope], target_id: params[:target_id], level: params[:level],
                                            reason: params[:reason])
    finish(result, result.success? ? t("locks.applied.#{params[:level]}") : nil)
  end

  # フリーズの解除
  def release
    result = Locks::Release.call(request_ctx, study: study_id, lock: params[:lock_id], reason: params[:reason], kind: :release)
    finish(result, t("locks.released"))
  end

  # ロックの解除の申請
  def request_release
    result = Locks::Release.call(request_ctx, study: study_id, lock: params[:lock_id], reason: params[:reason], kind: :request)
    finish(result, t("locks.requested"))
  end

  def decide
    result = Locks::Decide.call(request_ctx, study: study_id, request: params[:request_id], approve: params[:approve], comment: params[:comment])
    finish(result, result.success? ? t(result.value ? "locks.approved" : "locks.rejected") : nil)
  end

  private

  def require_any_or_head(permissions)
    ok = permissions.any? { Access::Policy.allowed?(request_ctx, _1, study: study_id) }
    return true if ok

    Access::Policy.authorize!(request_ctx, "study.read", study: study_id)
    head(:forbidden)
    false
  rescue ServiceError
    head(:not_found)
    false
  end

  def finish(result, notice)
    redirect_with_errors(result, notice, back: safe_back, key: :locks) do
      code = result.details[:reason_code]
      code ? t("locks.errors.#{code}", default: result.message) : result.message
    end
  end

  # 戻り先は同じ試験の画面だけ（開いたリダイレクトにしない）
  def safe_back = safe_back_to(locks_path(study_id)) { _1.match?(%r{\A/studies/#{study_id}(/|\z)}) }
end
