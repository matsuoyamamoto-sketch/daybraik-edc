# frozen_string_literal: true

module Queries
  # クエリの操作のうち、その人が今できるもの（DS-07 5 章の表）。画面のボタンとサービスの事前の確かめで同じ規則を使う
  # （DB のトリガも同じ規則で確かめる。ここは分かりやすいお知らせのため）。
  #
  #   Queries::Permissions.actions(ctx, query, site_id:, site_status:, outcome:)  # => ["answer"] / ["requery", "resolve", "cancel"] など
  #
  # outcome: システムクエリの評価単位の今の判定（手動クエリは nil）
  module Permissions
    ENTRY_SITE_STATUSES = %w[enrolling enrollment_closed].freeze

    module_function

    def actions(ctx, query, site_id:, site_status:, outcome:)
      return [] unless query.unresolved?

      study = query.study_id
      out = []
      if query.status == "open" && ENTRY_SITE_STATUSES.include?(site_status) &&
         ::Access::Policy.allowed?(ctx, "query.answer", study:, site: site_id)
        out << "answer"
      end
      return out unless ::Access::Policy.allowed?(ctx, "query.raise", study:, site: site_id)

      out << "requery" if query.status == "answered"
      out << "resolve" if query.manual? || outcome == "skip"
      out << "data_correct" if query.system? && outcome == "fail"
      out << "cancel" if query.manual?
      out
    end
  end
end
