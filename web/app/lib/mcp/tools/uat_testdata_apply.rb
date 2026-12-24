# frozen_string_literal: true

module Mcp
  module Tools
    # uat_testdata_plan の plan を適用する（DS-05 11 章、DS-08 6.3）。1 つのトランザクションで mcp_plan_apply（DB が順に確かめて適用の印）
    # → plan の入力から計算し直し、plan の基準と同じであること（違えば PLAN_STALE）→ テスト症例とデータを入れる
    # （DataCapture::TestData::Apply）。監査証跡は経路 mcp・発生源 ai_assisted・plan の ID、値の発生源は test_data
    module UatTestdataApply
      module_function

      def call(call)
        study_id = call.study.id
        plan = Tools.read(call) { PlanStore.find(study_id, call.args["plan_id"], tool: "uat_testdata_plan") }
        result = DataCapture::TestData::Apply.call(call.ctx, study: study_id, input: plan.input, plan_digest: plan.base["plan_digest"],
                                                             plan_id: plan.number) do
          PlanStore.apply!(study_id, plan.number, call.args["plan_digest"])
        end
        raise error(result) if result.failure?

        message = I18n.t("mcp.tools.uat_testdata_apply", ref: plan.number, **result.value.summary.symbolize_keys)
        [ { "effect" => "direct", "ref" => plan.number, "message" => message }, message ]
      end

      # DB の確認（PLAN_*）はそのコード。計算し直した plan が違うものは PLAN_STALE。保存の誤り（表示条件で隠れる項目の値など。
      # ほかのフォームの値で決まり plan では分からないもの）は INVALID_INPUT（場所と項目ごとの誤り）。どれも plan は未適用のまま
      def error(result)
        return ToolError.from_result(result) if result.details[:reason_code]
        return ToolError.new("PLAN_STALE") if result.code == :STALE_OBJECT

        ToolError.from_result(result)
      end
    end
  end
end
