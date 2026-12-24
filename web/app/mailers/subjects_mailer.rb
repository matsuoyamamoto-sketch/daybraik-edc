# frozen_string_literal: true

# Visit の予定の週 1 回のまとめ（DS-05 7.2）。本文は試験・施設・件数・入力の猶予日数・リンクだけ（症例番号・日付・臨床データは書かない）。
# 引数は値だけ（Subjects::ScheduleDigest が積み、コミットの後に送る）
class SubjectsMailer < ApplicationMailer
  def visit_digest
    I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
      args = params.slice(:study, :site, :count, :grace, :url)
      @body = I18n.t("subjects.schedule_mail.body", **args)
      mail(to: params.fetch(:to), subject: I18n.t("subjects.schedule_mail.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end
end
