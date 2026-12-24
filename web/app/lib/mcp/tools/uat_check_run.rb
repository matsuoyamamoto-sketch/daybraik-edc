# frozen_string_literal: true

module Mcp
  module Tools
    # UAT でのチェックの試行（DS-06 8 章）。最初の呼び出しで、テスト症例を今の UAT 版で評価して check_runs（uat_trial）と
    # check_trial_results に残し、1 ページ目を返す。cursor には試行の ID を入れ、続きのページはその記録から読む（評価し直さない）。
    # クエリは出さず、check_results も書かない。本番では公開しない（tools.yaml の envs。DB も試行を拒む）。
    # 試行の依頼・終了の監査証跡は plan なしで書く（DS-08 の mcp_plan_guard の例外。試行の記録だけで業務データを変えないため）
    module UatCheckRun
      SUMMARY_SQL = "SELECT evaluated, fails, mismatches, study_version_id FROM check_runs WHERE study_id = $1 AND id = $2 AND kind = 'uat_trial'"
      ITEMS_SQL = <<~SQL.squish
        SELECT s.subject_no, t.event_oid, t.repeat_no, t.row_no, t.check_oid, t.outcome, t.expected, t.mismatch, t.message
          FROM check_trial_results t JOIN subjects s ON s.study_id = t.study_id AND s.id = t.subject_id
         WHERE t.study_id = $1 AND t.check_run_id = $2 AND ($3 = false OR t.mismatch)
         ORDER BY s.subject_no, t.check_oid, t.event_oid, t.repeat_no, t.row_no LIMIT $4 OFFSET $5
      SQL
      COUNT_SQL = "SELECT count(*) FROM check_trial_results t WHERE t.study_id = $1 AND t.check_run_id = $2 AND ($3 = false OR t.mismatch)"

      module_function

      def call(call)
        args = call.args
        study_id = call.study.id
        only = args["only_mismatches"] == true
        conditions = { "study" => call.study.oid, "subjects" => args["subjects"], "checks" => args["checks"], "only_mismatches" => only }
        pager = Pager.new(args, conditions:, default_size: 50)
        result = (Db::Scope.write(call.ctx, studies: [ study_id ]) { trial!(call, study_id) } if pager.first_page?)
        run_id = result&.run_id || Integer(pager.extra["run"], exception: false)
        raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.cursor_invalid")) unless run_id

        body = Tools.read(call) { page(study_id, run_id, only, pager) }
        body["summary"]["not_evaluated"] = result.not_evaluated if result
        s = body["summary"]
        [ body, I18n.t("mcp.tools.uat_check_run", study: call.study.oid, run: run_id, evaluated: s["evaluated"], fail: s["fail"],
                                                  mismatches: s["mismatches"], count: body["items"].size) ]
      end

      def trial!(call, study_id)
        index = Checks::Engine.current_index(study_id) or raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.no_uat_version"))
        checks = index.checks.select(&:active)
        if (wanted = call.args["checks"])
          unknown = wanted - checks.map(&:oid)
          raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.unknown_checks", checks: unknown.join(", "))) if unknown.any?

          checks = checks.select { wanted.include?(_1.oid) }
        end
        rel = Tools.visible_subjects(call, "uat.test").where(is_test: true)
        if (wanted = call.args["subjects"])
          rel = rel.where(subject_no: wanted)
          unknown = wanted - rel.pluck(:subject_no)
          raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.unknown_test_subjects", subjects: unknown.join(", "))) if unknown.any?
        end
        subjects = rel.order(:subject_no).limit(50).to_a
        scope = { "subjects" => call.args["subjects"], "checks" => call.args["checks"] }.compact
        Checks::Trial.run!(study_id:, subjects:, checks:, index:, scope:)
      end

      def page(study_id, run_id, only, pager)
        conn = ApplicationRecord.lease_connection
        evaluated, fails, mismatches, version_id = conn.select_rows(SUMMARY_SQL, "Mcp::UatCheckRun", [ study_id, run_id ]).first
        raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.cursor_invalid")) unless version_id

        total = conn.select_value(COUNT_SQL, "Mcp::UatCheckRun", [ study_id, run_id, only ]).to_i
        rows = conn.select_rows(ITEMS_SQL, "Mcp::UatCheckRun", [ study_id, run_id, only, pager.size, pager.offset ])
        items = rows.map do |subject, event, repeat, row, check, outcome, expected, mismatch, message|
          { "subject" => subject, "event" => event, "repeat" => repeat.to_i, "row" => row.to_i, "check" => check, "outcome" => outcome,
            "expected" => expected, "mismatch" => mismatch, "message" => message }.compact
        end
        revision = StudyVersion.where(study_id:, id: StudyVersion.where(study_id:, id: version_id).select(:based_on_id)).pick(:seq)
        { "spec_revision" => revision, "summary" => { "evaluated" => evaluated.to_i, "fail" => fails.to_i, "mismatches" => mismatches.to_i },
          "next_cursor" => pager.next_cursor(total, { "run" => run_id }), "items" => items }.reject { |k, v| k == "spec_revision" && v.nil? }
      end
    end
  end
end
