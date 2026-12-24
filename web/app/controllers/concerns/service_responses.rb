# frozen_string_literal: true

# コントローラの返し方の共通: サービスの結果の 403・404、応答をキャッシュに残さない印（Cache-Control: no-store）、戻り先の確かめ、
# サービスの結果からのリダイレクト。ApplicationController が読み込む（ActionController::API の親を持つコントローラは自分で読み込む）
module ServiceResponses
  extend ActiveSupport::Concern

  private

  # NOT_FOUND・PERMISSION_DENIED の結果か（head_denied で返す）
  def denied?(result) = %i[NOT_FOUND PERMISSION_DENIED].include?(result.code)

  # 権限がなければ 403、見つからない（試験に付与がない）なら 404
  def denied_status(code) = code == :PERMISSION_DENIED ? :forbidden : :not_found
  def head_denied(code) = head(denied_status(code))

  # 応答をキャッシュに残さない。ApplicationController がすべての応答に付ける（電子署名・非盲検などのアクションの中の呼び出しは、
  # 既定を変えても残すための念押し）。ActionController::API の親を持つコントローラは自分で呼ぶ。Rails の no_store（cache_control に入れる）とは別に、
  # ヘッダーを直接書く
  def cache_no_store
    headers["Cache-Control"] = "no-store"
  end

  # 戻り先（params[:back]）が許す形（ブロックが真）で // を含まなければそのまま、そうでなければ fallback（開いたリダイレクトにしない）
  def safe_back_to(fallback)
    path = params[:back].to_s
    yield(path) && !path.include?("//") ? path : fallback
  end

  # 成功は notice（ブロックの値）を付けて to へ、失敗は back_with_failure（NOT_FOUND は 404、ほかは alert を付けて to へ）
  def redirect_result(result, to)
    return redirect_to(to, notice: yield) if result.success?

    back_with_failure(result, to)
  end

  # NOT_FOUND・PERMISSION_DENIED は 404・403、成功は notice を付けて success_to（なければ back）へ、失敗は back へ戻して
  # errors の key にブロックの値（誤りの文）を入れる
  def redirect_with_errors(result, notice, back:, key:, success_to: nil)
    return head_denied(result.code) if denied?(result)
    return redirect_to(success_to || back, notice:) if result.success?

    redirect_to back, inertia: { errors: { key => yield(result) } }
  end
end
