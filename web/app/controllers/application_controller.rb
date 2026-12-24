class ApplicationController < ActionController::Base
  # 臨床データを共用の PC のブラウザのキャッシュに残さない（OI-B34）。ログインへのリダイレクトや 403 にも付くよう、最初に行う
  before_action :cache_no_store

  include Authentication
  include StudyPage
  include InertiaPages
  include ServiceResponses

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  helper_method :admin_user?, :global_audit_user?, :password_expiry_notice

  private

  # 利用者の管理の画面を出すか（全体の user.admin）
  def admin_user?
    return false unless Current.actor

    @admin_user = Access::Policy.allowed?(request_ctx, "user.admin") if @admin_user.nil?
    @admin_user
  end

  # 医療機関の辞書の画面を出すか（全体の institution.manage。DS-04 21 章）
  def institution_manager?
    return false unless Current.actor

    @institution_manager = Access::Policy.allowed?(request_ctx, "institution.manage") if @institution_manager.nil?
    @institution_manager
  end

  # 全体の監査証跡の画面を出すか（全体の audit.read_global。DS-12 8.1）
  # 全体のアーカイブの画面（DS-13。段階 16 の 16-5）: 全体の archive.manage か archive.approve
  def archive_user?
    return false unless Current.actor

    if @archive_user.nil?
      @archive_user = Access::Policy::ARCHIVE_PERMISSIONS.any? { Access::Policy.allowed?(request_ctx, _1) }
    end
    @archive_user
  end

  def global_audit_user?
    return false unless Current.actor

    @global_audit_user = Access::Policy.allowed?(request_ctx, "audit.read_global") if @global_audit_user.nil?
    @global_audit_user
  end

  # パスワードの期限の予告（DS-02 2 章: 14 日前から画面で）。期限の日時を返す
  def password_expiry_notice
    expires_at = Current.actor&.password_expires_at or return nil
    days = Identity::Settings.password_expiry_notice_days.max
    expires_at if expires_at > Time.current && expires_at <= days.days.from_now
  end

  def rate_limited! = render(plain: t("errors.codes.RATE_LIMITED"), status: :too_many_requests)

  # ログイン中の利用者の文脈（DS-01 2 章）。テスト用の役に切り替えていれば、その役で判定する（DS-01 5.7）。
  # test_role: false は本人のふだんの文脈（テスト用の役の切り替え・やめる）
  def request_ctx(test_role: true)
    RequestContext.web(actor: Current.actor, request_id: Current.request_id, client_ip: Current.client_ip,
                       user_agent: Current.user_agent, test_assignment_id: test_role ? Current.test_role&.active&.id : nil)
  end

  # 未ログインの処理の文脈（操作者はシステム利用者、経路は web）
  def anonymous_ctx
    RequestContext.system(channel: "web", request_id: Current.request_id, client_ip: Current.client_ip,
                          user_agent: Current.user_agent)
  end

  # 画面の要求は、ビューの描画まで含めて Db::Scope の中で実行する（DS-01 4.3。遅延読み込みが外で 0 件にならないように）
  def within_read_scope(studies)
    Db::Scope.read(request_ctx, studies:) { yield }
  end

  # パスワードの規則（新しいパスワードの欄。DS-02 2 章）
  def password_rules_props
    { rules: Identity::PasswordPolicy.rules_text, min: Identity::Settings.password_min_length,
      max: Identity::Settings.password_max_length }
  end

  # 多要素認証の登録の QR（サーバが作る SVG）と手入力用の鍵
  def enrollment_props(enrollment) = { qr_svg: helpers.totp_qr_svg(enrollment.uri).to_str, secret: enrollment.secret }

  # 送信の失敗を、元の画面へのリダイレクト（お知らせは alert）にする。Inertia は応答の画面を要求の URL に置くため、送信先と画面の
  # URL が違う画面で失敗の画面をそのまま返すと、再読み込みで画面が出ない。入力は画面の状態（preserveState）に残る
  def back_with_failure(result, to)
    return head(:not_found) if result.code == :NOT_FOUND

    redirect_to to, alert: result.message
  end

  # ロックされたら（セッションも終わっている）ログイン画面へ
  def locked_out?(result)
    return false unless result.failure? && result.details[:locked]

    delete_session_cookie
    redirect_to login_path(reason: "locked")
    true
  end
end
