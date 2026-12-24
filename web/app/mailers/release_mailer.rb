# frozen_string_literal: true

# 公開の流れの知らせ（DS-11。ユーザーの決定 2026-12-11）。本文は試験・版の番号・パッケージ ID・数・画面へのリンクだけ
# （症例番号・臨床データは書かない。DS-02 12 章）。引数は値だけ
class ReleaseMailer < ApplicationMailer
  # 本番の取り込み: 承認待ちの公開の申請。宛先は試験全体の release.approve を持つ人
  def imported
    with_recipient_locale do
      @body = I18n.t("release.mail.imported.body", study: params.fetch(:study), label: params.fetch(:label), package: params.fetch(:package),
                                                   requested_by: params.fetch(:requested_by), at: local_time(params.fetch(:at)),
                                                   url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("release.mail.imported.subject", study: params.fetch(:study), label: params.fetch(:label)),
           template_name: "notice")
    end
  end

  # 移行の完了（自動計算をやり直していないフォームの数）。宛先は承認した人
  def migrated
    with_recipient_locale do
      @body = I18n.t("release.mail.migrated.body", study: params.fetch(:study), label: params.fetch(:label), oids: params.fetch(:oids),
                                                   held: params.fetch(:held), at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("release.mail.migrated.subject", study: params.fetch(:study), label: params.fetch(:label)),
           template_name: "notice")
    end
  end

  # 取り込めなかったパッケージ（運用通知）。宛先は全体の管理者（user.admin）
  def import_failed
    with_recipient_locale do
      @body = I18n.t("release.mail.import_failed.body", key: params.fetch(:key), message: params.fetch(:message),
                                                        at: local_time(params.fetch(:at)))
      mail(to: params.fetch(:to), subject: I18n.t("release.mail.import_failed.subject"), template_name: "notice")
    end
  end

  # UAT: 本番の結果の知らせを記録した（2026-12-13）。宛先はパッケージを送った人
  def result_received
    with_recipient_locale do
      result = I18n.t("release.results.#{params.fetch(:result)}")
      @body = I18n.t("release.mail.result_received.body", study: params.fetch(:study), label: params.fetch(:label),
                                                          package: params.fetch(:package), result:, decided_by: params.fetch(:decided_by),
                                                          comment: params[:comment].presence || "-", at: local_time(params.fetch(:at)),
                                                          url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("release.mail.result_received.subject", result:, study: params.fetch(:study),
                                                                                          label: params.fetch(:label)),
           template_name: "notice")
    end
  end

  # UAT: 記録できなかった結果の知らせ（運用通知）。宛先は全体の管理者（user.admin）
  def result_failed
    with_recipient_locale do
      @body = I18n.t("release.mail.result_failed.body", key: params.fetch(:key), message: params.fetch(:message),
                                                        at: local_time(params.fetch(:at)))
      mail(to: params.fetch(:to), subject: I18n.t("release.mail.result_failed.subject"), template_name: "notice")
    end
  end

  private

  def with_recipient_locale(&) = I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja, &)
end
