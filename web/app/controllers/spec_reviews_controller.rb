# frozen_string_literal: true

# AI 生成要素のレビュー（DS-03 8.3）の承認と差し戻し。試験の spec.review。画面だけ（MCP にレビューのツールはない）。
# 一覧と前・今の表は版の詳細の「AI の変更とレビュー」のタブにある（StudyBuild::ReviewList）。成功も失敗もタブへ戻り、決めた要素を開く
class SpecReviewsController < ApplicationController
  include StudyPage

  before_action { require_study_permission("spec.review") }

  # 承認: 要素ごと（keys）か、まとめて（all）
  def create
    keys = params[:all].present? ? :all : Array(params[:keys]).map(&:to_s)
    result = StudyBuild::RecordReview.call(request_ctx, study: study_id, revision:, keys:, comment: params[:comment])
    back = tab_path(params[:label], keys == :all ? nil : keys.first)
    return back_with_failure(result, back) unless result.success?

    redirect_to back, notice: t("study_build.review.#{keys == :all ? 'approved_all' : 'approved'}")
  end

  # 差し戻し: 要素を「前」の内容に戻した新しい改訂を作り、その改訂のタブへ（決定 13）
  def reject
    result = StudyBuild::RejectElement.call(request_ctx, study: study_id, revision:, key: params[:key], reason: params[:reason])
    return back_with_failure(result, tab_path(params[:label], params[:key])) unless result.success?

    redirect_to tab_path(result.value.label, params[:key]), notice: t("study_build.reject.done", label: result.value.label)
  end

  private

  def revision = params[:label].to_s.delete_prefix("r")

  # サーバの移動では # が届かないため ?tab= で開くタブを渡す（画面が # に直す）
  def tab_path(label, key) = study_version_path(study_id, label, tab: "elements", element: key.presence)
end
