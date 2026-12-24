# frozen_string_literal: true

# 全体のアーカイブの画面の知らせ（DS-13 6.4・11 章。段階 16 の 16-5）。理由・コメント・臨床データは書かない。引数は値だけ
class ArchiveMailer < ApplicationMailer
  # 廃棄・延長の申請。宛先は全体の archive.approve を持つ人
  def requested
    with_recipient_locale do
      kind = I18n.t("lifecycle.kinds.#{params.fetch(:kind)}")
      @body = I18n.t("archives.mail.requested.body", study: params.fetch(:study), archive: params.fetch(:archive), kind:,
                                                     by: params.fetch(:by), at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("archives.mail.requested.subject", study: params.fetch(:study), kind:), template_name: "notice")
    end
  end

  # 決定（承認・却下）。宛先は申請した人
  def decided
    with_recipient_locale do
      kind = I18n.t("lifecycle.kinds.#{params.fetch(:kind)}")
      decision = I18n.t("locks.decisions.#{params.fetch(:decision)}")
      @body = I18n.t("archives.mail.decided.body", study: params.fetch(:study), archive: params.fetch(:archive), kind:, decision:,
                                                   by: params.fetch(:by), at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("archives.mail.decided.subject", study: params.fetch(:study), kind:, decision:),
           template_name: "notice")
    end
  end

  # 保存期間の満了前の通知（180 日前・30 日前。11.1）。宛先は全体の archive.manage・archive.approve を持つ人
  def due
    with_recipient_locale do
      args = { study: params.fetch(:study), archive: params.fetch(:archive), date: params.fetch(:retain_until), days: params.fetch(:days) }
      @body = I18n.t("archives.mail.due.body", **args, url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("archives.mail.due.subject", **args), template_name: "notice")
    end
  end

  private

  def with_recipient_locale(&) = I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja, &)
end
