# frozen_string_literal: true

# 開発だけ: 送ったメールを読める形（件名と本文を復号したもの）で tmp/mails/<日時>_<宛先>.txt にも書く。
# 招待・再設定のリンクをここから開けるようにするため（送るとおりの形は tmp/mails/raw/<宛先>）。
# tmp/ は git に入らない。本番・テストでは何もしない
if Rails.env.development?
  module DevMailCopy
    def self.delivered_email(mail)
      dir = Rails.root.join("tmp/mails")
      FileUtils.mkdir_p(dir)
      stamp = Time.now.strftime("%Y%m%d-%H%M%S-%L") # PC の時刻（ファイル名を見て分かるように）
      Array(mail.to).each do |to|
        text = "To: #{to}\nSubject: #{mail.subject}\nDate: #{mail.date}\n\n#{mail.body.decoded.dup.force_encoding('UTF-8')}"
        File.write(dir.join("#{stamp}_#{File.basename(to)}.txt"), text)
      end
    end
  end

  ActionMailer::Base.register_observer(DevMailCopy)
end
