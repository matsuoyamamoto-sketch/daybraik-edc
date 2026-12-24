# frozen_string_literal: true

module Access
  # 管理者権限の付与（DS-01 5.6、DS-02 3.1。2026-12-14 のユーザーの決定）
  #
  #   Access::GlobalGrant.call(ctx, user:, roles: [role, ...], reason:)
  #   Access::GlobalGrant.apply!(ctx, user:, roles: [role, ...], reason:)  # 既にある Db::Scope.write の中で（管理者権限の招待。権限は呼ぶ側）
  #   # => 作った付与の配列（roles の順）
  #
  # - 権限: 全体の user.admin。理由は必須（いっぺんに付けるロールで 1 つ）。別の人の承認は要らず、すぐ効く。
  # - いっぺんに複数を付けられる（チェックボックス。ユーザーの決定）。1 つでも付けられなければ、どれも付けない。
  # - 自分自身にも付けられる（利用者の管理者が 1 人でも回るように。ユーザーの決定。監査証跡とメールで分かる）。
  # - 付けられるのは今の環境の標準の管理者権限（Access::GlobalRoles。本番環境は利用者の管理者・全体の監査証跡）だけ。
  #   無効のアカウントとシステム利用者には付けない（招待中の人には付けられる。有効化まで効かない）。
  # - 監査証跡 role_assignment.grant（全体の区画）とアクセスログ permission_change（全体）はロールごとに 1 件。
  #   コミットの後に、本人とほかの利用者の管理者に、付けたロールを並べた 1 通のメールで知らせる（ユーザーの決定）。
  class GlobalGrant < ApplicationService
    def self.apply!(ctx, user:, roles:, reason:)
      new(ctx, user:, roles:, reason:).tap { _1.send(:validate!) }.send(:perform)
    end

    def initialize(ctx, user:, roles:, reason:)
      super(ctx)
      @user_id = Integer(user.respond_to?(:id) ? user.id : user)
      @role_ids = Array(roles).map { Integer(_1.respond_to?(:id) ? _1.id : _1) }.uniq
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = []

    def authorize! = Access::Policy.authorize!(ctx, "user.admin")

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.empty?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.global.no_roles")) if @role_ids.empty?
    end

    def perform
      roles = Role.where(id: @role_ids, study_id: nil).index_by(&:id).values_at(*@role_ids)
      unless roles.all? { _1 && GlobalRoles.grantable?(_1) }
        raise ServiceError.new(:INVALID_INPUT, I18n.t("access.global.not_grantable"))
      end
      user = User.lock.find_by(id: @user_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("access.grant.system_user")) if user.system?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.grant.user_disabled")) if user.disabled?

      assignments = ApplicationRecord.transaction(requires_new: true) do
        roles.map { RoleAssignment.create!(user_id: user.id, study_id: nil, site_id: nil, role_id: _1.id, granted_by: ctx.actor.id) }
      end
      roles.zip(assignments).each do |role, assignment|
        value = { user: user.login, role: role.code }
        Audit.record(action: "role_assignment.grant", study: :global, target: assignment,
                     target_ref: "#{user.login}/#{role.code}", new_value: value, reason: @reason)
        AccessLog.write(ctx, event: "permission_change", filters: value.merge(op: "grant"))
      end
      GlobalNotice.notify!(ctx, user:, roles:, op: "grant", reason: @reason)
      assignments
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("access.grant.already_granted"))
    end
  end
end
