# frozen_string_literal: true

# テスト用の役の切り替え・やめる（DS-01 5.7。2026-12-16 のユーザーの決定）
#
# - 切り替え（create）: 試験の uat.test を持つ人が、UAT 用の施設（T01〜T03）と施設単位のロールを選ぶ。本人のふだんの文脈で確かめる
#   （切り替え中に別の役へ移るときも）。成功したら試験の画面へ。本番環境では 404。
# - やめる（destroy）: ふだんの権限に戻る。切り替えていなければ何もしない。成功したら試験の画面へ
class TestRolesController < ApplicationController
  include StudyPage

  def create
    result = Access::TestRoleStart.call(request_ctx(test_role: false), study: study_id, site: params[:site_id], role: params[:role_id],
                                                                       session: Current.user_session)
    return head_denied(result.code) if denied?(result)
    return redirect_to(study_path(study_id), alert: result.message) unless result.success?

    active = result.value
    redirect_to study_path(study_id), notice: t("access.test_role.started", site: active.site_code, role: active.role_code)
  end

  def destroy
    active = Current.test_role&.active
    return redirect_to(root_path) unless active

    result = Access::TestRoleStop.call(request_ctx(test_role: false), session: Current.user_session, active:)
    return redirect_to(study_path(active.study_id), alert: result.message) unless result.success?

    redirect_to study_path(active.study_id), notice: t("access.test_role.ended")
  end
end
