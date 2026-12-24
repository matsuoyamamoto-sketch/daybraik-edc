# frozen_string_literal: true

module Sites
  # 施設を限った付与の範囲（DS-01 5.1、DS-04 8 章）。施設一覧は study.read を持つ施設の行だけ。Db::Scope の中で呼ぶ
  #
  #   Sites::Visibility.site_ids(ctx, study_id)   # => nil（全施設）か、施設の ID（study_sites.site_id）の配列
  module Visibility
    SQL = <<~SQL.squish
      SELECT DISTINCT site_id FROM access_effective_permissions WHERE user_id = $1 AND study_id = $2 AND permission = $3
    SQL

    module_function

    def site_ids(ctx, study_id, permission = "study.read")
      ids = ApplicationRecord.lease_connection.select_values(SQL, "Sites::Visibility", [ ctx.actor.id, study_id, permission ])
      ids.include?(nil) ? nil : ids.map(&:to_i)
    end

    def all_sites?(ctx, study_id, permission = "study.read") = site_ids(ctx, study_id, permission).nil?
  end
end
