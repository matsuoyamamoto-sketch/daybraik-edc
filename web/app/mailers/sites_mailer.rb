# frozen_string_literal: true

# 施設の登録開始・登録終了・登録再開の知らせ（DS-04 4.4）。本文は試験・施設・日時・リンクだけ（変更理由・症例番号・臨床データは
# 書かない。DS-02 12 章）。引数は値だけ（Sites::Notice が積み、コミットの後に送る）
class SitesMailer < ApplicationMailer
  EVENTS = %w[opened closed reopened].freeze

  def status_changed
    I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
      event = params.fetch(:event).to_s
      raise ArgumentError, "知らない知らせ: #{event}" unless EVENTS.include?(event)

      args = { study: params.fetch(:study), site: params.fetch(:site), at: local_time(params.fetch(:at)), url: params.fetch(:url) }
      @body = I18n.t("sites.mail.#{event}.body", **args)
      mail(to: params.fetch(:to), subject: I18n.t("sites.mail.#{event}.subject", study: args[:study], site: args[:site]),
           template_name: "notice")
    end
  end
end
