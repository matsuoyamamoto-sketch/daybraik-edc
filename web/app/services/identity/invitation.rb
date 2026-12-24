# frozen_string_literal: true

module Identity
  # 招待のリンクと有効化（DS-02 9 章、6.2）
  #
  #   Identity::Invitation.send_link!(ctx, user, now:)              # Db::Scope.write の中で（招待・再送）
  #   Identity::Invitation.resend(ctx, study:, user:)               # => Result（試験の user.manage）
  #   Identity::Invitation.resend(ctx, study: nil, user:)           # => Result（全体の user.admin。利用者の管理の画面）
  #   Identity::Invitation.state(ctx, token:)                       # => nil / { user:, step: :password / :mfa, credential: }
  #   Identity::Invitation.set_password(ctx, token:, password:, confirmation:)  # => Result
  #   Identity::Invitation.activate(ctx, token:, code:)            # => Result（value はセッションの Cookie の値、
  #                                                                 #    details[:recovery_codes]）
  #
  # 本人がリンクから、パスワードの設定 → TOTP の登録 → 復旧コードの確認 を行い、active になる。
  # 招待のリンクを使わずにログインすることはできない（パスワードがないため）。72 時間を過ぎたリンクは使えない
  # （招待した人が再送する。前のリンクは無効）。
  module Invitation
    PURPOSE = "invitation"

    module_function

    def send_link!(ctx, user, now:)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.invite.errors.not_invited")) unless user.invited?
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.invite.errors.not_verified")) unless user.identity_verified_at

      token = OneTimeTokens.issue!(user, purpose: PURPOSE, created_by: ctx.actor, valid_for: Settings.invitation_valid_for, now:)
      Notify.mail(IdentityMailer, :invitation, **Recipient.of(user), login: user.login, token:,
                                               expires_at: now + Settings.invitation_valid_for)
    end

    def resend(ctx, study:, user:)
      Resend.call(ctx, study:, user:)
    end

    # 招待の再送（試験の user.manage。その試験に付与のある招待中の人だけ。施設に限った user.manage では、その施設の施設単位の
    # ロールの付与のある人だけ（Access::ManagedSites。2026-12-16）。study: nil は全体の user.admin で、招待中の人なら誰でも。
    # 管理者権限だけで招待した人のため。2026-12-14）。監査証跡 user.invite（resent: true）
    class Resend < ApplicationService
      def initialize(ctx, study:, user:)
        super(ctx)
        @study_id = study.nil? ? nil : Integer(study.respond_to?(:id) ? study.id : study)
        @user_id = Integer(user.respond_to?(:id) ? user.id : user)
      end

      private

      def target_study_ids = @study_id ? [ @study_id ] : []

      def authorize!
        @study_id ? Access::Policy.authorize!(ctx, "user.manage", study: @study_id) : Access::Policy.authorize!(ctx, "user.admin")
      end

      def perform
        user = User.lock.find_by(id: @user_id, kind: "human") or raise ServiceError.new(:NOT_FOUND)
        raise ServiceError.new(:NOT_FOUND) if @study_id && !granted_in_study?(user)

        Invitation.send_link!(ctx, user, now: Time.current)
        Audit.record(action: "user.invite", study: :global, target: user, target_ref: user.login,
                     new_value: { resent: true })
        user
      end

      def granted_in_study?(user)
        scope = RoleAssignment.active.where(user_id: user.id, study_id: @study_id)
        ids = Access::ManagedSites.site_ids(ctx, @study_id)
        scope = scope.joins(:role).where(site_id: ids, roles: { site_scoped: true }) if ids
        scope.exists?
      end
    end

    def state(ctx, token:)
      Db::Scope.read(ctx, studies: []) do
        found = find(token, Time.current) or next nil
        link, user = found
        credential = MfaCredential.find_by(user_id: user.id, disabled_at: nil, confirmed_at: nil)
        { user:, link:, step: user.password_digest.nil? ? :password : :mfa, credential: }
      end
    end

    # パスワードを決める（有効化の前。監査証跡は有効化の user.activate で残す）。TOTP の登録を用意する
    def set_password(ctx, token:, password:, confirmation:)
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        found = find(token, now, lock: true) or next invalid_link
        user = found.last
        next Result.failure(:INVALID_INPUT, I18n.t("identity.password.confirmation_mismatch")) if password.to_s != confirmation.to_s

        PasswordPolicy.check!(password.to_s, user:, now:)
        user.update!(password: password.to_s, password_changed_at: now)
        Mfa.pending_credential!(user, now:)
        Result.success
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    end

    # TOTP の 6 桁が合えば有効にし、ログインを済ませる。6 桁の失敗はロックの回数に数えない（秘密鍵はこの画面の本人にしか
    # 見えないため）。IP ごとの流量で抑える
    def activate(ctx, token:, code:)
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        found = find(token, now, lock: true) or next invalid_link
        link, user = found
        next invalid_link if user.password_digest.nil?

        credential = Mfa.pending_credential!(user, now:)
        codes = Mfa.confirm!(user, credential, code, now:) or next Result.failure(:INVALID_INPUT, I18n.t("identity.invalid_otp"))

        user.update!(status: "active", activated_at: now)
        PasswordHistory.create!(user_id: user.id, password_digest: user.password_digest, created_at: now)
        link.update!(used_at: now)
        Audit.record(action: "user.activate", study: :global, target: user, target_ref: user.login,
                     old_value: { status: "invited" },
                     new_value: { login: user.login, name_ja: user.name_ja, email: user.email, status: "active" })
        token = Sessions.start!(ctx, user, now:)
        Audit.flush!
        Result.success(token, { recovery_codes: codes })
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    end

    # [リンク, 利用者]。使えなければ nil（期限切れ・使用済み・置き換え済み・招待中でない）
    def find(token, now, lock: false)
      link = OneTimeToken.find_usable(token, purpose: PURPOSE, now:) or return nil
      link.lock! if lock
      user = lock ? User.lock.find(link.user_id) : User.find(link.user_id)
      return nil unless user.invited? && user.identity_verified_at && link.usable?(now)

      [ link, user ]
    end

    def invalid_link = Result.failure(:NOT_FOUND, I18n.t("identity.invite.invalid_link"), { invalid_link: true })
  end
end
