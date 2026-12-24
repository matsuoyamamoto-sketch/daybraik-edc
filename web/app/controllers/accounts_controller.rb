# 自分のアカウント（DS-02 4 章、5.2）: パスワードの期限、復旧コードの残りと作り直し、氏名の変更（3.1。2026-12-19）、
# 表示の設定（言語・タイムゾーン。3.1、DS-01 9 章。段階 20 の 20-6）
class AccountsController < ApplicationController
  before_action { @nav_active = "account" }

  def show
    remaining = Db::Scope.read(request_ctx, studies: []) { Identity::RecoveryCodes.remaining(Current.actor) }
    user = Current.actor
    render inertia: "Accounts/Show", props: {
      account: { login: user.login, email: user.email, name_ja: user.name_ja, name_en: user.name_en.to_s,
                 password_expires_at: helpers.local_time(user.password_expires_at),
                 recovery_remaining: remaining, recovery_low: remaining <= Identity::Settings.recovery_codes_low,
                 locale: user.locale, time_zone: user.time_zone,
                 locale_label: Identity::DisplaySettings::LOCALES[user.locale], time_zone_label: Identity::DisplaySettings.time_zone_label(user.time_zone) },
      display: { locales: Identity::DisplaySettings.locale_options, time_zones: Identity::DisplaySettings.time_zone_options },
      urls: { password: edit_password_path, recovery_codes: new_recovery_codes_path, connections: connections_path, name: account_name_path,
              display: account_display_path }
    }
  end

  # 本人による氏名の変更（メールは利用者の管理者だけ。DS-02 3.1）
  def update_name
    result = Identity::UpdateOwnName.call(request_ctx, name_ja: params[:name_ja], name_en: params[:name_en])
    redirect_result(result, account_path) { t("account.name_updated") }
  end

  # 本人による表示の設定の変更。知らせは変えた後の言語で（次の画面からその言語になるため）
  def update_display
    result = Identity::UpdateOwnDisplay.call(request_ctx, locale: params[:locale], time_zone: params[:time_zone])
    redirect_result(result, account_path) { t("account.display_updated", locale: result.value.locale) }
  end

  def new_recovery_codes
    render inertia: "Accounts/NewRecoveryCodes", props: { urls: { create: recovery_codes_path } }
  end

  def create_recovery_codes
    result = Identity::RegenerateRecoveryCodes.call(request_ctx, password: params[:current_password])
    return if locked_out?(result)
    return back_with_failure(result, new_recovery_codes_path) if result.failure?

    render inertia: "Accounts/RecoveryCodes", props: { codes: result.value, continue_path: account_path }
  end
end
