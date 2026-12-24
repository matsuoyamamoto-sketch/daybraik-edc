# frozen_string_literal: true

# フォームのプレビュー（DS-03 11 章、URS-REL-003。2026-12-13 のユーザーの選択）: 版の詳細の「フォーム」タブの「プレビュー」が開く窓の中身（JSON）。
# すべての版（下書きの改訂・UAT 版・公開版）で、試験の study.read（施設に限った付与では不可。DS-03 11 章）。値は保存せず、何も書かない
#
# - show:     GET  /studies/:study_id/versions/:label/preview/:form_oid
#             => { form（入力画面と同じ形）, logic（値のない評価）, checks（対象のチェックの数） }
# - evaluate: POST /studies/:study_id/versions/:label/preview/:form_oid  { rows, checks }
#             => DataCapture::Preview.evaluate の結果（checks が true のときだけチェックの判定を入れる）
class FormPreviewsController < ApplicationController
  include StudyPage

  before_action { require_study_wide("study.read") }

  def show
    with_definition do |defn, form_oid|
      render json: { form: DataCapture::Presenter.form_definition(defn, form_oid),
                     logic: DataCapture::Preview.evaluate(defn, form_oid:, rows: {}),
                     checks: Checks::Index.for(defn).checks.count { _1.active && _1.target_form == form_oid } }
    end
  end

  def evaluate
    with_definition do |defn, form_oid|
      render json: DataCapture::Preview.evaluate(defn, form_oid:, rows: params[:rows], checks: params[:checks].to_s == "true")
    end
  end

  private

  def with_definition
    within_read_scope([ study_id ]) do
      version = find_version(params[:label]) or next head(:not_found)
      defn = DataCapture::Definition.for_version(version)
      form_oid = params[:form_oid].to_s
      next head(:not_found) unless defn.form(form_oid)

      yield defn, form_oid
    end
  end
end
