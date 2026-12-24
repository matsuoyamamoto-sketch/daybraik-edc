# frozen_string_literal: true

module Access
  # 試験のロールの付与の取り消し（DS-01 5.6、URS-USR-007。設計にあって作っていなかったものを、2026-12-14 のユーザーの決定で
  # 管理者権限の画面と同じ段階で作った）
  #
  #   Access::Revoke.call(ctx, study:, assignment:, reason:)
  #   Access::Revoke.apply!(ctx, study:, assignment:, reason:)   # 既にある Db::Scope.write の中で（利用者の一括）
  #
  # - 権限: 試験の user.manage。理由は必須。自分自身の付与も取り消せる。施設を限って user.manage を付与された人（標準では PI）は、
  #   その施設の施設単位のロールの付与だけを取り消せ、ほかの付与はないものとして扱う（Access::ManagedSites。2026-12-16）。
  # - 行は消さず revoked_at・revoked_by・revoke_reason を入れる。権限は次の要求から効かなくなる（判定は要求ごと。DS-01 5.3）。
  # - 試験の終了の後もできる（DS-13 決定 21）。アーカイブの作成中と DB からの削除の途中は DB（edc_study_open_guard）が止める。
  # - 終了していない試験では、利用者の管理（user.manage）を持つ施設を限らない最後の付与は取り消せない（試験に誰も付与できなく
  #   なるため。施設に限った付与は数えず、その取り消しも止めない）。
  #   同時の取り消しで 0 人にならないよう、その試験の user.manage を持つロールの行をロックしてから数える。
  # - 監査証跡 role_assignment.revoke（試験の区画）とアクセスログ permission_change。
  class Revoke < ApplicationService
    MANAGE_ROLES_SQL = "'user.manage' = ANY (permissions)"

    # 既にある Db::Scope.write の中で（利用者の一括の適用・申請の承認。権限は呼ぶ側が確かめる）
    def self.apply!(ctx, study:, assignment:, reason:)
      new(ctx, study:, assignment:, reason:).tap { _1.send(:validate!) }.send(:perform)
    end

    def initialize(ctx, study:, assignment:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @assignment_id = Integer(assignment.respond_to?(:id) ? assignment.id : assignment)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "user.manage", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.empty?
    end

    def perform
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      manage_roles = Role.where(study_id: study.id).where(MANAGE_ROLES_SQL).lock.to_a
      assignment = RoleAssignment.lock.find_by(id: @assignment_id, study_id: study.id, test: false) or raise ServiceError.new(:NOT_FOUND)
      role = assignment.role
      raise ServiceError.new(:NOT_FOUND) unless ManagedSites.allowed?(ManagedSites.site_ids(ctx, study.id), role:, site_id: assignment.site_id)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.revoke.already_revoked")) if assignment.revoked_at

      user = User.find(assignment.user_id)
      if !study.closed? && assignment.site_id.nil? && manage_roles.any? { _1.id == role.id && _1.active }
        check_last_manager!(study, assignment, manage_roles)
      end

      assignment.update!(revoked_at: Time.current, revoked_by: ctx.actor.id, revoke_reason: @reason)
      value = { user: user.login, role: role.code, site_id: assignment.site_id }
      Audit.record(action: "role_assignment.revoke", study:, target: assignment, target_ref: "#{study.oid}/#{user.login}/#{role.code}",
                   old_value: value.merge(revoked: false), new_value: value.merge(revoked: true), reason: @reason)
      AccessLog.write(ctx, event: "permission_change", study_id: study.id, filters: value.merge(op: "revoke"))
      assignment
    end

    # 外した後に、その試験で user.manage を持つ（施設を限らない）有効なアカウントが残るか
    def check_last_manager!(study, assignment, manage_roles)
      remaining = RoleAssignment.active.joins(:user)
                                .where(study_id: study.id, site_id: nil, role_id: manage_roles.select(&:active).map(&:id),
                                       users: { status: "active" })
                                .where.not(id: assignment.id).distinct.count(:user_id)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.revoke.last_manager")) if remaining.zero?
    end
  end
end
