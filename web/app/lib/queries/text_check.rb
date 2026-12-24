# frozen_string_literal: true

module Queries
  # クエリの文面の検査（DS-07 8 章。URS-QRY-007・008）。検査は AiView::Transform.check_query_text（MCP の試作と同じケースで確かめた
  # Ruby 版）。盲検試験では、群・割付に触れる語と spec の群名（randomization.arms の name）を盲検語にする。
  #   AI の下書き: 3 つとも除外の理由
  #   手動クエリ・承認のときに直した文面: 相対日（Day n）と盲検語は警告（確認して発行できる）。実日付は確かめない（施設は実日付を知っている）
  module TextCheck
    MANUAL_WARNINGS = %w[day_in_text blinded_term].freeze

    module_function

    def issues(study, defn, text)
      blinded = study.blinding != "open"
      AiView::Transform.check_query_text(text.to_s, blinded, blinded ? arm_terms(defn) : nil)
    end

    # 手動クエリの警告
    def warnings(study, defn, text) = issues(study, defn, text) & MANUAL_WARNINGS

    # 割り付ける群の名前（群ごとの割付はすべての割付の群。割付のない群の決まった群は群の項目から分かるため入れない。DS-09 決定 22）
    def arm_terms(defn)
      EdcSpec::Randomizations.designs(defn&.spec).flat_map { Array(_1.design["arms"]) }
                             .flat_map { (_1["name"].is_a?(Hash) ? _1["name"].values : [ _1["name"] ]) }.compact.map(&:to_s).uniq
    end
  end
end
