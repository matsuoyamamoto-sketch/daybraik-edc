# frozen_string_literal: true

# UAT の手動の OQ の場面を作る管理タスク（DS-14 8.2 の記録書。段階 27-2。2026-12-22 のユーザーの選択「UAT 用の管理タスクを作る」）。
# UAT と開発でだけ動き、本番環境では断る（Oq::Scenes）。システム管理者が記録書の手順に沿って流し、出力を記録書の証跡に残す
#
#   bin/rails "edc:oq:tamper_allocation[EX-001,2]"        # OQ-RND-10: 割付順 2 の割付の記録の群を、spec のほかの群に書き換える
#   bin/rails "edc:oq:retain_until[EX-001,2027-01-31]"    # OQ-ARC-04・06: 終了した試験と今のアーカイブの保存期間の満了日をずらす
#
# どちらも管理の接続（edc_migrator。SET LOCAL ROLE edc_owner）で、DB のトリガをトランザクションの間だけ止めて書き換える（監査証跡に残らない）
namespace :edc do
  namespace :oq do
    run = lambda do |usage, args, keys, &scene|
      abort usage if keys.any? { args[_1].blank? }
      begin
        puts scene.call(Archives::Purge.connection)
      rescue Oq::Scenes::Refused, ArgumentError, Date::Error => e
        abort "できませんでした: #{e.message}"
      ensure
        Archives::Purge::Connection.connection_pool.disconnect! if Archives::Purge::Connection.connected?
      end
    end

    desc "UAT・開発の OQ 用: 割付の記録の群を spec のほかの群に書き換える（OQ-RND-10。本番環境では断る）"
    task :tamper_allocation, [ :oid, :seq ] => :environment do |_t, args|
      run.call("試験 OID と割付順を指定してください（bin/rails \"edc:oq:tamper_allocation[EX-001,2]\"）", args, %i[oid seq]) do |conn|
        Oq::Scenes.tamper_allocation(conn, oid: args[:oid], seq: args[:seq])
      end
    end

    desc "UAT・開発の OQ 用: 終了した試験と今のアーカイブの保存期間の満了日をずらす（OQ-ARC-04・06。本番環境では断る）"
    task :retain_until, [ :oid, :date ] => :environment do |_t, args|
      run.call("試験 OID と満了日を指定してください（bin/rails \"edc:oq:retain_until[EX-001,2027-01-31]\"）", args, %i[oid date]) do |conn|
        Oq::Scenes.retain_until(conn, oid: args[:oid], date: args[:date])
      end
    end
  end
end
