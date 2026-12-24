# frozen_string_literal: true

module Checks
  # UAT でのチェックの試行（DS-06 8 章。MCP の uat_check_run）。テスト症例（TEST-）に対して今の UAT 版の有効なチェックを評価し、
  # uat_testdata_plan の expect と照合する。クエリは出さず、check_results も書かない。試行は check_runs（uat_trial）に、
  # 評価単位ごとの結果は check_trial_results に残す（ページングと、UAT でテストを実行した記録。URS-EC-005）。
  # Db::Scope.write の中で呼ぶ（1 つのトランザクションで queued → running → done）
  #
  #   run_id = Checks::Trial.run!(study_id:, subjects: [Subject, ...], checks: [Check, ...], index:, scope: {})
  #
  # expect は症例 × チェックの期待。評価単位が複数あるときは、症例の判定を「fail が 1 つでもあれば fail、なければ pass が
  # 1 つでもあれば pass、どれもなければ skip」とみなし、その判定を決めた評価単位に期待を記録する（期待 fail で fail がなければ
  # 全単位、期待 pass では fail の単位か、なければ pass の単位か全単位、期待 skip では全単位）。評価単位がない期待は記録できない
  # ため、not_evaluated で返す
  module Trial
    extend Db::Connection

    INSERT_RUN_SQL = <<~SQL.squish
      INSERT INTO check_runs (study_id, kind, scope, study_version_id) VALUES ($1, 'uat_trial', $2::jsonb, $3) RETURNING id
    SQL
    START_SQL = "UPDATE check_runs SET status = 'running', subjects_total = $3 WHERE study_id = $1 AND id = $2 RETURNING id"
    FINISH_SQL = <<~SQL.squish
      UPDATE check_runs SET status = 'done', subjects_done = $3, evaluated = $4, fails = $5, mismatches = $6
       WHERE study_id = $1 AND id = $2 RETURNING id
    SQL
    RESULT_SQL = <<~SQL.squish
      INSERT INTO check_trial_results (study_id, check_run_id, subject_id, check_oid, event_oid, repeat_no, row_no, outcome, expected, message)
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) RETURNING id
    SQL
    # テスト症例ごとの期待（最後に適用した uat_testdata の plan の入力。同じ環境のもの）
    EXPECT_SQL = <<~SQL.squish
      SELECT input FROM mcp_plans
       WHERE study_id = $1 AND tool = 'uat_testdata_plan' AND env = edc_env() AND applied_at IS NOT NULL
       ORDER BY applied_at DESC, id DESC LIMIT 500
    SQL

    Result = Data.define(:run_id, :evaluated, :fails, :mismatches, :not_evaluated)

    module_function

    def run!(study_id:, subjects:, checks:, index:, scope:)
      run_id = conn.select_value(INSERT_RUN_SQL, "Checks", [ study_id, JSON.generate(scope), index.defn.version_id ]).to_i
      conn.select_value(START_SQL, "Checks", [ study_id, run_id, subjects.size ])
      expects = expectations(study_id)
      totals = Hash.new(0)
      not_evaluated = []
      subjects.each do |subject|
        data = SubjectData.load(study_id:, subject:)
        expect = expects.fetch(subject.subject_no, {})
        checks.each do |check|
          units = Evaluate.units(check, data, index.defn, index.windows).reject { _1.outcome == "void" }
          expected = expect[check.oid]
          not_evaluated << { "subject" => subject.subject_no, "check" => check.oid, "expected" => expected } if units.empty? && expected
          labels = expected ? labelled(units, expected) : Set.new
          units.each do |u|
            e = labels.include?(u) ? expected : nil
            message = DataCapture::Presenter.text(check.message) if u.outcome == "fail"
            conn.select_value(RESULT_SQL, "Checks", [ study_id, run_id, subject.id, check.oid, u.form.event.oid, u.form.event.repeat_no,
                                                       u.row_no, u.outcome, e, message ])
            totals[:evaluated] += 1
            totals[:fails] += 1 if u.outcome == "fail"
            totals[:mismatches] += 1 if e && e != u.outcome
          end
        end
      end
      conn.select_value(FINISH_SQL, "Checks", [ study_id, run_id, subjects.size, totals[:evaluated], totals[:fails], totals[:mismatches] ])
      Result.new(run_id:, evaluated: totals[:evaluated], fails: totals[:fails], mismatches: totals[:mismatches], not_evaluated:)
    end

    # 期待を記録する評価単位（モジュールの説明の規則）
    def labelled(units, expected)
      by = units.group_by(&:outcome)
      chosen = by["fail"] if expected == "fail"
      chosen = by["fail"] || by["pass"] if expected == "pass"
      (chosen || units).to_set
    end

    # { 症例番号 => { チェック OID => 期待 } }（新しい plan の期待を優先する）
    def expectations(study_id)
      conn.select_values(EXPECT_SQL, "Checks", [ study_id ]).each_with_object({}) do |input, out|
        input = JSON.parse(input) if input.is_a?(String)
        Array(input["subjects"]).each { |s| out[s["subject"]] ||= s["expect"] || {} }
      end
    end
  end
end
