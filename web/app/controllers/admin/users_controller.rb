module Admin
  # 利用者の管理（DS-02 3.1、4.4、5.3、7.2）。全体の user.admin を持つ人が使う。
  # 管理者権限の付け外しと、管理者権限を付けた招待（DS-01 5.6。2026-12-14 のユーザーの決定）もここで行う
  class UsersController < ApplicationController
    OPERATIONS = {
      "unlock" => Identity::Admin::Unlock, "disable" => Identity::Admin::Disable, "enable" => Identity::Admin::Enable,
      "reset_mfa" => Identity::Admin::ResetMfa, "end_sessions" => Identity::Admin::EndSessions,
      "send_password_reset" => Identity::Admin::SendPasswordReset, "revoke_oauth" => Identity::Admin::RevokeOauthGrant
    }.freeze

    # 理由だけで行う操作（多要素認証のリセットと接続の失効は別の欄）
    REASON_OPERATIONS = %w[unlock disable enable end_sessions send_password_reset].freeze

    before_action :authorize_admin
    before_action { @nav_active = "admin_users" }

    def index
      query = params[:q].to_s.strip
      within_read_scope([]) do
        rel = User.where(kind: "human").order(:login)
        if query.present?
          like = "%#{User.sanitize_sql_like(query.downcase)}%"
          rel = rel.where("lower(login) LIKE :q OR lower(email) LIKE :q OR lower(name_ja) LIKE :q OR lower(coalesce(name_en, '')) LIKE :q", q: like)
        end
        list = rel.limit(200).to_a
        global = RoleAssignment.active.where(study_id: nil, user_id: list.map(&:id)).joins(:role).order("roles.code")
                               .pluck(:user_id, "roles.code").group_by(&:first).transform_values { |v| v.map(&:last) }
        users = list.map do |u|
          { id: u.id, login: u.login, name: u.display_name, status: t("members.statuses.#{u.status}"),
            locked: (t("admin.users.locked_until", time: helpers.local_time(u.unlock_at)) if u.locked?),
            global_roles: global.fetch(u.id, []).join(" "),
            last_login_at: helpers.local_time(u.last_login_at), url: admin_user_path(u) }
        end
        render inertia: "Admin/Users/Index", props: {
          query:, users:, roles: grantable_roles,
          locales: [ { value: "ja", label: "日本語" }, { value: "en", label: "English" } ],
          verification_methods:, urls: { index: admin_users_path, invite: admin_users_path }
        }
      end
    end

    def show
      within_read_scope(:all) do
        user = User.find_by(id: params[:id], kind: "human") or next head(:not_found)
        assignments = RoleAssignment.active.where(user_id: user.id).includes(:role).order(:granted_at).to_a
        global, study = assignments.partition { _1.study_id.nil? }
        study_oids = Study.where(id: study.map(&:study_id)).pluck(:id, :oid).to_h
        held = global.map(&:role_id)
        render inertia: "Admin/Users/Show", props: {
          user: user_props(user),
          global_roles: global.map do |a|
            { id: a.id, label: role_label(a.role), granted_at: helpers.local_time(a.granted_at),
              revoke_url: admin_user_global_role_revoke_path(user, a.id) }
          end,
          grantable_roles: grantable_roles.reject { held.include?(_1[:value].to_i) },
          grant_url: admin_user_global_roles_path(user),
          resend_url: (admin_user_resend_path(user) if user.invited?),
          assignments: study.map { "#{study_oids[_1.study_id]} / #{_1.role.code}" },
          grants: Identity::OauthGrants.active_for(user).map do |g|
            { id: g.id, client: g.application.name, authorized_at: helpers.local_time(g.created_at), scopes: g.scope_list.join(" ") }
          end,
          operations: REASON_OPERATIONS.map { { key: _1, label: t("admin.users.ops.#{_1}"), url: admin_user_operation_path(user, _1) } },
          reset_mfa: { label: t("admin.users.ops.reset_mfa"), url: admin_user_operation_path(user, "reset_mfa") },
          revoke_url: admin_user_operation_path(user, "revoke_oauth"),
          verification_methods:,
          # 利用者情報の変更（DS-02 3.1。2026-12-19）。自分は変えられない（氏名はアカウントの画面で）
          profile: { name_ja: user.name_ja, name_en: user.name_en.to_s, email: user.email.to_s, login: user.login,
                     url: (admin_user_profile_path(user) unless user.id == Current.actor.id) },
          previous_logins: user.login_histories.order(:replaced_at).map do |h|
            { login: h.login, replaced_at: helpers.local_time(h.replaced_at) }
          end
        }
      end
    end

    # 招待（管理者権限は選んだときだけ付ける。試験に入らない人と、試験を作る前の最初の DM・LEAD_DM のため。既存のメールなら付与だけ）
    def invite
      p = params.permit(:email, :name_ja, :name_en, :locale, :verification_method, :verification_note, :reason, role_ids: [])
      result = Identity::Invite.call(request_ctx, study: nil, email: p[:email], name_ja: p[:name_ja], name_en: p[:name_en],
                                                  locale: p[:locale].presence || "ja", roles: role_ids(p[:role_ids]),
                                                  verification_method: p[:verification_method],
                                                  verification_note: p[:verification_note], reason: p[:reason])
      return back_with_failure(result, admin_users_path) unless result.success?

      key = result.value[:invited] ? "invited" : "granted"
      redirect_to admin_user_path(result.value[:user]), notice: t("identity.invite.#{key}", email: result.value[:user].email)
    end

    # いっぺんに複数（チェックボックス。2026-12-14 のユーザーの決定）
    def grant
      result = Access::GlobalGrant.call(request_ctx, user: params[:id], roles: role_ids(params.permit(role_ids: [])[:role_ids]),
                                                     reason: params[:reason])
      finish(result, "admin.users.global_granted")
    end

    def revoke
      result = Access::GlobalRevoke.call(request_ctx, user: Integer(params[:id], exception: false) || 0,
                                                      assignment: Integer(params[:assignment_id], exception: false) || 0,
                                                      reason: params[:reason])
      finish(result, "admin.users.global_revoked")
    end

    def resend
      result = Identity::Invitation.resend(request_ctx, study: nil, user: params[:id])
      finish(result, "identity.invite.resent")
    end

    # 利用者情報の変更（氏名・メール。メールを変えるとログイン ID も変わる。DS-02 3.1。2026-12-19）
    def update_profile
      p = params.permit(:name_ja, :name_en, :email, :reason)
      result = Identity::Admin::UpdateProfile.call(request_ctx, user: params[:id], reason: p[:reason],
                                                                name_ja: p[:name_ja], name_en: p[:name_en], email: p[:email])
      return head(:not_found) if result.code == :NOT_FOUND

      redirect_result(result, admin_user_path(params[:id])) do
        user = result.value[:user]
        key = "profile"
        key = user.invited? ? "profile_moved_invited" : "profile_moved" if result.value[:moved]
        t("identity.admin.done.#{key}", login: user.login)
      end
    end

    def operate
      service = OPERATIONS.fetch(params[:operation]) { return head(:not_found) }
      args = { user: params[:id], reason: params[:reason] }
      args.merge!(verification_method: params[:verification_method], verification_note: params[:verification_note]) if service == Identity::Admin::ResetMfa
      args[:family] = params[:family] if service == Identity::Admin::RevokeOauthGrant
      result = service.call(request_ctx, **args)
      return head(:not_found) if result.code == :NOT_FOUND

      flash_key, message = result.success? ? [ :notice, t("identity.admin.done.#{params[:operation]}") ] : [ :alert, result.message ]
      redirect_to admin_user_path(params[:id]), flash_key => message
    end

    private

    def role_ids(values) = Array(values).map { Integer(_1, exception: false) || 0 }

    def finish(result, done_key) = redirect_result(result, admin_user_path(params[:id])) { t(done_key) }

    # 今の環境で付けられる標準の管理者権限（DB に入っているもの。Access::GlobalRoles）
    def grantable_roles
      codes = Access::GlobalRoles.for_env.map { _1["code"] }
      Role.where(study_id: nil, code: codes, active: true).to_a.select { Access::GlobalRoles.grantable?(_1) }
          .sort_by { codes.index(_1.code) }.map { { value: _1.id.to_s, label: role_label(_1) } }
    end

    def role_label(role)
      name = Localized.pick(role.name_ja, role.name_en)
      I18n.locale.to_s == "en" ? "#{role.code} (#{name})" : "#{role.code}（#{name}）"
    end

    def verification_methods = User::VERIFICATION_METHODS.map { { value: _1, label: t("members.methods.#{_1}") } }

    def user_props(user)
      yes_no = ->(flag) { t(flag ? "admin.users.flag_yes" : "admin.users.flag_no") }
      mfa = yes_no.call(MfaCredential.usable.exists?(user_id: user.id))
      mfa += "（#{t('admin.users.reenroll_required')}）" if user.mfa_reenroll_required
      { login: user.login, name: [ user.name_ja, user.name_en.presence ].compact.join(" / "), email: user.email,
        status: t("members.statuses.#{user.status}"),
        locked: user.locked? ? t("admin.users.locked_until", time: helpers.local_time(user.unlock_at)) : yes_no.call(false),
        mfa:, recovery_remaining: Identity::RecoveryCodes.remaining(user),
        sessions: UserSession.active.where(user_id: user.id).count, last_login_at: helpers.local_time(user.last_login_at),
        password_expires_at: helpers.local_time(user.password_expires_at),
        # 表示の設定は本人だけが変える（ここは見るだけ。段階 20 の 20-6）
        locale: Identity::DisplaySettings::LOCALES[user.locale], time_zone: Identity::DisplaySettings.time_zone_label(user.time_zone) }
    end

    def authorize_admin
      Access::Policy.authorize!(request_ctx, "user.admin")
    rescue ServiceError
      head :forbidden
    end
  end
end
