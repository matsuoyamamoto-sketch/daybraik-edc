# frozen_string_literal: true

# メールを送るジョブ（deliver_later が積む）。送れなければ間を空けてやり直す（8 回、約 1 時間半）。それでもだめなら失敗の一覧に残り、
# edc:jobs:queue_check が知らせる。引数に招待・再設定のリンクが入るので、ログに引数を書かない
class MailJob < ActionMailer::MailDeliveryJob
  self.log_arguments = false

  retry_on StandardError, wait: :polynomially_longer, attempts: 8
end
