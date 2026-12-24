# ログインの確認とセッションの Cookie（DS-02 7 章）
#
# Cookie は __Host-edc_session（Secure・HttpOnly・SameSite=Lax・Path=/）。値はランダム 32 バイト、DB には SHA-256 だけ。
# ログインが要らない画面は allow_unauthenticated で外す。
# パスワードの期限が切れていれば、変更の画面のほかは使わせない（DS-02 4.3。allow_expired_password で外す）
module Authentication
  extend ActiveSupport::Concern

  included do
    before_action :set_current_request
    before_action :require_login
    before_action :require_unexpired_password
  end

  class_methods do
    def allow_unauthenticated(**options)
      skip_before_action :require_login, **options
      skip_before_action :require_unexpired_password, **options
    end

    def allow_expired_password(**options)
      skip_before_action :require_unexpired_password, **options
    end
  end

  private

  def set_current_request
    Current.request_id = request.request_id
    Current.client_ip = request.remote_ip
    Current.user_agent = request.user_agent
    I18n.locale = I18n.default_locale
  end

  def require_login
    status, user_or_reason, session = Identity::SessionAuth.call(anonymous_ctx, token: cookies[session_cookie_name])
    if status == :ok
      Current.actor = user_or_reason
      Current.user_session = session
      I18n.locale = user_or_reason.locale
      # テスト用の役（DS-01 5.7）。使えなくなった役はここで外れる
      Current.test_role = Access::TestRole.load(request_ctx(test_role: false), session)
    else
      reason = status == :ended ? user_or_reason : nil
      delete_session_cookie
      leave_for(login_path(reason:))
    end
  end

  def require_unexpired_password
    leave_for(edit_password_path) if Current.actor&.password_expired?
  end

  # ログイン・パスワードの変更（ERB の画面）へ移す。Inertia の要求は全体の読み込み直し（409 と X-Inertia-Location）、
  # 画面からの JSON の要求（表示条件の再評価・延長）は 401
  def leave_for(url)
    if request.inertia?
      inertia_location(url)
    elsif request.format.json?
      head :unauthorized
    else
      redirect_to url
    end
  end

  def session_cookie_name = Identity::Settings.session_cookie
  def pending_cookie_name = Identity::Settings.pending_cookie

  def cookie_options = { httponly: true, secure: true, same_site: :lax, path: "/" }

  def start_session_cookie(token)
    cookies[session_cookie_name] = cookie_options.merge(value: token)
  end

  def delete_session_cookie
    cookies.delete(session_cookie_name, **cookie_options)
  end

  # 短い間だけ使う暗号化 Cookie（仮のログイン・再設定・招待）
  def write_temp_cookie(name, value, expires:)
    cookies.encrypted[name] = cookie_options.merge(value:, expires:)
  end

  def delete_temp_cookie(name) = cookies.delete(name, **cookie_options)
end
