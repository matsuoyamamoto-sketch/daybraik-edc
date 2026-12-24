# ログイン・ログアウト（DS-02 6 章、7 章）。多要素認証のリセットの後は、TOTP の確認の代わりに登録（5.3）
class SessionsController < ApplicationController
  END_REASONS = %w[logout idle_timeout absolute_timeout superseded password_changed mfa_reset locked disabled admin].freeze

  allow_unauthenticated only: %i[new create otp verify_otp enroll verify_enroll]
  allow_expired_password only: :destroy

  # 既定の CSP（config/initializers）に、OAuth のリダイレクト先だけを足す
  content_security_policy only: %i[new create otp verify_otp] do |policy|
    policy.form_action :self, *oauth_redirect_origins
  end

  # 総当たりの抑止（DS-02 2 章: 同じ IP から 1 分 10 回、同じログイン ID に 1 分 5 回）。WAF の IP 単位の規則と併用
  rate_limit to: Identity::Settings.login_rate_per_ip, within: 1.minute, only: %i[create verify_otp verify_enroll],
             store: RateLimitStore, with: -> { rate_limited! }
  rate_limit to: Identity::Settings.login_rate_per_login, within: 1.minute, only: :create, name: "login",
             by: -> { params[:login].to_s.strip.downcase[0, 64] }, store: RateLimitStore, with: -> { rate_limited! }

  def new
    render_new
  end

  def create
    result = Identity::PasswordStep.call(anonymous_ctx, login: params[:login], password: params[:password])
    if result.success?
      write_temp_cookie(pending_cookie_name, result.value.to_cookie, expires: result.value.expires_at)
      redirect_to result.value.enroll ? login_enroll_path : login_otp_path
    else
      flash.now[:alert] = result.message
      render_new(status: :unprocessable_content)
    end
  end

  def otp
    pending = pending_login
    return redirect_to(login_path) if pending.nil? || pending.enroll

    render inertia: "Sessions/Otp", props: { urls: { verify: login_otp_path } }
  end

  def verify_otp
    pending = pending_login or return redirect_to(login_path)

    result = Identity::OtpStep.call(anonymous_ctx, pending:, code: params[:code])
    if result.success?
      finish_login(result.value)
      notice_recovery_remaining(result.details[:recovery_remaining])
      go_after_login
    elsif result.details[:restart]
      delete_temp_cookie(pending_cookie_name)
      redirect_to login_path, alert: result.message
    else
      flash.now[:alert] = result.message
      render inertia: "Sessions/Otp", props: { urls: { verify: login_otp_path } }, status: :unprocessable_content
    end
  end

  # 多要素認証のリセットの後: TOTP の登録
  def enroll
    result = Identity::EnrollStep.prepare(anonymous_ctx, pending: pending_login)
    return restart_login(result) if result.failure?

    render_enroll(result.value)
  end

  def verify_enroll
    pending = pending_login
    result = Identity::EnrollStep.call(anonymous_ctx, pending:, code: params[:code])
    if result.success?
      finish_login(result.value)
      render inertia: "Auth/RecoveryCodes", props: { codes: result.details[:recovery_codes], continue_path: after_login_path }
    elsif result.details[:restart]
      restart_login(result)
    else
      prepared = Identity::EnrollStep.prepare(anonymous_ctx, pending:)
      return restart_login(prepared) if prepared.failure?

      flash.now[:alert] = result.message
      render_enroll(prepared.value, status: :unprocessable_content)
    end
  end

  # 無操作の時間切れの予告の「延長」（DS-02 7 章）。require_login が last_seen_at を更新する（1 分に 1 回まで。予告は 25 分の時点）
  def keepalive = head(:no_content)

  def destroy
    Identity::Logout.call(request_ctx, session: Current.user_session)
    delete_session_cookie
    redirect_to login_path(reason: "logout")
  end

  private

  def pending_login = Identity::PendingLogin.from_cookie(cookies.encrypted[pending_cookie_name])

  # ログインの画面。ここへ来たら、ブラウザの履歴の暗号化の鍵を捨てる（ログアウト・時間切れの後に戻るボタンで前の画面の値を
  # 読ませない。2026-12-08 のユーザーの決定）
  def render_new(status: :ok)
    ended = t("identity.ended.#{params[:reason]}") if END_REASONS.include?(params[:reason])
    render inertia: "Sessions/New", props: { ended_message: ended, urls: { create: login_path, forgot: forgot_password_path } },
           clear_history: true, status:
  end

  def render_enroll(enrollment, status: :ok)
    render inertia: "Sessions/Enroll", props: { enrollment: enrollment_props(enrollment), urls: { verify: login_enroll_path } }, status:
  end

  # ログインの後の行き先へ。OAuth の認可の画面へ戻るときは、全体を読み込み直す（同意の画面から外部のリダイレクト先へ移るため）
  def go_after_login
    path = after_login_path
    return inertia_location(path) if request.inertia? && path != root_path

    redirect_to path
  end

  def finish_login(token)
    delete_temp_cookie(pending_cookie_name)
    reset_session # 固定化を防ぐ（Rails のセッションも新しくする）
    start_session_cookie(token)
  end

  # ログインの後の行き先。OAuth の認可の画面から来たなら、その画面へ戻る（DS-02 11.2。覚えるのは 10 分、1 回だけ）
  def after_login_path
    path = cookies.encrypted[Mcp::Settings.return_cookie].to_s
    delete_temp_cookie(Mcp::Settings.return_cookie)
    path.start_with?("/oauth/authorize?") ? path : root_path
  end

  # ログインの画面の CSP（DS-02 11.2）。form-action には登録済みの OAuth クライアントのリダイレクト先のオリジンも入れる
  def oauth_redirect_origins = OauthApplication.where(active: true).map(&:redirect_origin).uniq

  def restart_login(result)
    delete_temp_cookie(pending_cookie_name)
    redirect_to login_path, alert: result.message
  end

  def notice_recovery_remaining(remaining)
    return if remaining.nil?

    key = remaining <= Identity::Settings.recovery_codes_low ? "recovery_used_low" : "recovery_used"
    flash[:notice] = t("identity.mfa.#{key}", remaining:)
  end
end
