# frozen_string_literal: true

require "digest"

module Queries
  module Drafts
    # query_draft_plan の判定（DS-07 7.1、MCP 設計書 4.1 G）。下書きごとに対象・ロック・未解決のクエリ・根拠・文面を確かめ、
    # 受け付けたものは登録に使う形（対象のフォームの記録・グループ・行と、根拠の値の版）にする。業務データは変えない。Db::Scope の中で使う。
    #
    #   plan = Queries::Drafts::Plan.build(study:, drafts:)
    #   plan.accepted   # 登録するもの（query_drafts の列の値）
    #   plan.excluded   # [{ "index" => 0, "reason" => "evidence_changed", "detail" => "…" }]
    #   plan.digest     # 受け付けたもの・除外したものの指紋（apply で計算し直して比べる。違えば PLAN_STALE）
    #
    # 除外の理由（上から順に確かめ、最初に当たったもの）:
    #   target_not_found  対象の症例・Visit・フォームの記録・項目・行がない、削除した行、同意撤回でデータを使わない症例
    #   form_locked       対象のフォームがロック中（DS-10）
    #   open_query_exists 同じ項目に未解決のクエリがある（同じ plan の前の下書きと同じ項目も）
    #   evidence_changed  根拠の点がない、削除した行、読み取ったときの値と今の値が違う
    #   real_date_in_text・day_in_text・blinded_term  文面の検査（8 章。日本語・英語のどちらにも）
    class Plan
      include Db::Connection

      TEXT_REASONS = %w[real_date_in_text day_in_text blinded_term].freeze
      OPEN_SQL = <<~SQL.squish
        SELECT 1 FROM queries WHERE study_id = $1 AND form_instance_id = $2 AND group_oid = $3 AND row_no = $4 AND item_oid = $5
           AND status IN ('open', 'answered') LIMIT 1
      SQL

      attr_reader :accepted, :excluded

      def self.build(study:, drafts:)
        version = DataCapture::Definition.current_version(study.id)
        defn = version && DataCapture::Definition.for_version(version)
        new(study, defn).tap { _1.run(Array(drafts)) }
      end

      def initialize(study, defn)
        @study = study
        @defn = defn
        @points = defn && Points.new(study_id: study.id, defn:)
        @accepted = []
        @excluded = []
      end

      def run(drafts)
        targets = []
        drafts.each_with_index do |draft, index|
          reason, detail, row = judge(draft, targets)
          if reason
            @excluded << { "index" => index, "reason" => reason, "detail" => detail }.compact
          else
            targets << row.values_at("form_instance_id", "group", "row", "item")
            @accepted << row.merge("index" => index)
          end
        end
      end

      # キーを並べた JSON の SHA-256（plan の入力は DB の jsonb に入り、キーの順が変わるため）
      def digest = "sha256:#{Digest::SHA256.hexdigest(JSON.generate(canonical([ accepted, excluded ])))}"

      def summary
        { "accepted" => accepted.size, "excluded" => excluded.size, "by_form" => accepted.group_by { _1["form"] }.transform_values(&:size) }
      end

      private

      def canonical(value)
        case value
        when Hash then value.keys.sort.to_h { [ _1, canonical(value[_1]) ] }
        when Array then value.map { canonical(_1) }
        else value
        end
      end

      def judge(draft, targets)
        return [ "target_not_found", I18n.t("queries.drafts.plan.no_version") ] unless @points

        target = @points.resolve(draft["target"])
        return [ "target_not_found", I18n.t("queries.drafts.plan.no_target") ] unless target&.present?
        if target.subject.withdrawal_data_use == "exclude"
          return [ "target_not_found", I18n.t("queries.drafts.plan.excluded_subject") ]
        end
        return [ "form_locked", nil ] if target.locked?

        key = [ target.form_instance_id, target.group, target.row, target.item ]
        return [ "open_query_exists", I18n.t("queries.drafts.plan.same_plan") ] if targets.include?(key)
        return [ "open_query_exists", nil ] if conn.select_value(OPEN_SQL, "Queries::Drafts::Plan", [ @study.id, *key ])

        refs, failure = evidence(draft["evidence"])
        return failure if failure

        text_reason = text_issue(draft["text"])
        return [ text_reason, nil ] if text_reason

        [ nil, nil, row(draft, target, refs) ]
      end

      # 根拠の点ごとに今の値と版。[refs, nil] か [nil, [理由, 詳細]]
      def evidence(list)
        refs = Array(list).each_with_index.map do |ev, j|
          point = @points.resolve(ev["point"])
          if point.nil? || point.row_state == :removed
            return [ nil, [ "evidence_changed", I18n.t("queries.drafts.plan.evidence_missing", n: j + 1) ] ]
          end
          unless @points.same_value?(point, ev["value_seen"])
            return [ nil, [ "evidence_changed", I18n.t("queries.drafts.plan.evidence_value", n: j + 1) ] ]
          end

          point.ref(@points.version(point))
        end
        [ refs, nil ]
      end

      def text_issue(text)
        issues = (text || {}).values.flat_map { TextCheck.issues(@study, @defn, _1.to_s) }
        TEXT_REASONS.find { issues.include?(_1) }
      end

      def row(draft, target, refs)
        { "subject" => target.subject.subject_no, "form" => target.form_oid, "form_instance_id" => target.form_instance_id,
          "group" => target.group, "row" => target.row, "item" => target.item,
          "text" => draft["text"].slice("ja", "en").compact, "reason" => draft["reason"].to_s.strip, "evidence" => draft["evidence"],
          "evidence_versions" => refs, "related_check" => draft["related_check"], "priority" => draft["priority"] || "normal" }
      end
    end
  end
end
