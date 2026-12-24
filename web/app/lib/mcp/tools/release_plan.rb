# frozen_string_literal: true

module Mcp
  module Tools
    # リリースの計画（DS-11 4 章・5 章・12 章、DS-08 6.2）。業務データは変えず、計画を mcp_plans に残す。
    #   target: uat        … 下書きの改訂を UAT に展開する計画（Release::PlanUat）
    #   target: production … 最新の UAT 版の公開の申請（パッケージを作り本番に送る）の計画（Release::PlanProduction）。
    #                        前提条件（DS-11 5.1）・公開版の番号（expected_label）・UAT 側の公開版からの変更と分類を返す
    module ReleasePlan
      module_function

      def call(call)
        call.args["target"] == "production" ? production(call) : uat(call)
      end

      def uat(call)
        args = call.args
        input = { "target" => "uat", "revision" => args["revision"], "note" => args["note"] }
        plan, row = Db::Scope.write(call.ctx, studies: [ call.study.id ]) do
          plan = Release::PlanUat.build(study_id: call.study.id, revision: args["revision"])
          row = PlanStore.create!(study_id: call.study.id, tool: "release_plan", input:,
                                  base: { "draft_id" => plan.draft&.id, "plan_digest" => plan.digest }, changes: plan.change_rows,
                                  validation: validation(plan), applicable: plan.applicable?, client: call.client)
          [ plan, row ]
        end
        [ body(plan, row, from: plan.from_version, to: plan.to_version), summary_uat(plan, row) ]
      end

      def production(call)
        input = { "target" => "production", "note" => call.args["note"] }
        plan, row = Db::Scope.write(call.ctx, studies: [ call.study.id ]) do
          plan = Release::PlanProduction.build(study_id: call.study.id)
          plan.preconditions.each { _1["text"] = plan.detail_text(_1) }
          row = PlanStore.create!(study_id: call.study.id, tool: "release_plan", input:,
                                  base: { "uat_id" => plan.uat&.id, "plan_digest" => plan.digest }, changes: plan.change_rows,
                                  validation: validation_production(plan), applicable: plan.applicable? && !plan.breaking?,
                                  client: call.client)
          [ plan, row ]
        end
        [ body(plan, row, from: plan.published&.version_label, to: plan.expected_label || "-"), summary_production(plan, row) ]
      end

      def validation(plan)
        errors = plan.preconditions.reject { _1["ok"] }.map { { "severity" => "error", "path" => _1["name"], "message" => _1["detail"] } }
        { "errors" => errors, "warnings" => plan.warnings.map(&:to_h) }
      end

      def validation_production(plan)
        errors = plan.preconditions.reject { _1["ok"] }.map { { "severity" => "error", "path" => _1["name"], "message" => _1["text"] } }
        if plan.breaking?
          errors << { "severity" => "error", "path" => "changes", "message" => I18n.t("release.errors.not_migratable") }
        end
        warnings = plan.cautions.map { { "severity" => "warning", "path" => _1["name"], "message" => _1["text"] } }
        { "errors" => errors, "warnings" => warnings }
      end

      def body(plan, row, from:, to:)
        preconditions = plan.preconditions.map do |p|
          { "name" => p["name"], "ok" => p["ok"], "detail" => (p["text"] || p["detail"]).to_s }
        end
        { "plan" => { "plan_id" => row.number, "plan_digest" => row.digest, "expires_in_minutes" => row.expires_in_minutes,
                      "applicable" => row.applicable, "validation" => row.validation, "effect" => row.effect },
          "from_version" => from, "to_version" => to, "preconditions" => preconditions,
          "changes" => plan.change_rows.first(Settings.plan_changes_max) }
      end

      def summary_uat(plan, row)
        return I18n.t("mcp.tools.release_plan_ng", plan: row.number) unless row.applicable

        I18n.t("mcp.tools.release_plan_ok", plan: row.number, draft: plan.draft.label, to: plan.to_version,
                                            from: plan.from_version || "-", changes: plan.changes.size, minutes: row.expires_in_minutes)
      end

      def summary_production(plan, row)
        return I18n.t("mcp.tools.release_plan_ng", plan: row.number) unless row.applicable

        I18n.t("mcp.tools.release_plan_production_ok", plan: row.number, uat: plan.uat.label, label: plan.expected_label,
                                                       base: plan.published&.version_label || "-", changes: plan.changes.size,
                                                       minutes: row.expires_in_minutes)
      end
    end
  end
end
