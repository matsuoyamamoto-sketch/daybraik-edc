# frozen_string_literal: true

module Mcp
  # 1 日の MCP の読み取り数の警告（DS-08 7 章、決定 2、9）。宛先はその試験で alert.receive を持つ人（試験の管理者）。
  # 本文に症例番号・臨床データを書かない（基本設計書 決定 6）。引数は値だけ（Mcp::ReadLog が積み、コミットの後に送る）
  class ReadWarningMailer < ApplicationMailer
    def read_warning
      I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
        @body = I18n.t("mcp.read_warning_mail.body", name: params[:name], study: params.fetch(:study),
                                                      user_name: params.fetch(:user_name), login: params.fetch(:login),
                                                      subjects_today: params.fetch(:subjects_today), threshold: params.fetch(:threshold),
                                                      url: params.fetch(:url))
        mail(to: params.fetch(:to), subject: I18n.t("mcp.read_warning_mail.subject", study: params.fetch(:study)),
             template_name: "notice")
      end
    end
  end
end
