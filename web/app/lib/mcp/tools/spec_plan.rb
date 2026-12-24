# frozen_string_literal: true

module Mcp
  module Tools
    # 試験定義の変更の計画（DS-08 6.2、DS-03 4.1）。差分・検証・影響を計算して mcp_plans に残す（業務データは変えない）。
    # 応答の変更の一覧は最大 500 件（plan には全件を残し、apply はそれを使う）
    module SpecPlan
      module_function

      def call(call)
        args = call.args
        input = { "spec_yaml" => args["spec_yaml"], "base_revision" => args["base_revision"],
                  "change_reason" => args["change_reason"], "source_documents" => args["source_documents"] || [] }
        plan, row = Db::Scope.write(call.ctx, studies: [ call.study.id ]) do
          plan = StudyBuild::PlanSpec.build(call.ctx, study: call.study.id, **input.transform_keys(&:to_sym))
          row = PlanStore.create!(study_id: call.study.id, tool: "spec_plan", input:, base: base(plan), changes: plan.change_rows,
                                  validation: validation(plan), applicable: plan.applicable?, client: call.client)
          [ plan, row ]
        end
        [ body(plan, row), summary(plan, row) ]
      end

      # 基準（apply のときに計算し直して比べる。plan_digest は StudyBuild::Plan の内部の要約）
      def base(plan)
        { "base_revision" => plan.base_revision, "latest_revision" => plan.latest_revision,
          "published_base" => plan.published_base&.label, "plan_digest" => plan.digest }
      end

      def validation(plan) = { "errors" => plan.errors.map(&:to_h), "warnings" => plan.warnings.map(&:to_h) }

      def body(plan, row)
        rows = plan.change_rows
        max = Settings.plan_changes_max
        {
          "plan" => { "plan_id" => row.number, "plan_digest" => row.digest, "expires_in_minutes" => row.expires_in_minutes,
                      "applicable" => row.applicable, "validation" => row.validation, "effect" => row.effect },
          "summary" => plan.summary.to_h, "changes" => rows.first(max).map { _1.except("key", "notes") },
          "changes_truncated" => rows.size > max, "ai_elements_unreviewed" => plan.unreviewed
        }
      end

      def summary(plan, row)
        key = row.applicable ? "mcp.tools.spec_plan_ok" : "mcp.tools.spec_plan_ng"
        I18n.t(key, plan: row.number, changes: plan.changes.size, errors: plan.errors.size, minutes: row.expires_in_minutes)
      end
    end
  end
end
