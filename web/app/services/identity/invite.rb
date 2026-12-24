# frozen_string_literal: true

module Identity
  # 招待（DS-02 9 章、3.2。画面の経路）
  #
  #   Identity::Invite.call(ctx, study:, email:, name_ja:, role:, site_id: nil, name_en: nil, locale: "ja",
  #                         verification_method:, verification_note: nil, reason: nil)
  #   Identity::Invite.call(ctx, study: nil, email:, name_ja:, roles: [...], ..., reason:)   # 管理者権限を付けて招待（利用者の管理の画面。いっぺんに複数）
  #                                                          # roles が空なら、権限を付けずに招待だけ（2026-12-23）
  #   # => Result（value は { user:, invited: true/false }）
  #
  # - 権限: 試験の user.manage。管理者権限の招待（study: nil）は全体の user.admin で、理由が必須（Access::GlobalGrant。
  #   試験に入らない人（利用者の管理者だけの人など）を招待するため。2026-12-14 のユーザーの決定）。
  #   管理者権限を選ばずに招待もできる（試験を作る前に、最初の DM・LEAD_DM のアカウントを用意するため。試験のロールは試験の作成で付く。
  #   2026-12-23 のユーザーの決定）。そのとき既存のメールなら、することがないので断る。
  # - ログイン ID はメール（小文字）にする（2026-12-04 決定）。DB のログイン ID の形式に合わないメールは受け付けない。
  # - メールが既存のアカウントと一致したら、アカウントを作らずロールの付与だけを行う（1 人 1 アカウント、URS-USR-002）。
  #   一致したアカウントが無効なら付与しない（管理者の再有効化を待つ）。
  # - 新しい人: invited のアカウントを作り、本人確認（招待する人が画面で同時に記録。必須）と付与を記録し、
  #   72 時間有効の招待リンクをメールで送る。付与は有効化まで効かない（DS-01 5.3）。
  # - 監査証跡 user.invite・user.identity_verify（全体の区画）、role_assignment.grant（試験の区画。管理者権限は全体の区画）。
  class Invite < ApplicationService
    # 既にある Db::Scope.write の中で（本人確認待ちの招待。Identity::InvitePending。権限は呼ぶ側が確かめる）
    def self.apply!(ctx, **) = new(ctx, **).tap { _1.send(:validate!) }.send(:perform)

    def initialize(ctx, study:, email:, name_ja:, verification_method:, role: nil, roles: [], site_id: nil, name_en: nil, locale: "ja",
                   verification_note: nil, reason: nil)
      super(ctx)
      @study_id = study.nil? ? nil : Integer(study.respond_to?(:id) ? study.id : study)
      @email = email.to_s.strip
      @login = @email.downcase
      @name_ja = name_ja.to_s.strip
      @name_en = name_en.to_s.strip.presence
      @locale = locale.to_s
      @role = role
      @roles = Array(roles)
      @site_id = site_id.presence
      @method = verification_method.to_s
      @note = verification_note.to_s.strip.presence
      @reason = reason
    end

    private

    def target_study_ids = @study_id ? [ @study_id ] : []

    def authorize!
      @study_id ? Access::Policy.authorize!(ctx, "user.manage", study: @study_id) : Access::Policy.authorize!(ctx, "user.admin")
    end

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @study_id.nil? && @reason.to_s.strip.empty?
      invalid!(:email_format) unless @email.match?(User::EMAIL_FORMAT)
      invalid!(:login_format) unless @login.match?(User::LOGIN_FORMAT)
      invalid!(:name_required) if @name_ja.empty?
      invalid!(:locale) unless %w[ja en].include?(@locale)
      invalid!(:verification_method) unless User::VERIFICATION_METHODS.include?(@method)
      invalid!(:verification_note) if @method == "other" && @note.nil?
    end

    def invalid!(key) = raise(ServiceError.new(:INVALID_INPUT, I18n.t("identity.invite.errors.#{key}")))

    def perform
      now = Time.current
      existing = User.lock.where(kind: "human").find_by("lower(email) = ?", @login)
      if existing
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.invite.errors.disabled_account")) if existing.disabled?
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.invite.errors.already_registered")) if @study_id.nil? && @roles.empty?

        grant!(existing)
        return { user: existing, invited: false }
      end
      conflict = User.login_conflict(@login)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.invite.errors.#{conflict}")) if conflict

      user = create_user!(now)
      grant!(user)
      Invitation.send_link!(ctx, user, now:)
      { user:, invited: true }
    end

    def grant!(user)
      if @study_id
        Access::Grant.apply!(ctx, study: @study_id, user:, role: @role, site_id: @site_id, reason: @reason)
      elsif @roles.any?
        Access::GlobalGrant.apply!(ctx, user:, roles: @roles, reason: @reason)
      end
    end

    def create_user!(now)
      user = User.create!(kind: "human", login: @login, email: @email, name_ja: @name_ja, name_en: @name_en,
                          locale: @locale, status: "invited", invited_at: now, invited_by: ctx.actor.id,
                          identity_verified_at: now, identity_verified_by: ctx.actor.id,
                          identity_verification_method: @method, identity_verification_note: @note)
      Audit.record(action: "user.invite", study: :global, target: user, target_ref: user.login,
                   new_value: { login: user.login, name_ja: user.name_ja, name_en: user.name_en, email: user.email,
                                status: user.status }, reason: @reason)
      Audit.record(action: "user.identity_verify", study: :global, target: user, target_ref: user.login,
                   new_value: { verified_by: ctx.actor.login, method: @method })
      user
    end
  end
end
