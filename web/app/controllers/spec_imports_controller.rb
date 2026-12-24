# frozen_string_literal: true

require "base64"

# spec YAML の取り込み（DS-03 4.1、11 章）。試験の spec.define
#
# 1. new   … YAML（ファイル又は貼り付け）、変更理由、根拠文書を入力する。基準の改訂は画面を開いた時の最新
# 2. plan  … 差分・検査の結果を表示する（何も保存しない）。YAML は Base64 で画面に持たせる（改行が変わらないように）
# 3. create … 同じ入力から plan を計算し直し、確かめた plan_digest と同じなら適用する（StudyBuild::ApplySpec）
#
# plan の画面の URL は POST の先（/import/plan）のため、再読み込みは入力の画面に戻す（routes の GET の転送）
class SpecImportsController < ApplicationController
  include StudyPage
  include SpecChangeRows

  before_action { require_study_permission("spec.define") }
  before_action { @nav_active = "versions" }

  def new
    within_read_scope([ study_id ]) do
      load_study
      render inertia: "SpecImports/New", props: {
        study: { id: @study.id, oid: @study.oid },
        base_label: @latest ? @latest.label : t("study_build.import.no_draft"),
        base_revision: @latest&.seq,
        urls: { plan: plan_spec_import_path(study_id) }
      }
    end
  end

  def plan
    yaml = uploaded_yaml
    return redirect_to(new_spec_import_path(study_id), alert: t("study_build.import.no_yaml")) if yaml.nil?

    @form = form_params.merge(spec_yaml_b64: Base64.strict_encode64(yaml))
    within_read_scope([ study_id ]) do
      load_study
      render_plan(StudyBuild::PlanSpec.build(request_ctx, study: study_id, spec_yaml: yaml, **plan_args))
    end
  end

  # 失敗は計算し直した plan を示す（URL は /import のため、再読み込みでは入力の画面に戻る）
  def create
    @form = form_params.merge(spec_yaml_b64: params[:spec_yaml_b64].to_s)
    yaml = decoded_yaml
    result = StudyBuild::ApplySpec.call(request_ctx, study: study_id, spec_yaml: yaml.to_s, plan_digest: params[:plan_digest],
                                                     **plan_args)
    if result.success?
      return redirect_to(study_version_path(study_id, result.value.label), notice: t("study_build.import.applied", label: result.value.label))
    end

    within_read_scope([ study_id ]) do
      load_study
      flash.now[:alert] = result.message
      render_plan(StudyBuild::PlanSpec.build(request_ctx, study: study_id, spec_yaml: yaml.to_s, **plan_args),
                  status: :unprocessable_content)
    end
  end

  private

  def load_study
    @study = Study.find(study_id)
    @latest = StudyVersion.latest_draft(study_id)
  end

  def render_plan(plan, status: :ok)
    render inertia: "SpecImports/Plan", status:, props: {
      study: { id: @study.id, oid: @study.oid },
      plan: plan_props(plan),
      form: @form.merge(plan_digest: plan.digest),
      urls: { apply: spec_import_path(study_id), back: new_spec_import_path(study_id) }
    }
  end

  def plan_props(plan)
    summary = plan.summary.map do |kind, c|
      "#{t("study_build.kind_names.#{kind}")}: #{ListText.join(c.select { _2.positive? }.map { |op, n| "#{t("study_build.changes.ops.#{op}")} #{n}" })}"
    end
    { base: "#{plan.base_revision ? "r#{plan.base_revision}" : '-'} → r#{plan.revision}",
      published_base: plan.published_base&.label || t("study_build.import.no_published"),
      change_reason: plan.change_reason,
      counts: (ListText.join(plan.counts.map { |k, v| "#{t("study_build.import.count_names.#{k}")} #{v}" }) if plan.spec_json),
      unreviewed: (plan.unreviewed if plan.spec_json),
      errors: plan.errors.map { { path: _1.path, message: _1.message } },
      # 今回の取り込みで増えた警告と、基準の改訂からある警告（情報は出さない。2026-12-12 のユーザーの選択）
      warnings: StudyBuild::PlanWarnings.split(plan),
      summary: summary.join(" / "),
      changes: change_rows_props(plan.change_rows),
      applicable: plan.applicable?,
      revision_label: "r#{plan.revision}" }
  end

  # 改行は LF にそろえる（ブラウザは送信のときに CRLF にすることがあるため、確かめた plan と適用の計算がずれないように）
  def form_params
    p = params.permit(:base_revision, :change_reason, :source_documents)
    lf = ->(v) { v.to_s.gsub(/\r\n?/, "\n") }
    { base_revision: p[:base_revision].presence, change_reason: lf.call(p[:change_reason]), source_documents: lf.call(p[:source_documents]) }
  end

  def plan_args
    { base_revision: @form[:base_revision], change_reason: @form[:change_reason],
      source_documents: @form[:source_documents].lines.map(&:strip).reject(&:empty?) }
  end

  # ファイルを優先し、なければ貼り付けた文字。大きさは検証エンジンが 2 MB で止める（ここでは 2 MB の少し上で切る）
  def uploaded_yaml
    file = params[:spec_file]
    text = if file.respond_to?(:read) then file.read(EdcSpec::Loader::MAX_BYTES + 1)
    else params[:spec_yaml].to_s.presence
    end
    text&.dup&.force_encoding(Encoding::UTF_8)
  end

  def decoded_yaml
    Base64.strict_decode64(@form[:spec_yaml_b64]).force_encoding(Encoding::UTF_8)
  rescue ArgumentError
    nil
  end
end
