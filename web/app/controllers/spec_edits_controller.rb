# frozen_string_literal: true

# 画面編集（DS-03 決定 3・10、11.1）の確かめと適用。試験の spec.define。最新の下書きの改訂だけ。
# 直しは版の詳細の右のパネルで「編集中」にため（その PC のブラウザ）、「変更を確かめる」の窓が plan（JSON）を読み、適用は Inertia の送信
#
# - plan:   POST /studies/:study_id/versions/:label/edit/plan  { edits: { 要素のキー => { 属性 => 値 } } }
#           => { applicable, from, to, changes（読める差分）, errors, warnings（{ new, existing, base }。増えた警告と前からある警告。
#              情報は出さない）, unreviewed, digest }。何も書かない
# - create: POST /studies/:study_id/versions/:label/edit  edits（JSON の文字）・change_reason・digest・tab
#           成功は新しい改訂の「変更点」のタブ、失敗は元の改訂の同じタブ（お知らせは alert）
class SpecEditsController < ApplicationController
  include StudyPage

  MAX_EDITS_BYTES = 256 * 1024

  before_action { require_study_permission("spec.define") }

  def plan
    edits = params[:edits].respond_to?(:to_unsafe_h) ? params[:edits].to_unsafe_h : params[:edits]
    result = StudyBuild::EditSpec.plan(request_ctx, study: study_id, revision:, edits:)
    return render(json: { ok: false, message: result.message }, status: :unprocessable_content) unless result.success?

    render json: preview_props(result.value)
  end

  def create
    edits = parse_edits
    return redirect_to(back_path(params[:label]), alert: t("study_build.edit.errors.not_hash")) unless edits

    result = StudyBuild::EditSpec.call(request_ctx, study: study_id, revision:, edits:, change_reason: params[:change_reason],
                                                    digest: params[:digest])
    return back_with_failure(result, back_path(params[:label])) unless result.success?

    flash[:spec_edit_applied] = revision.to_i # 画面がブラウザの「編集中」を消す（適用した改訂の分だけ）
    redirect_to study_version_path(study_id, result.value.label, tab: "changes"),
                notice: t("study_build.edit.applied", label: result.value.label)
  end

  private

  def revision = params[:label].to_s.delete_prefix("r")

  def back_path(label) = study_version_path(study_id, label, tab: params[:tab].presence)

  def parse_edits
    raw = params[:edits].to_s
    return nil if raw.empty? || raw.bytesize > MAX_EDITS_BYTES

    value = JSON.parse(raw)
    value.is_a?(Hash) ? value : nil
  rescue JSON::ParserError
    nil
  end

  def preview_props(preview)
    plan = preview.plan
    view = StudyBuild::SpecView.new(plan.spec_json, base: preview.base.spec_json)
    # 移行の分類は、公開版がある試験では公開版との比較（plan）を使う
    published = plan.published? ? plan.change_rows.to_h { [ _1["key"], _1 ] } : {}
    changes = (plan.spec_json ? view.props[:changes] : []).map do |c|
      row = published[c[:key]]
      next c unless row && row["migration"]

      c.merge(migration: t("study_build.migrations.#{row['migration']}"), breaking: row["breaking"] == true)
    end
    { ok: true, applicable: plan.applicable? && plan.changes.any?, from: preview.base.label, to: "r#{plan.revision}",
      changes:, unreviewed: plan.unreviewed.to_i, digest: preview.digest, no_change: plan.spec_json.present? && plan.changes.empty?,
      errors: plan.errors.reject { _1.path == "change_reason" }.map { { path: _1.path, message: _1.message } },
      # 未レビューの数は窓の別の知らせで出すため、plan の同じ警告は外す
      warnings: StudyBuild::PlanWarnings.split(plan, except: [ t("study_build.plan.unreviewed", count: plan.unreviewed.to_i) ]) }
  end
end
