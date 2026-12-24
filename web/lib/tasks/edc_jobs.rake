# frozen_string_literal: true

# 定期のジョブ（本番では AWS のスケジューラから 1 日 1 回流す。仕組みは AWS の構成と一緒に決める）。
# 試験ごとに回す処理は、1 つでも失敗すれば、残りを終えてから終了コード 1 で終わる（運用設計書 4.2 の知らせ）
#
#   bin/rails edc:jobs:identity_daily   # DS-02 10 章: 長期未使用の無効化、パスワードの期限の予告
#   bin/rails edc:jobs:checks_nightly   # DS-06 7 章: エディットチェックの全例バッチ（02:00 JST）
#   bin/rails edc:jobs:query_digest     # DS-07 9 章: 施設への未回答のクエリのまとめ（毎時に流し、施設の時刻で 8 時台の施設に送る）
#   bin/rails edc:jobs:query_drafts_expire  # DS-07 7.2: 根拠の値が変わった AI の下書きを期限切れにする（毎晩、全例バッチの後）
#   bin/rails edc:jobs:visit_digest     # DS-05 7.2: 期限切れの Visit の週 1 回のまとめ（毎時に流し、施設の時刻で月曜の 8 時台の施設に送る）
#   bin/rails edc:jobs:rand_verify      # DS-09 10.3: 割付のリプレイ検証（R。02:00 JST）
#   bin/rails edc:jobs:sig_verify       # DS-10 4.3: 署名の完全性の検証（毎晩。不一致は audit.read を持つ人に知らせる）
#   bin/rails edc:jobs:release_inbox    # DS-11 6 章: 本番の受け取り箱の公開のパッケージを取り込む（本番だけ。S3 に置かれたときと数分ごと）
#   bin/rails edc:jobs:release_results  # DS-11 9 章: 本番の結果の知らせを UAT に記録する（UAT・開発。S3 に置かれたときと数分ごと。
#                                       #   リリースの画面を開いたときにも、その試験の分を記録する）
#   bin/rails edc:jobs:resume           # 止まった公開の後の移行と全例バッチを続ける（数分ごと。展開・再起動で消えたジョブ。StalledWork）
#                                       #   ワーカーが突然止まって失敗になったジョブも続ける（JobQueue。DS-01 10.6）
#   bin/rails edc:jobs:queue_check      # DS-01 10.6: ジョブのキューの見張り（5 分ごと。ワーカーがいない・待ちが長い・失敗が残っていれば終了コード 1）
#   bin/rails edc:jobs:queue_failed     #   失敗したジョブの一覧。RETRY=<番号か all> でやり直し、DISCARD=<番号> で捨てる
#   bin/rails edc:jobs:recompute_nightly  # DS-11 8.3: フリーズ・ロックの解除の後の自動計算のやり直しの拾い直し（毎晩、全例バッチの前）
#   bin/rails edc:jobs:mcp_reads_prune  # DS-08 7 章: MCP の 1 日の読み取り数の作業表の、7 日より前の行を消す（毎日）
#   bin/rails edc:jobs:exports          # DS-12 7.3: 処理待ちの出力と、完了の記録の前に止まった出力を処理する（数分ごと。依頼の後のジョブの取りこぼし）
#   bin/rails edc:jobs:archives         # DS-13 7.1: 作成中（requested・built）のアーカイブを進める（数分ごと。承認・作り直しの後のジョブの取りこぼし）。
#                                       #   確定の後の保持期限（Object Lock）の延長と記録も（7.5。確定の承認の後のジョブの取りこぼし・延長の後）。
#                                       #   保存期間の満了前の通知（11.1。180 日前・30 日前。同じ通知は繰り返さない）と、廃棄の承認の後に
#                                       #   保持期限が過ぎたアーカイブの廃棄（11.2）も（段階 16 の 16-5）
#   bin/rails edc:jobs:audit_verify     # DS-01 7.6: 監査証跡の連鎖の検証（毎日。前回の続きから、月 1 回は全件。不一致は QA とシステム管理者に知らせる）
#   bin/rails edc:jobs:audit_export     # DS-01 7.7: 監査証跡の外部保管（毎日。前回の続きからその時点の末尾まで）
namespace :edc do
  namespace :jobs do
    desc "Identity の日次ジョブ（長期未使用の無効化、パスワードの期限の予告。DS-02 10 章）"
    task identity_daily: :environment do
      result = Identity::DailyJob.call
      puts "無効化 #{result[:disabled]} 人、期限の予告 #{result[:expiry_notices]} 通"
    end

    desc "エディットチェックの全例バッチを試験ごとに依頼する（DS-06 7 章。版のない試験は何もしない）"
    task checks_nightly: :environment do
      # 開発の Active Job（async）は、このプロセスのスレッドでジョブを流すため、rake が終わると積んだジョブが消える。開発ではここで流し切る
      adapter = ActiveJob::Base.queue_adapter
      adapter.immediate = true if adapter.is_a?(ActiveJob::QueueAdapters::AsyncAdapter)
      puts "全例バッチの依頼 #{Checks::Batch.nightly!} 試験"
    end

    desc "施設への未回答のクエリのまとめ（DS-07 9 章。毎時に流し、施設の時刻帯で 8 時台の施設にだけ送る）"
    task query_digest: :environment do
      puts "未回答のクエリのまとめ #{Queries::DailyDigest.run!} 通"
    end

    desc "期限切れの Visit の週 1 回のまとめ（DS-05 7.2。毎時に流し、施設の時刻帯で月曜の 8 時台の施設にだけ送る）"
    task visit_digest: :environment do
      puts "期限切れの Visit のまとめ #{Subjects::ScheduleDigest.run!} 通"
    end

    desc "AI の下書きのうち、根拠の値が変わった・対象の行を削除した・施設が終了したものを期限切れにする（DS-07 7.2。毎晩、全例バッチの後）"
    task query_drafts_expire: :environment do
      puts "下書きの期限切れ #{Queries::Drafts::Expire.run!} 件"
    end

    desc "割付のある試験ごとに、割付のリプレイ検証（R）を流す（DS-09 10.3。毎晩 02:00 JST。不一致・失敗は管理者と割付責任者に知らせる）"
    task rand_verify: :environment do
      adapter = ActiveJob::Base.queue_adapter
      adapter.immediate = true if adapter.is_a?(ActiveJob::QueueAdapters::AsyncAdapter)
      puts "割付のリプレイ検証 #{Randomization::Verify.nightly!} 試験"
    end

    desc "試験ごとに、署名の完全性の検証（sig_verify）を記録する（DS-10 4.3、DS-12 8.5。毎晩。不一致は audit.read を持つ人に知らせる）"
    task sig_verify: :environment do
      adapter = ActiveJob::Base.queue_adapter
      adapter.immediate = true if adapter.is_a?(ActiveJob::QueueAdapters::AsyncAdapter)
      puts "署名の検証 #{Signatures::Verify.nightly!} 試験"
    end

    desc "展開・再起動で止まった、公開の後の移行（DS-11 8 章）と全例バッチ（DS-06 7 章）を続ける。数分ごと"
    task resume: :environment do
      adapter = ActiveJob::Base.queue_adapter
      adapter.immediate = true if adapter.is_a?(ActiveJob::QueueAdapters::AsyncAdapter)
      r = StalledWork.resume!
      puts "止まった処理の続き: 移行 #{r[:migrations]} 件・全例バッチ #{r[:batches]} 件・失敗 #{r[:failed]}"
      if JobQueue.enabled?
        q = JobQueue.recover!
        puts "突然止まったジョブ: やり直し #{q[:retried]} 件・ほかの定期処理に任せた #{q[:dropped]} 件"
      end
      exit 1 if r[:failed].positive?
    end

    desc "ジョブのキューの見張り（DS-01 10.6。5 分ごと。ワーカーがいない・待ちが長い・失敗が残っていれば終了コード 1）"
    task queue_check: :environment do
      s = JobQueue.status
      puts "待ち #{s[:waiting]}・実行中 #{s[:running]}・時刻待ち #{s[:scheduled]}・失敗 #{s[:failed].size}・ワーカー #{s[:workers]}"
      s[:problems].each { puts "問題: #{_1}" }
      exit 1 if s[:problems].any?
    end

    desc "失敗したジョブの一覧（引数は出さない）。RETRY=<番号か all> でやり直し、DISCARD=<番号> で捨てる"
    task queue_failed: :environment do
      failures = JobQueue.failures
      pick = ->(value) { value == "all" ? failures : failures.select { _1.job_id.to_s == value } }
      if ENV["RETRY"].present?
        pick.call(ENV["RETRY"]).each(&:retry).then { puts "やり直し #{_1.size} 件" }
      elsif ENV["DISCARD"].present?
        abort "DISCARD は番号で 1 件ずつ指定します" unless ENV["DISCARD"].match?(/\A\d+\z/)
        pick.call(ENV["DISCARD"]).each(&:discard).then { puts "捨てた #{_1.size} 件" }
      else
        failures.each { puts "#{_1.job_id}\t#{_1.job.class_name}\t積んだ #{_1.job.created_at.utc.iso8601}\t失敗 #{_1.created_at.utc.iso8601}\t#{_1.exception_class}" }
        puts "失敗したジョブ #{failures.size} 件"
      end
    end

    desc "フリーズ・ロックの解除の後の自動計算のやり直しで、展開・再起動で消えたものを拾い直す（DS-11 8.3。毎晩、全例バッチの前）"
    task recompute_nightly: :environment do
      r = Release::RecomputeJob.nightly!
      puts "解除の後のやり直し #{r[:studies]} 試験（値を直したフォーム #{r[:forms]} 件・失敗 #{r[:failed]}）"
      exit 1 if r[:failed].positive?
    end

    desc "MCP の 1 日の読み取り数の作業表の、7 日より前の行を消す（DS-08 7 章。毎日）"
    task mcp_reads_prune: :environment do
      r = Mcp::ReadCounts.prune!
      puts "MCP の読み取り数の作業表 #{r[:studies]} 試験（消した行 #{r[:rows]}・失敗 #{r[:failed]}）"
      exit 1 if r[:failed].positive?
    end

    desc "処理待ちの出力と、完了の記録の前に止まった出力を処理する（DS-12 7.3。数分ごと）"
    task exports: :environment do
      outcomes = Exports::Build.run_pending!
      puts "出力 #{outcomes.size} 件（完了 #{outcomes.count(:done)}・失敗 #{outcomes.count(:failed)}・対象外 #{outcomes.count(:skipped)}）"
      puts "期限を過ぎた zip のパスワードの削除 #{Exports::Build.purge_passwords!} 件"
    end

    desc "作成中のアーカイブを進め（DS-13 7.1）、確定の後の保持期限を記録し（7.5）、満了前の通知（11.1）と廃棄（11.2）を行う。数分ごと"
    task archives: :environment do
      outcomes = Archives::Build.run_pending!
      puts "アーカイブ #{outcomes.size} 件（検証済み #{outcomes.count(:verified)}・失敗 #{outcomes.count(:failed)}・対象外 #{outcomes.count(:skipped)}）"
      locks = Archives::ObjectLock.run_pending!
      puts "保持期限の記録 #{locks.count(:recorded)} 件"
      puts "満了前の通知 #{Archives::Notices.run!} 通"
      disposals = Archives::Dispose.run_pending!
      puts "廃棄 #{disposals.count(:disposed)} 件（保持期限の前 #{disposals.count(:waiting)} 件）"
    end

    desc "監査証跡の連鎖の検証（DS-01 7.6。毎日。試験ごとと全体の区画。不一致は QA とシステム管理者に知らせる）"
    task audit_verify: :environment do
      r = Audit::ChainVerify.run_all!
      puts "監査証跡の連鎖の検証 #{r[:studies]} 区画（合格 #{r[:ok]}・不一致 #{r[:mismatches]}・失敗 #{r[:failed]}）"
      exit 1 if r[:failed].positive?
    end

    desc "監査証跡の外部保管（DS-01 7.7。毎日。試験ごとと全体の区画。前回の続きからその時点の末尾まで）"
    task audit_export: :environment do
      r = Audit::ExternalExport.run_all!
      puts "監査証跡の外部保管 #{r[:studies]} 区画（書き出したオブジェクト #{r[:objects]} 個・失敗 #{r[:failed]}。置き場所 #{Audit::ExternalStore.place_name}）"
      exit 1 if r[:failed].positive?
    end

    desc "プロトコルの原本のマルウェアの検査（GuardDuty）の結果を記録する（DS-03 9 章。本番・UAT。数分ごと。検査できない・1 時間を過ぎても結果がなければ終了コード 1）"
    task malware_results: :environment do
      r = ProtocolDocuments::ScanResults.run!
      puts "マルウェアの検査の結果: 使用可 #{r[:clean]} 件・検出 #{r[:infected]} 件・結果待ち #{r[:waiting]} 件"
      r[:problems].each { puts "問題: #{_1}" }
      exit 1 if r[:problems].any?
    end

    desc "本番の受け取り箱の公開のパッケージを取り込み、承認する人に知らせる（DS-11 6 章。本番の環境だけ）"
    task release_inbox: :environment do
      abort "本番の環境（EDC_ENVIRONMENT=production）でだけ使えます" unless Mcp::Settings.env == "production"

      adapter = ActiveJob::Base.queue_adapter
      adapter.immediate = true if adapter.is_a?(ActiveJob::QueueAdapters::AsyncAdapter)
      outcomes = Release::ImportPackage.run_inbox!
      outcomes.each do |o|
        line = { imported: "取り込み CR-#{o.change_request_id}", duplicate: "取り込み済み", failed: "取り込めない（#{o.message}）" }.fetch(o.status)
        puts "#{o.key}: #{line}"
      end
      puts "受け取り箱のパッケージ #{outcomes.size} 件（受け取り箱 #{Release::Inbox::BOX.place_name}）"
    end

    desc "本番の結果の知らせを UAT に記録する（DS-11 9 章。UAT・開発だけ）"
    task release_results: :environment do
      abort "UAT か開発の環境でだけ使えます（本番では結果の知らせを受け取りません）" if Mcp::Settings.env == "production"

      adapter = ActiveJob::Base.queue_adapter
      adapter.immediate = true if adapter.is_a?(ActiveJob::QueueAdapters::AsyncAdapter)
      outcomes = Release::ReceiveResults.run!
      outcomes.each do |o|
        line = { recorded: "記録（#{o.package_no}: #{o.result}）", already: "記録済み", failed: "記録できない（#{o.message}）" }.fetch(o.status)
        puts "#{o.key}: #{line}"
      end
      puts "結果の知らせ #{outcomes.size} 件（結果の受け取り箱 #{Release::ResultBox::BOX.place_name}）"
    end
  end
end
