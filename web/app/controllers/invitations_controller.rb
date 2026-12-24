# 招待のリンクからの有効化（DS-02 9 章、6.2）: パスワードの設定 → TOTP の登録 → 復旧コードの確認 → ログイン。
# リンク（?token=…）は最初に開いたときに暗号化 Cookie へ移し、URL から外す
class InvitationsController < ApplicationController
  allow_unauthenticated

  rate_limit to: Identity::Settings.link_rate_per_ip, within: 1.minute, only: %i[password activate],
             store: RateLimitStore, with: -> { rate_limited! }

  def show
    if params[:token].present?
      write_temp_cookie(invitation_cookie_name, { "t" => params[:token].to_s[0, 128] },
                        expires: Identity::Settings.invitation_valid_for.from_now)
      return redirect_to(invitation_path)
    end
    load_state or return invalid_link

    @state[:step] == :password ? render_password : render_mfa
  end

  def password
    result = Identity::Invitation.set_password(anonymous_ctx, token: invitation_token, password: params[:password],
                                                              confirmation: params[:password_confirmation])
    return invalid_link if result.details[:invalid_link]

    if result.success?
      redirect_to invitation_path
    else
      load_state or return invalid_link
      back_with_failure(result, invitation_path)
    end
  end

  def activate
    result = Identity::Invitation.activate(anonymous_ctx, token: invitation_token, code: params[:code])
    return invalid_link if result.details[:invalid_link]

    if result.success?
      delete_temp_cookie(invitation_cookie_name)
      reset_session
      start_session_cookie(result.value)
      render inertia: "Auth/RecoveryCodes", props: { codes: result.details[:recovery_codes], continue_path: root_path }
    else
      load_state or return invalid_link
      back_with_failure(result, invitation_path)
    end
  end

  private

  def invitation_cookie_name = Identity::Settings.invitation_cookie
  def invitation_token = (v = cookies.encrypted[invitation_cookie_name]).is_a?(Hash) ? v["t"] : nil

  def load_state
    @state = Identity::Invitation.state(anonymous_ctx, token: invitation_token) or return false
    @user = @state[:user]
    @enrollment = TotpEnrollment.new(@state[:credential], login: @user.login) if @state[:credential]
    true
  end

  def invalid_link
    delete_temp_cookie(invitation_cookie_name)
    render inertia: "Auth/Message", props: { title: t("identity.invite.accept_title"), message: t("identity.invite.invalid_link") },
           status: :not_found
  end

  def render_password
    render inertia: "Invitations/Password", props: { user: { name: @user.display_name, login: @user.login },
                                                     password_rules: password_rules_props, urls: { password: invitation_password_path } }
  end

  def render_mfa
    render inertia: "Invitations/Mfa", props: { enrollment: enrollment_props(@enrollment), urls: { activate: invitation_activate_path } }
  end
end
