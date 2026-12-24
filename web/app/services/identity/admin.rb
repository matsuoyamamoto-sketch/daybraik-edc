# frozen_string_literal: true

module Identity
  # 管理者の操作（DS-02 3.1、4.4、5.3、7.2）。全体の user.admin を持つ人が行う。理由は必須。
  # 自分自身には行えない（SOD_VIOLATION）。監査証跡は全体の区画に記録し、本人にメールで知らせる
  #
  #   Identity::Admin::Unlock.call(ctx, user:, reason:)
  #   Identity::Admin::Disable.call(ctx, user:, reason:)
  #   Identity::Admin::Enable.call(ctx, user:, reason:)
  #   Identity::Admin::ResetMfa.call(ctx, user:, reason:, verification_method:, verification_note: nil)
  #   Identity::Admin::EndSessions.call(ctx, user:, reason:)
  #   Identity::Admin::SendPasswordReset.call(ctx, user:, reason:)
  #   Identity::Admin::RevokeOauthGrant.call(ctx, user:, reason:, family:)
  #   Identity::Admin::UpdateProfile.call(ctx, user:, reason:, name_ja:, name_en:, email:)
  module Admin
    class Base < ApplicationService
      def initialize(ctx, user:, reason:, **options)
        super(ctx)
        @user_id = Integer(user.respond_to?(:id) ? user.id : user)
        @reason = reason.to_s.strip
        @options = options
      end

      private

      attr_reader :reason, :options

      def target_study_ids = []
      def authorize! = Access::Policy.authorize!(ctx, "user.admin")

      def validate!
        raise ServiceError.new(:REASON_REQUIRED) if reason.empty?
        raise ServiceError.new(:SOD_VIOLATION, I18n.t("identity.admin.self_not_allowed")) if @user_id == ctx.actor.id
      end

      def perform
        @now = Time.current
        user = User.lock.find_by(id: @user_id, kind: "human") or raise ServiceError.new(:NOT_FOUND)
        change!(user)
        user
      end

      def now = @now
      def conflict!(key) = raise(ServiceError.new(:STATE_CONFLICT, I18n.t("identity.admin.errors.#{key}")))

      def audit(user, action, old_value: nil, new_value: nil)
        Audit.record(action:, study: :global, target: user, target_ref: user.login, old_value:, new_value:, reason:)
      end

      def mail(user, action, **params) = Notify.mail(IdentityMailer, action, **Recipient.of(user), **params)
    end

    # 利用者情報の変更（氏名・メール。DS-02 3.1。2026-12-19 のユーザーの決定）。メールを変えると、ログイン ID も新しいメール（小文字）に
    # 変わる（決定 5）。前の ID は DB のトリガが user_login_history に残し、ほかの人には使わせない（URS-ESG-004）。確かめを待たずに
    # すぐ変え、変更前と変更後の両方のアドレスに知らせる。招待中の人は、前の招待のリンクを使えなくし、新しいアドレスに招待を送り直す。
    # 氏名だけの変更は今のアドレスに知らせる。監査証跡 user.update（変えた項目の前後）。パスワード・多要素認証・セッションは変えない
    class UpdateProfile < Base
      NAME_MAX = 100

      private

      # 画面の知らせの文を選ぶため、メールを変えたか（moved）も返す
      def perform
        user = super
        { user:, moved: @moved }
      end

      def validate!
        super
        @name_ja = options[:name_ja].to_s.strip
        @name_en = options[:name_en].to_s.strip.presence
        @email = options[:email].to_s.strip
        invalid!(:name_required) if @name_ja.empty?
        invalid!(:name_too_long) if [ @name_ja, @name_en.to_s ].any? { _1.length > NAME_MAX }
        invalid!(:email_format) unless @email.match?(User::EMAIL_FORMAT)
        invalid!(:login_format) unless @email.downcase.match?(User::LOGIN_FORMAT)
      end

      def invalid!(key) = raise(ServiceError.new(:INVALID_INPUT, I18n.t("identity.admin.profile.errors.#{key}", max: NAME_MAX)))

      def change!(user)
        old = { login: user.login, name_ja: user.name_ja, name_en: user.name_en, email: user.email }
        moved = @moved = @email.downcase != user.email.to_s.downcase
        new = { login: moved ? @email.downcase : user.login, name_ja: @name_ja, name_en: @name_en, email: @email }
        changed = new.keys.reject { old[_1] == new[_1] }
        conflict!(:no_change) if changed.empty?
        check_address!(user) if moved

        user.update!(**new)
        audit(user, "user.update", old_value: old.slice(*changed), new_value: new.slice(*changed))
        moved ? notify_moved!(user, old) : mail(user, :profile_changed, at: now, login: user.login)
      end

      def check_address!(user)
        others = User.where(kind: "human").where.not(id: user.id)
        conflict!(:email_taken) if others.exists?([ "lower(email) = ?", @email.downcase ])
        key = User.login_conflict(@email.downcase, except: user.id)
        conflict!(key) if key
      end

      # 前のアドレスには変わったことだけ（新しいアドレスは書かない）。新しいアドレスには新しいログイン ID（招待中なら招待のリンク）
      def notify_moved!(user, old)
        Notify.mail(IdentityMailer, :email_changed_old, **Recipient.of(user).merge(to: old[:email]), at: now, login: old[:login])
        if user.invited?
          Invitation.send_link!(ctx, user, now:)
          Audit.record(action: "user.invite", study: :global, target: user, target_ref: user.login, new_value: { resent: true })
        else
          mail(user, :email_changed_new, at: now, login: user.login, old_login: old[:login])
        end
      end
    end

    # ロックの解除（自動解除の 30 分より前に）
    class Unlock < Base
      private

      def change!(user)
        conflict!(:not_locked) unless user.locked?
        user.update!(locked_at: nil, lock_reason: nil, failed_attempts: 0)
        audit(user, "user.unlock", old_value: { locked: true }, new_value: { locked: false })
        mail(user, :account_unlocked)
      end
    end

    # 無効化（招待中の人も。セッションを終了し、OAuth のトークンと未使用のリンクを無効にする）
    class Disable < Base
      private

      def change!(user)
        conflict!(:already_disabled) if user.disabled?
        old = user.status
        user.update!(status: "disabled", disabled_at: now, disabled_reason: "admin")
        Disabling.after_disable!(user, now:)
        audit(user, "user.disable", old_value: { status: old }, new_value: { status: "disabled", disabled_reason: "admin" })
        mail(user, :account_disabled, reason: "admin")
      end
    end

    # 再有効化（有効化が済んでいなければ招待中に戻す。招待のリンクは再送する）
    class Enable < Base
      private

      def change!(user)
        conflict!(:not_disabled) unless user.disabled?
        status = user.activated_at ? "active" : "invited"
        user.update!(status:, disabled_at: nil, disabled_reason: nil, failed_attempts: 0, last_used_at: now)
        audit(user, "user.enable", old_value: { status: "disabled" }, new_value: { status: })
        mail(user, :account_enabled)
      end
    end

    # 多要素認証のリセット（端末と復旧コードの両方を失くしたとき。DS-02 5.3）。本人確認の方法を記録する。
    # 次回のログインでは、パスワードの確認の後に TOTP の登録画面を出す（mfa_reenroll_required）
    class ResetMfa < Base
      private

      def validate!
        super
        method = options[:verification_method].to_s
        note = options[:verification_note].to_s.strip
        unless User::VERIFICATION_METHODS.include?(method)
          raise ServiceError.new(:INVALID_INPUT, I18n.t("identity.invite.errors.verification_method"))
        end
        raise ServiceError.new(:INVALID_INPUT, I18n.t("identity.invite.errors.verification_note")) if method == "other" && note.empty?
      end

      def change!(user)
        conflict!(:not_active) unless user.active?
        MfaCredential.where(user_id: user.id, disabled_at: nil)
                     .update_all(disabled_at: now, disabled_by: ctx.actor.id, disable_reason: "admin_reset")
        MfaRecoveryCode.usable.where(user_id: user.id).update_all(invalidated_at: now)
        user.update!(mfa_reenroll_required: true)
        Sessions.end_all!(user, "mfa_reset", now:)
        OauthRevocation.revoke_all!(user, reason: "mfa_reset", now:)
        audit(user, "user.mfa_reset", new_value: { mfa_reset: true, verification_method: options[:verification_method].to_s,
                                                   verification_note: options[:verification_note].to_s.strip.presence }.compact)
        mail(user, :mfa_reset)
      end
    end

    # セッションの強制終了（DS-02 7.2 の admin）
    class EndSessions < Base
      private

      def change!(user)
        count = Sessions.end_all!(user, "admin", now:)
        audit(user, "user.sessions_end", new_value: { sessions_ended: count })
      end
    end

    # OAuth の認可（接続中のアプリ）の失効（DS-02 11.7。options[:family] = oauth_grant_families の ID）
    class RevokeOauthGrant < Base
      private

      def change!(user)
        family = OauthGrantFamily.lock.find_by(id: options[:family].to_s, user_id: user.id) or raise ServiceError.new(:NOT_FOUND)
        conflict!(:grant_not_active) unless OauthGrants.revoke!(family, "admin_revoked", now:)
        audit(user, "oauth_grant.revoke", old_value: { grant: family.id, client: family.application.uid, revoked: false },
                                          new_value: { grant: family.id, revoked: true, revoke_reason: "admin_revoked" })
      end
    end

    # 本人に再設定のリンクを送る（管理者が利用者のパスワードを知る経路は作らない。DS-02 4.4）
    class SendPasswordReset < Base
      private

      def validate!
        raise ServiceError.new(:REASON_REQUIRED) if reason.empty?
      end

      def change!(user)
        conflict!(:not_active) unless user.active?
        conflict!(:locked) if user.locked? && user.unlock_at > now
        conflict!(:reset_limit) unless PasswordReset.send_link!(user, created_by: ctx.actor.id, now:)
        audit(user, "user.password_reset_sent", new_value: { password_reset_sent: true })
      end
    end
  end
end
