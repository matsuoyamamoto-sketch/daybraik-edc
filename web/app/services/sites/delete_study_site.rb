# frozen_string_literal: true

module Sites
  # 試験の施設の削除（DS-04 決定 11・22 章。2026-12-18 のユーザーの決定）: 誤って追加した施設を、準備中で、担当者の付与（取り消した
  # 付与・テスト用の役も）が一度もないときだけ、site.manage を持つ人が施設の詳細の画面で理由を入れて消す。準備中の施設には症例を
  # 登録・移動できないため、症例は 0 例。消す前の値と理由は監査証跡（study_site.delete）に残し、施設番号と医療機関コードは次の
  # 施設に使える。一括取り込み・MCP からは消せない（DB のトリガが画面の人の操作だけにし、同じ条件も確かめる）
  #
  #   Sites::DeleteStudySite.call(ctx, study:, study_site:, lock_version:, reason: "施設を取り違えて追加したため")
  class DeleteStudySite < ApplicationService
    REASON = 5..1000

    # 消せない理由（"not_pending"・"assigned"。消せるなら nil）。詳細の画面の削除の欄も使う
    def self.blocker(study_site)
      return "not_pending" unless study_site.pending?
      return "assigned" if RoleAssignment.exists?(study_id: study_site.study_id, site_id: study_site.site_id)

      nil
    end

    def initialize(ctx, study:, study_site:, lock_version:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @id = Integer(study_site.respond_to?(:id) ? study_site.id : study_site, exception: false)
      @lock_version = Integer(lock_version, exception: false)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "site.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) unless REASON.cover?(@reason.length)
    end

    def perform
      ss = StudySite.lock.find_by(study_id: @study_id, id: @id) or raise ServiceError.new(:NOT_FOUND)
      raise ActiveRecord::StaleObjectError.new(ss, "destroy") if ss.lock_version != @lock_version
      if (key = self.class.blocker(ss))
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("sites.delete.blocked.#{key}"))
      end

      before = { "site_code" => ss.site_code, "institution_code" => ss.institution_code, "name_ja" => ss.name_ja,
                 "name_en" => ss.name_en, "status" => ss.status, **StudySite::CHECKS.to_h { [ _1, ss.public_send(_1) ] },
                 "timezone" => ss.timezone }
      ss.delete
      Audit.record(action: "study_site.delete", study: @study_id, target: ss, target_ref: ss.site_code, old_value: before, reason: @reason)
      ss
    end
  end
end
