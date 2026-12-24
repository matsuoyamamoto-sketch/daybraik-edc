# パスワードの再設定（DS-02 4.4）。リンク（?token=…）は最初に開いたときに暗号化 Cookie へ移し、URL から外す
# （ログ・履歴に残る URL を短くする）。その後は Cookie のリンクで、TOTP 又は復旧コード → 新しいパスワード
class PasswordResetsController < ApplicationController
  allow_unauthenticated

  rate_limit to: Identity::Settings.link_rate_per_ip, within: 1.minute, only: %i[create verify update],
             store: RateLimitStore, with: -> { rate_limited! }

  def new
    render inertia: "PasswordResets/New", props: { urls: { create: forgot_password_path, login: login_path } }
  end

  def create
    Identity::PasswordReset.request(anonymous_ctx, identifier: params[:identifier])
    redirect_to login_path, notice: t("identity.reset.requested")
  end

  def edit
    if params[:token].present?
      write_temp_cookie(reset_cookie_name, { "t" => params[:token].to_s[0, 128] },
                        expires: Identity::Settings.password_reset_valid_for.from_now)
      return redirect_to(password_reset_path)
    end
    return render_invalid unless Identity::PasswordReset.usable?(anonymous_ctx, token: reset_token)

    reset_grant ? render_edit : render_verify
  end

  def verify
    result = Identity::PasswordReset.verify(anonymous_ctx, token: reset_token, code: params[:code])
    return invalid_link if result.details[:invalid_link]
    return back_with_failure(result, password_reset_path) if result.failure?

    state = reset_state.merge("g" => result.value.to_cookie)
    write_temp_cookie(reset_cookie_name, state, expires: result.value.expires_at)
    redirect_to password_reset_path
  end

  def update
    result = Identity::PasswordReset.complete(anonymous_ctx, token: reset_token, grant: reset_grant,
                                                             password: params[:password],
                                                             confirmation: params[:password_confirmation])
    return invalid_link if result.details[:invalid_link]
    return back_with_failure(result, password_reset_path) if result.failure?

    delete_temp_cookie(reset_cookie_name)
    redirect_to login_path, notice: t("identity.reset.completed")
  end

  private

  def reset_cookie_name = Identity::Settings.reset_cookie
  def reset_state = (v = cookies.encrypted[reset_cookie_name]).is_a?(Hash) ? v : {}
  def reset_token = reset_state["t"]
  def reset_grant = Identity::PasswordReset::Grant.from_cookie(reset_state["g"])

  def invalid_link
    delete_temp_cookie(reset_cookie_name)
    render_invalid
  end

  def render_invalid
    render inertia: "Auth/Message", props: { title: t("identity.reset.title"), message: t("identity.reset.invalid_link"),
                                             link: { href: forgot_password_path, label: t("identity.reset.forgot_link") } },
           status: :not_found
  end

  def render_verify = render(inertia: "PasswordResets/Verify", props: { urls: { verify: verify_password_reset_path } })

  def render_edit
    render inertia: "PasswordResets/Edit", props: { password_rules: password_rules_props, urls: { update: password_reset_path } }
  end
end
