# frozen_string_literal: true

# Identity の通知メール（DS-02 12 章）。件名と本文は利用者の言語（ja / en）。
# 引数（params）は値だけ: to・name・locale・time_zone と、メールごとの値。リンクの値（token）はメールの中でだけ URL にする
class IdentityMailer < ApplicationMailer
  def invitation = compose(url: invitation_url(token: params.fetch(:token)), expires_at: time(:expires_at))
  def password_reset = compose(url: password_reset_url(token: params.fetch(:token)), expires_at: time(:expires_at))
  def password_changed = compose(at: time(:at))
  def password_expiring = compose(expires_at: time(:expires_at), url: edit_password_url)
  def account_locked = compose(unlock_at: time(:unlock_at))
  def account_locked_admin = compose(locked_at: time(:locked_at), user_name: params.fetch(:user_name))
  def account_unlocked = compose
  def account_disabled = compose(reason: I18n.t("identity_mailer.disabled_reasons.#{params.fetch(:reason)}", locale: lang))
  def account_enabled = compose
  def recovery_code_used = compose(remaining: params.fetch(:remaining), at: time(:at))
  def mfa_reset = compose
  # 利用者情報の変更（DS-02 3.1。2026-12-19）: 氏名だけ（今のアドレス）、メールの変更（前のアドレスと新しいアドレス）
  def profile_changed = compose(at: time(:at))
  def email_changed_old = compose(at: time(:at))
  def email_changed_new = compose(at: time(:at), old_login: params.fetch(:old_login))
  # OAuth（DS-02 11 章、12 章）: 新しい接続、トークンの再利用の検出（本人と利用者の管理者）
  def oauth_connected = compose(client: params.fetch(:client), at: time(:at), url: connections_url)
  def token_reuse_detected = compose(at: time(:at), url: connections_url)
  def token_reuse_detected_admin = compose(at: time(:at), user_name: params.fetch(:user_name))
  # 管理者権限の付け外し（DS-02 3.1。本人と、ほかの利用者の管理者。2026-12-14）。いっぺんに付けたロールは 1 通に並べる
  def global_role_grant = compose(**global_role_values)
  def global_role_revoke = compose(**global_role_values)
  def global_role_admin
    compose(**global_role_values, user_name: params.fetch(:user_name),
            op: I18n.t("identity_mailer.global_role_ops.#{params.fetch(:op)}", locale: lang))
  end

  private

  def lang = params[:locale].to_s == "en" ? :en : :ja

  # ロールを 1 行ずつ（宛先の言語の名前とコード）
  def global_role_values
    roles = params.fetch(:roles).map do |r|
      r = r.to_h.transform_keys(&:to_sym)
      lang == :en ? "- #{r[:name_en].presence || r.fetch(:name_ja)} (#{r.fetch(:code)})" : "・#{r.fetch(:name_ja)}（#{r.fetch(:code)}）"
    end
    { roles: roles.join("\n"), actor: params.fetch(:actor), reason: params.fetch(:reason) }
  end

  def time(key)
    value = params.fetch(key)
    I18n.l(value.in_time_zone(params[:time_zone].presence || "Asia/Tokyo"), format: :long, locale: lang)
  end

  def compose(**values)
    I18n.with_locale(lang) do
      @body = I18n.t("identity_mailer.#{action_name}.body", name: params[:name], login: params[:login],
                                                           login_url: login_url, **values)
      mail(to: params.fetch(:to), subject: I18n.t("identity_mailer.#{action_name}.subject"),
           template_name: "notice")
    end
  end
end
