# frozen_string_literal: true

# エディットチェックの全例バッチの失敗の通知（DS-06 7 章）。宛先はその試験の DM（check.run）と QA（audit.read）。
# 本文に症例番号・臨床データを書かない。引数は値だけ（Checks::Batch が積み、コミットの後に送る）
class ChecksMailer < ApplicationMailer
  def batch_failed
    I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
      @body = I18n.t("checks.batch_failed_mail.body", study: params.fetch(:study), run_id: params.fetch(:run_id), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("checks.batch_failed_mail.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end
end
