# frozen_string_literal: true

module Checks
  # エディットチェックの評価の入口（DS-06 5 章）。Db::Scope.write の中で呼ぶ。チェックは試験の今の版（UAT は最新の UAT 版、
  # 本番は最新の公開版。決定 4）の edit_checks で評価する
  #
  #   Checks::Engine.after_save(study_id:, subject:, form_oid:, changed:, completed:)   # 保存・入力完了・行の削除（同じトランザクション）
  #   Checks::Engine.after_randomization(study_id:, subject:)                           # 割付（同じトランザクション）
  #   Checks::Engine.evaluate_subject(study_id:, subject:, index:, checks:, run_kind:, check_run_id:, stale:)
  #   Checks::Engine.warnings(study_id:, form_instance_id:)                              # 画面の警告（fail の判定）
  module Engine
    WARNINGS_SQL = <<~SQL.squish
      SELECT cr.check_oid, cr.row_no, cr.study_version_id, q.status
        FROM check_results cr
        LEFT JOIN queries q ON q.study_id = cr.study_id AND q.check_result_id = cr.id AND q.status IN ('open', 'answered')
       WHERE cr.study_id = $1 AND cr.form_instance_id = $2 AND cr.outcome = 'fail'
       ORDER BY cr.check_oid, cr.row_no
    SQL

    module_function

    def current_index(study_id)
      version = DataCapture::Definition.current_version(study_id) or return nil
      Index.for(DataCapture::Definition.for_version(version))
    end

    # 保存で評価する（DS-06 5 章）。changed は変わった項目（FORM.ITEM。自動計算・行の削除を含む）
    def after_save(study_id:, subject:, form_oid:, changed:, completed:)
      index = current_index(study_id) or return Reconcile::Counts.zero
      checks = index.affected_by(changed, form_oid:)
      return Reconcile::Counts.zero if checks.empty?

      evaluate_subject(study_id:, subject:, index:, checks:, run_kind: completed ? "complete" : "entry")
    end

    # 割付で評価する（DS-06 5 章）: SYS.RANDDT（2 段目からの割付日も）を使うチェックと、起点が割付日の Visit で in_window を使うチェック
    def after_randomization(study_id:, subject:)
      index = current_index(study_id) or return Reconcile::Counts.zero
      checks = index.using_randomization
      return Reconcile::Counts.zero if checks.empty?

      evaluate_subject(study_id:, subject:, index:, checks:, run_kind: "entry")
    end

    def evaluate_subject(study_id:, subject:, index:, checks:, run_kind:, check_run_id: nil, stale: false)
      Reconcile.lock!(subject.id)
      data = SubjectData.load(study_id:, subject:)
      units = checks.flat_map { Evaluate.units(_1, data, index.defn, index.windows) }
      Reconcile.new(study_id:, subject:, run_kind:, check_run_id:).call(units, index:, stale:)
    end

    # フォームの記録の fail の判定（画面の警告。決定 1）。文面は判定に使った版のチェックの message
    def warnings(study_id:, form_instance_id:)
      rows = ApplicationRecord.lease_connection.select_rows(WARNINGS_SQL, "Checks", [ study_id, form_instance_id ])
      rows.filter_map do |oid, row_no, version_id, query_status|
        check = Index.for(DataCapture::Definition.for_version(StudyVersion.find(version_id))).check(oid) or next
        { check: oid, group: check.target_group, row_no: row_no.to_i, item: check.target_item, message: check.message,
          query: query_status }
      end
    end
  end
end
