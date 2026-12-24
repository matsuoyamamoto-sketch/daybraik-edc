# frozen_string_literal: true

module Mcp
  module Tools
    # 施設ごとの KRI（DS-12 10 章、MCP 設計書 4.1 H、URS-AI-007。段階 15 の 15-7）。画面・CSV と同じ Kri::Stats の値で、集計値だけを
    # 返す（症例単位の値・日付は返さない。臨床データの読み取りの記録 mcp_record_read には残さない）。値のない指標（期待が 0 の
    # 未入力率など）は返さない。sites で絞り、施設番号の順に区切って返す。study_median は試験全体の中央値（sites で絞っても同じ）。
    # 試験全体の kri.read が要る（施設を限った付与は PERMISSION_DENIED。DB の kri_site_stats も断る）
    module KriGet
      FIELDS = %w[subjects missing_form_rate queries_per_100 median_answer_days deviations overdue_visits].freeze

      module_function

      def call(call)
        args = call.args
        rows, median, today = Tools.read(call) do
          unless Sites::Visibility.all_sites?(call.ctx, call.study.id, "kri.read")
            raise ToolError.new("PERMISSION_DENIED", I18n.t("mcp.errors.study_wide_required", study: call.study.oid, permission: "kri.read"))
          end

          stats = Kri::Stats.new(call.study.id)
          [ stats.rows, stats.median, stats.today ]
        end
        rows = rows.select { args["sites"].include?(_1["site_code"]) } if args["sites"]
        items = rows.map { |r| { "site" => r["site_code"] }.merge(r.slice(*FIELDS).compact) }
        page, next_cursor = Pager.new(args, conditions: { "study" => call.study.oid, "sites" => args["sites"] }).page(items)
        [ { "study_median" => median, "next_cursor" => next_cursor, "items" => page },
          I18n.t("mcp.tools.kri_get", study: call.study.oid, total: items.size, count: page.size, date: today.iso8601, days: Kri::Stats::GRACE_DAYS) ]
      end
    end
  end
end
