# frozen_string_literal: true

module Mcp
  module Tools
    # 試験定義のレビューの状況（DS-03 8.3・決定 13、DS-08）。最新の下書きの改訂の AI 支援要素の状態（未レビュー・レビュー済み）と、
    # 前の改訂で差し戻した要素（理由と、EDC が「前」の内容に戻した改訂）。差し戻されたら Claude Code が理由を読み、spec_get で最新の改訂を
    # 取り直してから spec を直す。理由・コメントは人が書いた自由記載のため、クエリの下書きと同じく日付・番号を伏せて返す（MCP 設計書 6.4）
    module SpecReviewList
      module_function

      def call(call)
        args = call.args
        conditions = { "study" => call.study.oid, "status" => args["status"] }
        pager = Pager.new(args, conditions:, default_size: 50)
        latest, rows = Tools.read(call) do
          version = StudyVersion.latest_draft(call.study.id)
          [ version, version ? StudyBuild::ReviewList.new(version, actor_id: call.ctx.actor.id, time: ->(t) { t.utc.iso8601 }).props[:rows] : [] ]
        end
        counts = %w[unreviewed approved rejected].to_h { |s| [ s, rows.count { _1[:state] == s } ] }
        rows = rows.select { args["status"].include?(_1[:state]) } if args["status"]
        page = rows[pager.offset, pager.size] || []
        body = { "revision" => latest&.seq, "url" => latest && url(call.study.id, latest) }.compact
                 .merge("counts" => counts, "total" => rows.size, "next_cursor" => pager.next_cursor(rows.size), "items" => page.map { item(_1) })
        [ body, I18n.t("mcp.tools.spec_review_list", study: call.study.oid, revision: latest&.label || "-", **counts.transform_keys(&:to_sym)) ]
      end

      def item(row)
        { "element" => row[:key], "name" => row[:name], "op" => row[:op], "state" => row[:state],
          "comment" => row[:comment] && AiView::Transform.scrub(row[:comment]),
          "rejected_in" => revision(row[:rejected_in]), "reverted_revision" => revision(row[:reverted]) }.compact
      end

      def revision(label) = label&.delete_prefix("r")&.to_i

      # 版の詳細の「AI の変更とレビュー」のタブ
      def url(study_id, version)
        "#{Settings.base_url}#{Rails.application.routes.url_helpers.study_version_path(study_id, version.label, anchor: 'elements')}"
      end
    end
  end
end
