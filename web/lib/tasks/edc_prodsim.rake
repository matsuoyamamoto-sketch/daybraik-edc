# frozen_string_literal: true

require_relative "support/edc_demo_study"

# 開発の PC で本番の側（公開の取り込み・承認・移行。DS-11 6〜8 章）を画面で試す「本番環境」（ユーザーの決定 2026-12-11）。
# 本番環境は 2 つ目の DB（edc_prodsim。環境 production）と、別のサーバ（http://127.0.0.1:3001）。開発の UAT（http://localhost:3000）と
# 受け取り箱・結果の受け取り箱・署名の鍵のフォルダ（storage/release_inbox・storage/release_results・storage/release_keys）を共有する。
# 承認・却下すると本番環境が結果の知らせを storage/release_results に置き、UAT はリリースの画面を開いたとき（又は
# bin/rails edc:jobs:release_results）に記録する（DS-11 9 章。2026-12-13）。ホスト名が違うため Cookie（ログイン）は分かれる
#
#   EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production bin/rails edc:db:rebuild   … 本番環境の DB を作る（初めに 1 回）
#   EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production bin/rails edc:dev:prodsim   … 試験 DEMO-003 と利用者（UAT と同じログイン ID）
#   EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production EDC_BASE_URL=http://127.0.0.1:3001 \
#     bin/rails server -b 127.0.0.1 -p 3001 -P tmp/pids/prodsim.pid                … 本番環境のサーバ
#   EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production EDC_BASE_URL=http://127.0.0.1:3001 bin/rails edc:jobs:release_inbox
#                                                                                   … UAT が送ったパッケージを取り込む（メールのリンクを本番環境に向ける）
#
# 本番には下書き・UAT 版がない（試験の作成時の標準のロールのまま公開の申請を受ける）。最初の公開（v1.0）を承認すると、spec のロールが
# 写る。試験 DEMO-003 は、本番環境の試験の作成の画面と同じ処理（Studies::Create）で demo.admin が作る（段階 18。
# demo.admin は本番環境の管理者権限 STUDY_CREATOR を持つので、画面 http://127.0.0.1:3001/studies/new からほかの試験も作れる）。公開版がある状態でもう一度流すと、施設 11（登録中、責任医師 demo.pi）・CRC（demo.crc）・症例 1 例
# （SCR の VS を入力完了）を作る（次の公開で、既存のフォームの移行を試せる）
namespace :edc do
  namespace :dev do
    desc "本番環境（EDC_DB_NAME=edc_prodsim・EDC_ENVIRONMENT=production）の試験と利用者を作る（開発専用。DS-11 の本番の側を試す）"
    task prodsim: :environment do
      abort "開発（RAILS_ENV=development）でだけ使えます" unless Rails.env.development?
      unless ENV["EDC_DB_NAME"] == "edc_prodsim" && Mcp::Settings.env == "production"
        abort "EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production を付けて流してください"
      end
      conn = ApplicationRecord.lease_connection
      abort "DB edc_prodsim の環境が production ではありません（EDC_ENVIRONMENT=production で edc:db:rebuild）" unless conn.select_value("SELECT edc_env()") == "production"

      demo = EdcDemoStudy
      Rake::Task["edc:oauth:register_client"].invoke # 本番環境の MCP の接続（UAT と別に登録・認可する。2026-12-13）
      dm = demo.demo_user!("demo.dm", "デモ データマネージャー")
      lead = demo.demo_user!("demo.lead", "デモ DM 責任者")
      admin = demo.demo_user!("demo.admin", "デモ 利用者管理者")
      crc = demo.demo_user!("demo.crc", "デモ CRC")
      pi = demo.demo_user!("demo.pi", "デモ 責任医師")
      demo.sys([]) do
        # 本番環境の標準の管理者権限（USER_ADMIN・AUDIT_GLOBAL・INSTITUTION_MGR・ARCHIVE_MGR・ARCHIVE_APPROVER。edc:access:global_roles と同じ）を入れ、
        # 全体の監査証跡の閲覧（audit.read_global。DS-12 8.1）も demo.admin に持たせる（2026-12-13 のユーザーの選択）。
        # 医療機関の辞書の取り込み・入れ替え（institution.manage。DS-04 21 章。2026-12-18）も demo.admin に（辞書は環境ごと）。
        # 全体のアーカイブの管理（ARCHIVE_MGR）は demo.admin に、承認（ARCHIVE_APPROVER）は demo.lead に（DS-13。段階 16 の 16-5）。
        # 本番環境の試験の作成（STUDY_CREATOR）も demo.admin に（段階 18。2026-12-19 のユーザーの決定）
        Access::GlobalRoles.sync!
        Audit.flush!
        { admin.first => %w[USER_ADMIN AUDIT_GLOBAL INSTITUTION_MGR ARCHIVE_MGR STUDY_CREATOR], lead.first => %w[ARCHIVE_APPROVER] }.each do |user, codes|
          codes.each do |code|
            role = Role.find_by!(study_id: nil, code:)
            RoleAssignment.find_or_create_by!(user_id: user.id, study_id: nil, role_id: role.id, revoked_at: nil) do |ra|
              ra.granted_by = User::SYSTEM_ID
            end
          end
        end
      end

      # 試験 DEMO-003（UAT と同じ OID・規制の区分・盲検化。違うと公開のパッケージを取り込めない）。本番環境の試験の作成の画面と同じ処理で
      # demo.admin が作り、標準のロールを入れて最初の担当者 DM（demo.dm）・LEAD_DM（demo.lead。公開の承認）を付与する。
      # 承認で spec のロールに合わせる
      oid = "DEMO-003"
      study_id = Release::ImportPackage.study_id_for(oid)
      study_id ||= demo.ok!(Studies::Create.call(demo.web(admin.first), oid:, name_ja: "架空試験 DEMO-003（本番環境）", regulatory_category: "gcp",
                                                                        blinding: "double", retention_years: 15, dm_user: dm.first,
                                                                        lead_user: lead.first, reason: "開発の本番環境の準備（edc:dev:prodsim）")).id

      published = demo.sys([ study_id ]) { StudyVersion.latest_published(study_id) }
      if published
        site = demo.sys([ study_id ]) { StudySite.find_by(study_id:, site_code: "11") } ||
               demo.enrolling_site!(study_id, dm.first, "11", "架空病院 11", pi.first)
        demo.grant!(study_id, crc.first, "CRC", site.site_id)
        unless demo.sys([ study_id ]) { Subject.exists?(study_id:) }
          subject = demo.register!(study_id, crc.first, site)
          scr = demo.open_event!(study_id, crc.first, subject, "SCR")
          demo.save_form!(study_id, crc.first, scr, "VS",
                          { "VS_MAIN" => [ { "row_no" => 1, "values" => { "VSDAT" => { "value" => Date.current.iso8601 } } } ] }, complete: true)
        end
      end

      puts "本番環境のデータを入れました（DB #{EdcDbTasks.database_name}・環境 production）。"
      puts "  試験 #{oid}: 公開版 #{published&.label || 'なし'}。demo.lead が公開の申請を承認する（demo.dm は申請者のため承認できない）"
      if published
        puts "  施設 11（登録中）・demo.crc・demo.pi・症例 1 例（SCR の VS）。次の公開で既存のフォームの移行を試せる"
      else
        puts "  最初の公開（v1.0）を承認した後にもう一度流すと、施設・CRC・症例を作る"
      end
      puts "  受け取り箱: #{Release::Settings.inbox_root}（UAT と共有）"
      puts "  結果の受け取り箱: #{Release::Settings.results_root}（UAT と共有。承認・却下の結果を UAT が記録する）"
      demo.print_logins([ dm, lead, admin, crc, pi ])
    end
  end
end
