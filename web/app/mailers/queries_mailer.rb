# frozen_string_literal: true

# 施設への未回答のクエリのまとめ（DS-07 9 章、決定 4）。本文は試験・施設・件数・リンクだけ（臨床データ・症例番号・クエリの文面は
# 書かない）。引数は値だけ（Queries::DailyDigest が積み、コミットの後に送る）
class QueriesMailer < ApplicationMailer
  def daily_digest
    I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
      args = params.slice(:study, :site, :count, :new, :oldest, :url)
      @body = I18n.t("queries.digest_mail.body", **args)
      mail(to: params.fetch(:to), subject: I18n.t("queries.digest_mail.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end
end
