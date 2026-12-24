# frozen_string_literal: true

module Access
  # 施設に限った利用者の管理（user.manage を施設に限った付与。2026-12-16 のユーザーの決定。DS-01 5.6）
  #
  #   ids = Access::ManagedSites.site_ids(ctx, study_id)  # => nil（施設を限らない付与がある）か、施設の ID の配列
  #   Access::ManagedSites.allowed?(ids, role:, site_id:)  # => その付与を扱えるか
  #
  # 施設を限って user.manage を付与された人（標準のロールでは PI）は、その施設の施設単位のロール（site_scoped。
  # PI・SUBI・CRC など）の付与だけを招待・付与・取り消しでき、試験の利用者の画面もその行だけを見る。
  # 施設を限らない付与（標準では DM）は試験のすべて。施設単位のロールには範囲が「試験」の権限を入れられない
  # （spec の検査。DS-01 5.1）ため、施設に限った付与からは試験の全体の権限を渡せない。
  # Db::Scope の中で呼ぶ（判定は access_effective_permissions。無効なロールなどで効かない付与は数えない）
  module ManagedSites
    PERMISSION = "user.manage"

    module_function

    def site_ids(ctx, study_id) = Sites::Visibility.site_ids(ctx, study_id, PERMISSION)

    def allowed?(ids, role:, site_id:) = ids.nil? || (role.site_scoped && ids.include?(site_id))
  end
end
