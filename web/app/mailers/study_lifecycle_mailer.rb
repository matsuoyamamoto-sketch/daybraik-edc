# frozen_string_literal: true

# 試験の終了・再開の申請と決定の知らせ（DS-13 6 章。2026-12-18 のユーザーの選択）。理由・コメントは書かない。引数は値だけ
class StudyLifecycleMailer < ApplicationMailer
  # 申請。宛先は承認できる人
  def requested
    with_recipient_locale do
      kind = I18n.t("lifecycle.kinds.#{params.fetch(:kind)}")
      @body = I18n.t("lifecycle.mail.requested.body", study: params.fetch(:study), kind:, by: params.fetch(:by),
                                                      at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("lifecycle.mail.requested.subject", study: params.fetch(:study), kind:), template_name: "notice")
    end
  end

  # 決定（承認・却下）。宛先は申請した人
  def decided
    with_recipient_locale do
      kind = I18n.t("lifecycle.kinds.#{params.fetch(:kind)}")
      decision = I18n.t("locks.decisions.#{params.fetch(:decision)}")
      @body = I18n.t("lifecycle.mail.decided.body", study: params.fetch(:study), kind:, decision:, by: params.fetch(:by),
                                                    at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("lifecycle.mail.decided.subject", study: params.fetch(:study), kind:, decision:),
           template_name: "notice")
    end
  end

  private

  def with_recipient_locale(&) = I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja, &)
end
