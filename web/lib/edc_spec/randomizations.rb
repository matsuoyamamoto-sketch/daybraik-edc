# frozen_string_literal: true

module EdcSpec
  # 割付の一覧（DS-09 決定 22・23。2026-12-17 のユーザーの決定「1 つなら今のまま、複数なら一覧」）。割付が 1 つの試験は spec の
  # randomization（id は R1、群によらずすべての症例）、複数の割付は randomizations の list。1 段目は症例の群（コホート・パート）
  # ごとの割付（群は CRF の項目 cohort_item の値。割付のない群は fixed_arms に決まった群を書ける。群の項目がなければ 1 段目は
  # 1 つで、すべての症例）、2 段目からは同じ症例の再割付（target で対象を書く）。どれも同じ一覧として扱う。
  # Python 版は spec/tools/spec_lint.py の rand_designs・rand_fixed_arms・arm_list、DB は edc_rand_designs（同じ形・同じ順）
  #
  #   EdcSpec::Randomizations.designs(spec)
  #   # => [Entry(id: "RB", stage: 1, cohorts: ["B"], target: nil, design: { "method" => ..., ... }, where: "randomizations/RB"), ...]
  module Randomizations
    SINGLE_ID = "R1"
    # 割付の設計でない属性（設計の digest に入れない。DB の rand_design_digest と同じ）
    META_KEYS = %w[id stage cohorts target].freeze
    # 段は 5 まで（spec のスキーマ）。前の段の群の因子 SYS.ARMCD・SYS.ARMCD2…、段ごとの割付日 SYS.RANDDT・SYS.RANDDT2…
    ARM_FACTOR = /\ASYS\.ARMCD([2-5]?)\z/
    RAND_DATE = /\ASYS\.RANDDT([2-5]?)\z/
    CONDITION_ITEM = /\A\s*([A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})/

    # cohorts: nil は群によらずすべての症例（randomization・群の項目のない 1 段目・2 段目から）。target は再割付の対象（1 段目は nil）
    Entry = Data.define(:id, :stage, :cohorts, :target, :design, :where) do
      def for_cohort?(code) = cohorts.nil? || cohorts.include?(code.to_s)
      def trigger_event = design["trigger_event"]
    end

    module_function

    def designs(spec)
      return [] unless spec.is_a?(Hash)

      rz = spec["randomization"]
      return [ Entry.new(id: SINGLE_ID, stage: 1, cohorts: nil, target: nil, design: rz, where: "randomization") ] if rz.is_a?(Hash) && rz.any?

      item = spec.dig("randomizations", "cohort_item")
      with_cohorts = item.is_a?(String) && !item.empty?
      Array(spec.dig("randomizations", "list")).filter_map do |e|
        next unless e.is_a?(Hash)

        stage = e.fetch("stage", 1)
        cohorts = stage == 1 && with_cohorts ? Array(e["cohorts"]).map(&:to_s) : nil
        Entry.new(id: e["id"], stage:, cohorts:, target: stage > 1 ? e["target"] : nil, design: e, where: "randomizations/#{e['id']}")
      end
    end

    def stages(spec) = designs(spec).map(&:stage).uniq.sort
    def stage_designs(spec, stage) = designs(spec).select { _1.stage == stage }

    # 前の段の群の因子なら、その段（SYS.ARMCD は 1）。ほかは nil
    def arm_factor_stage(item) = (m = ARM_FACTOR.match(item.to_s)) ? [ m[1].to_i, 1 ].max : nil
    # 段ごとの割付日のシステム値なら、その段（SYS.RANDDT は 1）。ほかは nil
    def rand_date_stage(ref) = (m = RAND_DATE.match(ref.to_s)) ? [ m[1].to_i, 1 ].max : nil
    # 段の割付日のシステム値・出力の列の名前（1 段目は数字なし）
    def stage_suffix(stage) = stage == 1 ? "" : stage.to_s

    # 再割付の対象の条件の項目（条件がなければ nil）
    def target_item(target) = (target.is_a?(Hash) && (m = CONDITION_ITEM.match(target["condition"].to_s))) ? m[1] : nil

    # 再割付の対象の説明（検査の情報・CRF 仕様書）。Python 版の target_text と同じ文
    def target_text(target, stage)
      t = target.is_a?(Hash) ? target : {}
      parts = []
      parts << "#{stage - 1} 段目の群 #{t['arms'].join('・')}" if t["arms"].is_a?(Array) && t["arms"].any?
      parts << t["condition"] if t["condition"].is_a?(String) && !t["condition"].empty?
      parts.any? ? parts.join(" かつ ") : "#{stage - 1} 段目に割り付けたすべての症例"
    end

    def any?(spec) = designs(spec).any?
    def cohort_item(spec) = spec.is_a?(Hash) && !spec["randomization"] ? spec.dig("randomizations", "cohort_item") : nil
    def fixed_arms(spec) = spec.is_a?(Hash) ? Array(spec.dig("randomizations", "fixed_arms")) : []
    def trigger_events(spec) = designs(spec).map(&:trigger_event)
    def find(spec, id) = designs(spec).find { _1.id == id }

    # 群の値（群の項目のコード）の割付。群ごとの割付で、その群に割付がなければ nil（群の値がなければ nil）
    def for_cohort(spec, code)
      list = designs(spec).select { _1.stage == 1 }
      return list.first if list.size == 1 && list.first.cohorts.nil?
      return nil if code.nil?

      list.find { _1.for_cohort?(code) }
    end

    # 割付のない群の決まった群（{ "cohort", "code", "name" }）。なければ nil
    def fixed_arm(spec, code) = code.nil? ? nil : fixed_arms(spec).find { _1["cohort"].to_s == code.to_s }

    # 段の群（割付の順に群の順、1 段目はその後に決まった群）。[{ "code", "name" }]（同じコードは最初のものだけ）
    def arm_list(spec, stage = 1)
      arms = designs(spec).select { _1.stage == stage }.flat_map { Array(_1.design["arms"]) }
      arms += fixed_arms(spec) if stage == 1
      arms.map { { "code" => _1["code"].to_s, "name" => _1["name"] } }.uniq { _1["code"] }
    end

    # 割付の設計（設計でない属性を除く）。DB の rand_design_digest はこれの jsonb の文字列の SHA-256
    def core(design) = design.except(*META_KEYS)

    # 出力の層の列（STRAT1…）の並び: 段の順・段の中は割付の順に、その割付の因子の順（2026-12-17 のユーザーの決定「STRATn の
    # 番号を続ける」。DS-09 決定 23）。[[割付の id, 因子], ...]
    def factor_slots(spec)
      designs(spec).each_with_index.sort_by { |d, i| [ d.stage, i ] }.flat_map { |d, _| Array(d.design["factors"]).map { [ d.id, _1 ] } }
    end

    # 1 つの割付の水準（その割付の因子の順）を、層の列の並びに置く（ほかの割付の列は nil）
    def levels_in_slots(spec, rand_id, levels)
      i = -1
      factor_slots(spec).map { |id, _f| id == rand_id ? Array(levels)[i += 1] : nil }
    end
  end
end
