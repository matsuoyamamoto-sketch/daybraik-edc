# frozen_string_literal: true

# 層別因子の不一致（DS-09 9 章・12 章。ユーザーの決定 17: 一覧と CSV だけ）。割付時の値と今の値が違う症例。
# 見るのは施設を限らない data.view（DM・モニター。CRF の値を出すため）。群は出さない
class RandomizationMismatchesController < InertiaController
  before_action { @nav_active = "rand_mismatches" }
  before_action { require_permission_or_head("data.view") }
  before_action :require_all_sites

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      version = DataCapture::Definition.current_version(study_id)
      defn = version && DataCapture::Definition.for_version(version)
      next head(:not_found) unless Randomization::Design.any?(defn)

      view = Randomization::Mismatches.new(study_id:, defn:)
      next send_csv(view) if request.format.csv?

      render inertia: "Randomization/Mismatches", props: {
        study: { id: @study.id, oid: @study.oid },
        # 割付の方式（割付が 2 つ以上（群ごと・再割付）では割付ごとに違いうるため出さない）
        method: view.multi ? nil : Randomization::Design.for(defn).method_label,
        cohorts: view.cohorts,
        stages: view.stages,
        multi: view.multi,
        rows: view.rows,
        urls: { csv: randomization_mismatches_path(study_id, format: :csv) }
      }
    end
  end

  private

  def require_all_sites
    return if Db::Scope.read(request_ctx, studies: [ study_id ]) { Sites::Visibility.all_sites?(request_ctx, study_id, "data.view") }

    head(:forbidden)
  end

  def send_csv(view)
    header = view.csv_keys.map { t("randomization.mismatches.csv.#{_1}") }
    send_data CsvText.generate([ header ] + view.csv_rows), type: "text/csv; charset=utf-8",
                                                            filename: "rand_mismatches_#{@study.oid}_#{Time.current.strftime('%Y%m%d')}.csv"
  end
end
