# frozen_string_literal: true

# コミットの後に送る通知メール（DS-02 12 章）
#
#   Notify.mail(IdentityMailer, :password_changed, to: user.email, name: user.name_ja, locale: user.locale)
#   Notify.admins(IdentityMailer, :account_locked_admin, login: user.login, ...)   # 全体の user.admin を持つ人全員
#   Notify.admins(IdentityMailer, :global_role_admin, except: [ "a@example.org" ], ...)  # except のメールの人を除く
#
# - Db::Scope.write の中で積むだけ。トランザクションがコミットされた後に Db::Scope が送る（取り消されたら送らない）。
# - 引数は値だけにする（モデルを渡さない。送るジョブで DB を読まない）。
# - 送る処理の失敗はログに残し、要求そのものは失敗にしない（記録は既にコミットされているため）。
module Notify
  class Error < StandardError; end

  ADMINS_SQL = <<~SQL.squish
    SELECT DISTINCT u.email, u.locale, u.time_zone
      FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
     WHERE p.permission = 'user.admin' AND p.study_id IS NULL AND u.kind = 'human' AND u.email IS NOT NULL
     ORDER BY u.email
  SQL

  module_function

  def mail(mailer, action, **params)
    outbox << [ :mail, mailer, action, params ]
    nil
  end

  def admins(mailer, action, **params)
    outbox << [ :admins, mailer, action, params ]
    nil
  end

  def outbox
    scope = Db::Scope.current or raise Error, "Notify は Db::Scope.write の中で呼びます"
    raise Error, "読み取りの処理では通知を積めません" if scope.read_only

    scope.outbox
  end

  # Db::Scope がコミットの後に呼ぶ
  def deliver(entries)
    entries.each do |kind, mailer, action, params|
      params = params.dup
      except = Array(params.delete(:except)).map(&:downcase)
      recipients = kind == :admins ? admin_recipients.reject { except.include?(_1[:to].downcase) } : [ {} ]
      recipients.each { |r| mailer.with(**params, **r).public_send(action).deliver_later }
    rescue StandardError => e
      Rails.logger.error("[Notify] #{mailer}.#{action} を送れませんでした: #{e.class}: #{e.message}")
    end
  end

  def admin_recipients
    Db::Scope.read(RequestContext.system(global_read: true), studies: []) do
      ApplicationRecord.lease_connection.select_rows(ADMINS_SQL, "Notify").map do |email, locale, time_zone|
        { to: email, locale:, time_zone: }
      end
    end
  end
end
