# 本人によるパスワードの変更（DS-02 4.2）。期限切れ（4.3）のときは、この画面だけを使える
class PasswordsController < ApplicationController
  allow_expired_password

  def edit
    render_edit
  end

  def update
    result = Identity::ChangePassword.call(request_ctx, session: Current.user_session,
                                                        current_password: params[:current_password],
                                                        new_password: params[:password],
                                                        confirmation: params[:password_confirmation])
    return if locked_out?(result)

    if result.success?
      redirect_to root_path, notice: t("identity.password.changed")
    else
      back_with_failure(result, edit_password_path)
    end
  end

  private

  def render_edit
    render inertia: "Passwords/Edit", props: { expired: Current.actor.password_expired?, password_rules: password_rules_props,
                                               urls: { update: password_path } }
  end
end
