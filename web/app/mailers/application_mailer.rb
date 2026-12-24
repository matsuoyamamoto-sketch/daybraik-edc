# メールの共通（DS-02 12 章）。本文に臨床データ・症例番号を入れず、EDC へのリンクだけを入れる。
# 送るのはコミットの後（Notify。取り消された処理のメールは送らない）。引数は値だけ（モデルを渡さない。ジョブで DB を読まない）
class ApplicationMailer < ActionMailer::Base
  default from: -> { ENV.fetch("EDC_MAIL_FROM", "edc-noreply@example.org") }
  layout "mailer"
  self.delivery_job = MailJob

  private

  # ISO 8601 の時刻を宛先の時刻帯（params[:time_zone]。なければ Asia/Tokyo）で「YYYY-MM-DD HH:MM（時刻帯）」にする
  def local_time(iso)
    zone = ActiveSupport::TimeZone[params[:time_zone].presence || "Asia/Tokyo"] || ActiveSupport::TimeZone["Asia/Tokyo"]
    t = Time.iso8601(iso).in_time_zone(zone)
    "#{t.strftime('%Y-%m-%d %H:%M')}（#{zone.tzinfo.identifier}）"
  end
end
