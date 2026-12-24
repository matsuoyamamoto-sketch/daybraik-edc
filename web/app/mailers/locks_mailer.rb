# frozen_string_literal: true

# ロックの解除の申請と決定の通知（ユーザーの決定 2026-12-09）。症例番号・理由・臨床データは書かない（DS-02 12 章）。引数は値だけ
class LocksMailer < ApplicationMailer
  # 申請（試験・単位の種類・申請者・日時・フリーズとロックの画面へのリンク）。宛先は承認する人
  def release_requested
    with_recipient_locale do
      @body = I18n.t("locks.mail.requested.body", study: params.fetch(:study), target: I18n.t("locks.scopes.#{params.fetch(:scope)}"),
                                                  by: params.fetch(:by), at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("locks.mail.requested.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end

  # 決定（承認・却下）。宛先は申請した人
  def release_decided
    with_recipient_locale do
      decision = I18n.t("locks.decisions.#{params.fetch(:decision)}")
      @body = I18n.t("locks.mail.decided.body", study: params.fetch(:study), target: I18n.t("locks.scopes.#{params.fetch(:scope)}"),
                                                decision:, by: params.fetch(:by), at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("locks.mail.decided.subject", study: params.fetch(:study), decision:), template_name: "notice")
    end
  end

  private

  def with_recipient_locale(&) = I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja, &)
end
