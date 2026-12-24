# frozen_string_literal: true

# 管理者権限の導入の手順（DS-01 5.6・10 章、DS-14 IQ-08。2026-12-14 のユーザーの決定）
#
#   bin/rails edc:access:global_roles
#     … 標準の管理者権限（config/access/standard_global_roles.yml の今の環境の分）を DB に入れる。導入と版の更新のたびに流す
#       （何度流してもよい。変えたロールは監査証跡 role.create・role.update に残る）
#   bin/rails edc:admin:bootstrap EMAIL=… NAME=… VERIFICATION=… REASON=… [NAME_EN=…] [LOCALE=ja|en] [NOTE=…]
#     … 最初の利用者の管理者を招待する（USER_ADMIN を付け、招待のリンクをメールで送る）。利用者の管理者が 1 人もいないときだけ。
#       VERIFICATION は本人確認の方法（staff_directory・photo_id・institution_letter・other。other は NOTE に書く）。
#       以後の管理者権限の付け外しは、利用者の管理の画面で行う
#
#   bin/rails edc:access:revoke_all REASON=…
#     … 全員のセッション・AI の接続・未使用の再設定のリンクを終わらせる（DB を戻した後。運用の手順書 OP-02）。アカウントと付与は変えない
#
# 環境は EDC_ENVIRONMENT（uat / production）。操作者はシステム利用者
namespace :edc do
  namespace :access do
    desc "標準の管理者権限を DB に入れる（導入と版の更新の手順。何度流してもよい）"
    task global_roles: :environment do
      env = Access::GlobalRoles.env
      changed = Db::Scope.write(RequestContext.system(global_read: true), studies: []) do
        codes = Access::GlobalRoles.sync!
        Audit.flush!
        codes
      end
      puts "環境 #{env} の標準の管理者権限: #{Access::GlobalRoles.for_env(env).map { _1['code'] }.join(', ')}"
      puts changed.empty? ? "変更はありません。" : "入れた・直したロール: #{changed.join(', ')}"
    end

    desc "全員のセッションと AI の接続（OAuth）を終わらせる（DB を戻した後・漏えいの疑い。理由が必須）"
    task revoke_all: :environment do
      r = Identity::RevokeAll.call(RequestContext.system(global_read: true), reason: ENV.fetch("REASON", ""))
      puts "#{r[:users]} 人を終わらせました（セッション #{r[:sessions]}・AI の接続 #{r[:grants]}・再設定のリンク #{r[:links]}）。"
    rescue ServiceError => e
      abort "できませんでした: #{e.message}"
    end
  end

  namespace :admin do
    desc "最初の利用者の管理者を招待する（導入の手順。利用者の管理者が 1 人もいないときだけ）"
    task bootstrap: :environment do
      args = { email: ENV.fetch("EMAIL", ""), name_ja: ENV.fetch("NAME", ""), name_en: ENV["NAME_EN"].presence,
               locale: ENV.fetch("LOCALE", "ja"), verification_method: ENV.fetch("VERIFICATION", ""),
               verification_note: ENV["NOTE"].presence, reason: ENV.fetch("REASON", "") }
      result = Identity::BootstrapAdmin.call(RequestContext.system(global_read: true), **args)
      abort "できませんでした: #{result.message}" unless result.success?

      user = result.value[:user]
      if result.value[:resent]
        puts "#{user.login} に招待のリンクを送り直しました（招待中のため）。"
      elsif result.value[:invited]
        puts "#{user.login} を招待し、利用者の管理者（USER_ADMIN）を付けました。招待のメールのリンクから有効にします。"
      else
        puts "既存のアカウント #{user.login} に利用者の管理者（USER_ADMIN）を付けました。"
      end
    end
  end
end
