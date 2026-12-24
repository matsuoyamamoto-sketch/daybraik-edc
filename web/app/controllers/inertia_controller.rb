# frozen_string_literal: true

# 試験の画面のコントローラの親（画面に渡す値は InertiaPages。ApplicationController が読み込む）
class InertiaController < ApplicationController
  private

  # 権限がなければ 404（試験に付与がない）か 403。Inertia の要求でも同じ（画面は Inertia が状態を示す）
  def require_permission_or_head(permission, site: nil)
    Access::Policy.authorize!(request_ctx, permission, study: study_id, site:)
    true
  rescue ServiceError => e
    head_denied(e.code)
    false
  end

  # サービスの失敗を、元の画面へのリダイレクト（入力の誤りは errors、それ以外は flash）にする
  def redirect_failure(result, to, errors: nil)
    if errors
      redirect_to to, inertia: { errors: }
    else
      redirect_to to, alert: result.message
    end
  end
end
