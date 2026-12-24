# frozen_string_literal: true

# 割付の通知（DS-09 決定 3・10.3）。群・症例番号・理由は書かない（ユーザーの決定、2026-12-09）。引数は値だけ
class RandomizationMailer < ApplicationMailer
  # 緊急キーオープン（試験・施設・日時・実行者）。症例の画面を開ける人にはそのリンク、開けない人（url が nil）には聞く相手を書く
  def emergency_unblind
    with_recipient_locale do
      @body = I18n.t("randomization.mail.unblind.body", study: params.fetch(:study), site: params.fetch(:site), at: local_time(params.fetch(:at)),
                                                       by: params.fetch(:by), check: check_text("unblind"))
      mail(to: params.fetch(:to), subject: I18n.t("randomization.mail.unblind.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end

  # リプレイ検証の不一致・失敗（試験・結果・検証の種類・日時）。非盲検の画面を開ける人にはそのリンク、開けない人には聞く相手を書く
  def verification_problem
    with_recipient_locale do
      @body = I18n.t("randomization.mail.verify.body", study: params.fetch(:study), result: I18n.t("randomization.verify.results.#{params.fetch(:result)}"),
                                                      kind: I18n.t("randomization.verify.kinds.#{params.fetch(:kind)}"),
                                                      at: local_time(params.fetch(:at)), check: check_text("verify"))
      mail(to: params.fetch(:to), subject: I18n.t("randomization.mail.verify.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end

  # キーオープンの申請（DS-09 8.1）。宛先は承認できる人。群・理由は書かない
  def key_open_requested
    with_recipient_locale do
      @body = I18n.t("randomization.key_open.mail.requested.body", study: params.fetch(:study), by: params.fetch(:by),
                                                                   at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("randomization.key_open.mail.requested.subject", study: params.fetch(:study)), template_name: "notice")
    end
  end

  # キーオープンの決定（承認・却下）。宛先は申請した人
  def key_open_decided
    with_recipient_locale do
      decision = I18n.t("locks.decisions.#{params.fetch(:decision)}")
      @body = I18n.t("randomization.key_open.mail.decided.body", study: params.fetch(:study), decision:, by: params.fetch(:by),
                                                                 at: local_time(params.fetch(:at)), url: params.fetch(:url))
      mail(to: params.fetch(:to), subject: I18n.t("randomization.key_open.mail.decided.subject", study: params.fetch(:study), decision:),
           template_name: "notice")
    end
  end

  private

  # リンク先の画面を開ける人にはリンク、開けない人（url が nil）には聞く相手の案内（Randomization::Notice.queue が決める）
  def check_text(kind)
    url = params.fetch(:url)
    url ? I18n.t("randomization.mail.#{kind}.check_open", url:) : I18n.t("randomization.mail.#{kind}.check_ask")
  end

  def with_recipient_locale(&) = I18n.with_locale(params[:locale].to_s == "en" ? :en : :ja, &)
end
