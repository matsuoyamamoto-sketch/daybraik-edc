# frozen_string_literal: true

# クエリの画面（一覧・AI の下書き・集計。DS-07 11 章）の共通: 上のタブと、発行・承認などの後に戻る画面
module QueryPages
  extend ActiveSupport::Concern

  private

  # クエリの画面の上のタブ（見られるものだけ）。AI の下書きは承認待ちの件数を付ける
  def query_tabs(active)
    tabs = [ { key: "list", label: t("queries.tabs.list"), url: queries_path(study_id) } ]
    if can?("query.approve_draft")
      pending = QueryDraft.where(study_id:, status: "pending").count
      tabs << { key: "drafts", label: t("queries.tabs.drafts"), count: pending, url: query_drafts_path(study_id) }
    end
    tabs << { key: "stats", label: t("queries.tabs.stats"), url: query_stats_path(study_id) } if can?("query.read")
    { active:, items: tabs }
  end

  # 戻り先: この試験の画面の URL（パスと問い合わせ）だけ。ほかは default（クエリ一覧）
  def return_to(default = queries_path(study_id))
    to = params[:return_to].to_s
    prefix = "/studies/#{study_id}/"
    to.start_with?(prefix) && !to.include?("//") && !to.match?(/[\r\n\\]/) ? to : default
  end
end
