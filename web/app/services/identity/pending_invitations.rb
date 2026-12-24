# frozen_string_literal: true

module Identity
  # 本人確認待ちの行を引く（行ロック）。施設を限った付与ではその施設の施設単位のロールの行だけ。決めた行は STATE_CONFLICT
  module PendingInvitations
    module_function

    def find!(ctx, study_id, id)
      row = PendingInvitation.lock.includes(:role).find_by(study_id:, id:) or raise ServiceError.new(:NOT_FOUND)
      managed = Access::ManagedSites.site_ids(ctx, study_id)
      raise ServiceError.new(:NOT_FOUND) unless Access::ManagedSites.allowed?(managed, role: row.role, site_id: row.site_id)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("members.pending.decided")) unless row.pending?

      row
    end

    # 画面に出す行（施設を限った付与ではその施設の施設単位のロールの行だけ）。Db::Scope の中で
    def visible(ctx, study_id)
      rel = PendingInvitation.pending.where(study_id:).includes(:role, :creator, :change_request).order(:created_at, :id)
      managed = Access::ManagedSites.site_ids(ctx, study_id)
      managed ? rel.joins(:role).where(site_id: managed, roles: { site_scoped: true }) : rel
    end
  end
end
