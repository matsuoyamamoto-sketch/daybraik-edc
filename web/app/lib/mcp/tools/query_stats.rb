# frozen_string_literal: true

module Mcp
  module Tools
    # クエリの集計（DS-07 10 章）。施設・フォーム・チェック・状態・発行元・経過日数の区分（0-7・8-14・15-30・31+）の 1〜2 個で数える。
    # 症例単位のデータは返さない。施設を限った付与ではその施設だけ。画面の集計と同じ問い合わせ（Queries::Stats）
    module QueryStats
      module_function

      def call(call)
        rows = Tools.read(call) do
          sites = Sites::Visibility.site_ids(call.ctx, call.study.id, "query.read")
          Queries::Stats.new(call.study.id, sites).count_by(call.args["group_by"], statuses: call.args["status"])
        end
        total = rows.sum { _1["count"] }
        [ { "rows" => rows }, I18n.t("mcp.tools.query_stats", study: call.study.oid, by: ListText.join(call.args["group_by"]), total:) ]
      end
    end
  end
end
