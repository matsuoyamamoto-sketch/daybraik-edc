# frozen_string_literal: true

# 署名の毎晩の検証の不一致の通知（DS-10 4.3。ユーザーの決定 2026-12-09）。宛先はその試験の audit.read を持つ人（QA）。
# 件数と署名の ID だけを書く（症例番号・臨床データは書かない。DS-02 12 章）。引数は値だけ
class SignaturesMailer < ApplicationMailer
  def verification_mismatch
    with_recipient_locale do
      @body = I18n.t("signatures.mail.mismatch.body", study: params.fetch(:study), count: params.fetch(:count),
                                                      ids: Array(params.fetch(:ids)).join(", "), at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("signatures.mail.mismatch.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end

  private

  def with_recipient_locale(&) = I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja, &)
end
