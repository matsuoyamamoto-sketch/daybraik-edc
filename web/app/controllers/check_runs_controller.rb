# frozen_string_literal: true

# エディットチェックの実行状況（DS-06 9 章）: 試験の check_runs の一覧と手動の全例バッチ（check.run）、
# チェックごとの集計（query.read）。閲覧は試験の study.read（施設を限らない付与）
class CheckRunsController < ApplicationController
  include StudyPage

  before_action { require_study_permission("study.read") }
  before_action :require_all_sites
  before_action { @nav_active = "study" }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      render inertia: "CheckRuns/Index", props: page_props
    end
  end

  # 失敗（実行中のバッチがあるなど）は元の画面へ（入力は画面に残る）
  def create
    result = Checks::RequestRun.call(request_ctx, study: study_id, sites: split(params[:sites]), checks: Array(params[:checks]),
                                                  subjects: split(params[:subjects]))
    return redirect_to(study_check_runs_path(study_id), notice: t("checks.runs.request_done", id: result.value)) if result.success?

    back_with_failure(result, study_check_runs_path(study_id))
  end

  # UAT の試行（DS-06 8 章。uat.test）
  def trial
    result = Checks::RequestTrial.call(request_ctx, study: study_id)
    return back_with_failure(result, study_check_runs_path(study_id)) unless result.success?

    r = result.value
    redirect_to study_check_runs_path(study_id), notice: t("checks.trial.done", id: r.run_id, evaluated: r.evaluated, mismatches: r.mismatches)
  end

  private

  def split(text) = text.to_s.split(/[\s,、]+/).reject(&:empty?)

  def require_all_sites
    return if Db::Scope.read(request_ctx, studies: [ study_id ]) { Sites::Visibility.all_sites?(request_ctx, study_id) }

    head(:forbidden)
  end

  def page_props
    runs = Checks::RunsView.runs(study_id).map { run_row(_1) }
    run_request = if can?("check.run")
                checks = Checks::Engine.current_index(study_id)&.checks || []
                { url: study_check_runs_path(study_id),
                  checks: checks.map { { value: _1.oid, label: "#{_1.oid}（#{_1.target}）#{t('checks.runs.inactive') unless _1.active}" } } }
    end
    trial = if Checks::RequestTrial.available? && can?("uat.test") && Checks::Engine.current_index(study_id)
              { url: study_check_trial_path(study_id), subjects: Checks::RequestTrial.subjects(study_id).to_a.size }
    end
    summary = if can?("query.read")
                Checks::RunsView.summary(study_id).map do |oid, fails, open, correct|
                  { check: oid, fails: fails.to_i, open_queries: open.to_i, data_correct: correct.to_i }
                end
    end
    { study: { id: @study.id, oid: @study.oid }, runs:, request: run_request, trial:, summary: }
  end

  def run_row(r)
    scope = r["scope"].is_a?(String) ? JSON.parse(r["scope"]) : r["scope"]
    duration = r["started_at"] && r["finished_at"] ? t("checks.runs.seconds", n: (r["finished_at"] - r["started_at"]).round) : "-"
    { id: r["id"], kind: t("checks.runs.kinds.#{r['kind']}"), kind_code: r["kind"], status: t("checks.runs.statuses.#{r['status']}"),
      status_code: r["status"], error: r["error"],
      scope: scope.blank? ? t("checks.runs.all") : scope.map { |k, v| "#{t("checks.runs.#{k}")}: #{Array(v).join(', ')}" }.join(" / "),
      version: r["version_kind"] == "published" ? r["version_label"] : "u#{r['seq']}",
      requested_at: helpers.local_time(r["requested_at"]), requester: "#{r['login']}（#{t("checks.runs.channels.#{r['channel']}")}）",
      duration:,
      counts: t("checks.runs.count_text", done: r["subjects_done"], total: r["subjects_total"], evaluated: r["evaluated"], fails: r["fails"],
                                          issued: r["queries_issued"], closed: r["queries_closed"]) +
              (r["skipped_locked"].to_i.positive? ? t("checks.runs.skipped_locked", n: r["skipped_locked"]) : ""),
      mismatches: (t("checks.runs.mismatches", n: r["mismatches"]) if r["kind"] == "uat_trial") }
  end
end
