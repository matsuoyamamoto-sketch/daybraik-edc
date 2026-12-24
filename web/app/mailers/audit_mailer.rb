# frozen_string_literal: true

# 監査証跡の連鎖の毎日の検証（DS-01 7.6）の不一致の通知と、毎日の検証が止まったときの通知（job_failed）。不一致の宛先はその試験の audit.read を持つ人（QA）と全体の user.admin を持つ人
# （システム管理者）。試験 OID・最初の不一致の連番・種類だけを書く（臨床データは書かない。DS-02 12 章）。引数は値だけ
class AuditMailer < ApplicationMailer
  def chain_mismatch
    I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
      study = params[:study].presence || I18n.t("audit.mail.chain_mismatch.global")
      problem = I18n.t("audit.mail.chain_mismatch.problems.#{params.fetch(:problem)}", default: params.fetch(:problem))
      @body = I18n.t("audit.mail.chain_mismatch.body", study:, seq: params.fetch(:seq), problem:, at: local_time(params.fetch(:at)),
                                                       url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("audit.mail.chain_mismatch.subject", study:), template_name: "notice")
    end
  end

  # 毎日の検証・外部保管が最後まで流れなかった（JobAlert）。宛先はシステム管理者
  def job_failed
    I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja) do
      key = "audit.mail.job_failed"
      job = params.fetch(:job)
      items = params.fetch(:items).map { |i| "- #{i['study'] || I18n.t('audit.mail.chain_mismatch.global')} (#{i['error']})" }.join("\n")
      name = I18n.t("#{key}.jobs.#{job}")
      @body = I18n.t("#{key}.body", name:, items:, at: local_time(params.fetch(:at)), job:)
      mail(to: params.fetch(:to), subject: I18n.t("#{key}.subject", name:), template_name: "notice")
    end
  end
end
