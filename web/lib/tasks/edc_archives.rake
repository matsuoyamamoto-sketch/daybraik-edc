# frozen_string_literal: true

# 試験のアーカイブの管理タスク（DS-13 9 章。段階 16 の 16-4）。システム管理者が手順書（運用設計書）に沿って流し、出力を実行の記録に残す
#
#   bin/rails "edc:archives:purge[DEMO-005]"   # 確定したアーカイブと照合して、試験のデータを DB から削除する（edc_migrator の接続）
#
# 前提（保持期限の記録・連鎖の検証・署名の検証・外部保管）が足りなければ、揃えるジョブの名前を出して止まる。途中で止まったら、
# 原因を取り除いて同じコマンドで続きから進める
namespace :edc do
  namespace :archives do
    desc "確定したアーカイブと照合して、試験のデータを DB から削除する（DS-13 9 章。管理タスク。edc_migrator の接続）"
    task :purge, [ :oid ] => :environment do |_t, args|
      abort "試験 OID を指定してください（bin/rails \"edc:archives:purge[DEMO-005]\"）" if args[:oid].blank?

      begin
        ok = Archives::Purge.run(args[:oid])
      rescue StandardError => e
        abort "止まりました: #{e.class.name.demodulize}: #{e.message.lines.first.to_s.strip}\n" \
              "原因を取り除いてから、同じコマンドで続きから進めます。"
      end
      exit(1) unless ok
    end
  end
end
