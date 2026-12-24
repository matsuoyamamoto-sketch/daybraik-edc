# frozen_string_literal: true

require_relative "support/edc_demo_study"

# 実ブラウザの通しのテスト（Playwright。spec/e2e）の準備（ローカル専用）
#
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:db:rebuild      … 通しのテスト専用の DB を作る（RSpec の DB とは別）
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:e2e:prepare     … 例の spec の試験を UAT に展開し、症例とログイン済みのセッションを作る
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:e2e:expire_archive[試験 OID]
#     … 廃棄の通しのテストだけ: 確定したアーカイブの保存期間の満了日（と保持期限）を昨日にする（DS-13 11.2。満了を待てないため）
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:e2e:checks[試験 OID]
#     … OQ-EC-03 の通しのテストだけ: UAT 展開の後の全例バッチ（展開と同じ依頼）を作ってその場で流す（テストのサーバはジョブを動かさないため）
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:e2e:rand_verify[試験 OID]
#     … OQ-RND-06 の通しのテストだけ: 毎晩の割付のリプレイ検証と同じジョブを、その試験の割付ごとにその場で流す
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:e2e:tamper_allocation[試験 OID,割付順]
#     … OQ-RND-06 の通しのテストだけ: トリガを止めて、割付の記録の群を別の群に書き換える（不一致を作る）
#   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:e2e:simulations[試験 OID]
#     … OQ-RND-07 の通しのテストだけ: 画面で依頼した割付のシミュレーション（実行中）のジョブをその場で流す
#
# セッションの値などは tmp/e2e/state.json（.gitignore の tmp/）に書く。画面には出さない。
# 準備のたびに新しい試験を作る（前の試験は残る。DB ごと作り直してもよい）
namespace :edc do
  namespace :e2e do
    desc "通しのテスト（Playwright）の試験・症例・セッションを作る（RAILS_ENV=test・EDC_DB_NAME=edc_e2e だけ）"
    task prepare: :environment do
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_e2e でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_e2e"

      demo = EdcDemoStudy
      now = Time.current
      tag = now.strftime("%H%M%S")
      make_user = lambda do |login, password: "E2e-#{SecureRandom.alphanumeric(16)}", secret: ROTP::Base32.random, locale: "ja"|
        demo.sys([]) do
          user = User.create!(login: "#{login}.#{tag}", email: "#{login}.#{tag}@example.org", name_ja: "#{login}（通しのテスト）", status: "active",
                              locale:, password:, password_changed_at: now, activated_at: now,
                              identity_verified_at: now, identity_verified_by: User::SYSTEM_ID, identity_verification_method: "staff_directory")
          MfaCredential.create!(user_id: user.id, secret:, confirmed_at: now)
          user
        end
      end

      # 試験（例の spec を UAT に展開）、登録中の施設 21、CRC と症例 2 例（1 例目は SCR を開いて VS を入力完了）。割り付けられる症例は後で足す
      oid = "E2E-#{tag}"
      dm = make_user.call("e2e.dm")
      lead = make_user.call("e2e.lead")
      study = demo.create_study!(oid:, name: "通しのテストの架空試験 #{oid}", dm:, lead:)
      # 責任医師は割付・緊急キーオープンの再認証（ログイン ID とパスワード）に使うため、パスワードを state.json に書く（DS-09）
      pi_password = "E2e-#{SecureRandom.alphanumeric(16)}"
      pi = make_user.call("e2e.pi", password: pi_password)
      site = demo.enrolling_site!(study.id, dm, "21", "架空病院 21", pi)
      crc = make_user.call("e2e.crc")
      demo.grant!(study.id, crc, "CRC", site.site_id)
      first = demo.register!(study.id, crc, site)
      second = demo.register!(study.id, crc, site)
      scr = demo.open_event!(study.id, crc, first, "SCR")
      demo.save_form!(study.id, crc, scr, "VS", { "VS_MAIN" => [ { "row_no" => 1, "values" => { "VSDAT" => { "value" => Date.current.iso8601 } } } ] },
                      complete: true)

      # 画面からのログイン（ID・パスワード → 確認コード）を試す利用者（パスワードと TOTP の鍵を state.json に書く。通しのテストの DB だけ）
      login = { password: "E2e-#{SecureRandom.alphanumeric(16)}", secret: ROTP::Base32.random }
      login_user = make_user.call("e2e.login", **login)
      demo.grant!(study.id, login_user, "CRC", site.site_id)
      # クエリを出すモニター（全施設。DS-07 の通しのテスト）
      monitor = make_user.call("e2e.monitor")
      demo.grant!(study.id, monitor, "MONITOR")
      # ログ形式の行のしぼり込みとたたみ（DS-05 13 章）: 2 例目の随時記録に有害事象 6 行と、5 行目の事象名へのモニターのクエリ
      log = demo.log_event(second) # 登録で開いている
      ae_terms = %w[発熱 悪心 頭痛 倦怠感 発疹 下痢]
      ae_rows = ae_terms.each_with_index.map do |term, i|
        { "key" => "n#{i + 1}", "values" => { "AETERM" => { "value" => term }, "AESTDAT" => { "value" => (Date.current - 10 + i).iso8601 },
                                             "AEONGO" => { "value" => "Y" }, "AETOXGR" => { "value" => ((i % 3) + 1).to_s } } }
      end
      ae_fi = demo.save_form!(study.id, crc, log, "AE", { "AE_MAIN" => ae_rows })[:form_instance]
      ae_query = demo.ok!(Queries::Raise.call(demo.web(monitor), study: study.id, form_instance: ae_fi.id, group: "AE_MAIN", row: 5,
                                              item: "AETERM", text: "発疹の部位を原資料でご確認ください。", confirm_warnings: true))
      # AI の下書き（DM が MCP で作ったもの。plan → apply と同じ経路。DS-07 7.1）。承認は画面で DM がする
      mcp = RequestContext.mcp(actor: dm, request_id: Edc::Ids.request_id, client_ip: "127.0.0.1", user_agent: "e2e")
      vs_point = { "subject" => first.subject_no, "event" => "SCR", "form" => "VS" }
      plan = Db::Scope.write(mcp, studies: [ study.id ]) do
        drafts = [ { "target" => vs_point.merge("item" => "DIABP"), "text" => { "ja" => "拡張期血圧が未入力です。原資料をご確認ください。" },
                     "reason" => "通しのテストの下書き（収縮期血圧・拡張期血圧が未入力）。", "evidence" => [ { "point" => vs_point.merge("item" => "SYSBP"), "value_seen" => nil } ] } ]
        built = Queries::Drafts::Plan.build(study:, drafts:)
        Mcp::PlanStore.create!(study_id: study.id, tool: "query_draft_plan", input: { "drafts" => drafts }, base: { "plan_digest" => built.digest },
                               changes: built.accepted, validation: { "errors" => [], "warnings" => [] }, applicable: built.accepted.any?, client: "e2e")
      end
      demo.ok!(Queries::Drafts::Create.call(mcp, study: study.id, plan:) { Mcp::PlanStore.apply!(study.id, plan.number, plan.digest) })
      # 割付（DS-09）: 割り付けられる症例と割付責任者（非盲検の画面）
      ready = demo.ready_subject!(study.id, crc, site)
      rand_mgr = make_user.call("e2e.rand")
      demo.grant!(study.id, rand_mgr, "RAND_MGR")
      # 電子署名・SDV・フリーズとロック（DS-10）: 全フォームが入力完了の症例 3 例（カードから 1 例、一覧からまとめて 2 例に署名）と、ロックの解除を承認するデータマネジメント責任者
      signable = Array.new(3) { demo.ready_subject!(study.id, crc, site) }
      # 症例の日付（DS-05 4.2）: 観察終了のフォームを画面で入力完了にする組み入れ済みの症例
      ending = demo.ready_subject!(study.id, crc, site)
      # 同意撤回（OQ-DC-03。DS-05 7 章）: 観察終了のフォームで撤回を記録する組み入れ済みの症例（SCR の VS は未作成のまま、撤回の後に入力する）
      withdraw = demo.ready_subject!(study.id, crc, site)
      withdraw_scr = demo.sys([ study.id ]) { EventInstance.find_by!(study_id: study.id, subject_id: withdraw.id, event_oid: "SCR") }
      # Visit の予定（DS-05 7.2）: 治療終了日（追跡調査 FU の起点）を 120 日前で一時保存した症例。FU の第 1 回は許容範囲の終わり（Day 99）が
      # 22 日前で、入力の猶予 14 日も過ぎて期限切れ。割り付けていないので RAND・W4 は予定日未定
      planned = demo.register!(study.id, crc, site)
      eot = demo.open_event!(study.id, crc, planned, "EOT")
      eot_day = Time.current.in_time_zone(site.timezone).to_date - 120
      demo.save_form!(study.id, crc, eot, "DSEOT", { "DSEOT_MAIN" => [ { "row_no" => 1, "values" => { "DSSTDAT" => { "value" => eot_day.iso8601 } } } ] })
      demo.grant!(study.id, lead, "LEAD_DM")
      # 署名する責任医師（施設 21 の PI）。割付で再認証した e2e.pi とは別の人にして、署名の最初の再認証（ログイン ID とパスワード）を試す。
      # 同じ人のセッションを 2 つ作ると前のセッションが終わるため（DS-02 の同時ログインの制限）
      signer_password = "E2e-#{SecureRandom.alphanumeric(16)}"
      signer = make_user.call("e2e.signer", password: signer_password)
      demo.grant!(study.id, signer, "PI", site.site_id)
      sign_scr = demo.sys([ study.id ]) { EventInstance.find_by!(study_id: study.id, subject_id: signable[1].id, event_oid: "SCR") }

      # 公開の申請（DS-11）: 前提条件を満たした別の試験（申請して送付し、結果を記録する。本番の承認は RSpec と本番環境で試す）
      release_study = demo.create_study!(oid: "E2R-#{tag}", name: "通しのテストの公開の試験 E2R-#{tag}", dm:, lead:)
      demo.grant!(release_study.id, lead, "LEAD_DM")
      demo.release_ready!(release_study.id, dm, lead)

      # spec のビューアー（DS-03 決定 7）: 年齢のラベルと自動計算を変えた改訂（下書きだけ。UAT には展開しない）
      revised = EdcDemoStudy::SAMPLE_SPEC.read.sub(/^  oid: EXAMPLE-001$/, "  oid: #{oid}")
                    .sub("label: {ja: 年齢（同意取得時）, en: Age at Consent}", "label: {ja: 年齢, en: Age}")
                    .sub('derivation: "age(DM.BRTHDAT, IC.DSSTDAT)"', 'derivation: "age(DM.BRTHDAT, IC.DSSTDAT) + 1"')
      viewer = demo.revise_spec!(study.id, dm, revised, "ビューアーの確かめ（年齢のラベルと自動計算）")
      # AI の変更とレビュー（DS-03 8.3）: Claude Code が MCP で体重のソフトレンジのチェックを足した改訂（未レビュー）。データマネジメント責任者が差し戻す
      reviewed = demo.ai_revise_spec!(study.id, dm, demo.with_ai_weight_check(revised), "通しのテストの AI の変更（体重のソフトレンジ）")
      # 画面編集（DS-03 決定 3・10）: 別の試験の最新の下書き r1 を DM が画面で直す（上の試験の改訂の番号を動かさないため）
      edit_study = demo.create_study!(oid: "E2S-#{tag}", name: "通しのテストの画面編集の試験 E2S-#{tag}", dm:, lead:)

      # 管理者権限の画面（DS-01 5.6。2026-12-14）: 標準の管理者権限を入れ、利用者の管理者（USER_ADMIN）と、管理者権限を付け外しする相手、
      # DM が試験の付与を取り消す相手（MONITOR）を作る
      user_admin = make_user.call("e2e.admin")
      global_target = make_user.call("e2e.global")
      revokee = make_user.call("e2e.revokee")
      # 利用者情報の変更（DS-02 3.1。2026-12-19）: 利用者の管理者がメールを変える相手（ログイン ID も変わる）
      profile_target = make_user.call("e2e.profile")
      demo.sys([]) do
        Access::GlobalRoles.sync!
        Audit.flush!
        RoleAssignment.create!(user_id: user_admin.id, study_id: nil, role_id: Role.find_by!(study_id: nil, code: "USER_ADMIN").id,
                               granted_by: User::SYSTEM_ID)
      end
      demo.grant!(study.id, revokee, "MONITOR")
      # 本人確認待ちの招待（DS-02 9.2。2026-12-19）: DM が MCP の user_plan → user_apply で残した新しい CRC（plan → apply と同じ経路）。
      # DM が試験の利用者の画面で本人確認を記録して招待する。メールは準備ごとに変える（前の回で招待した人は登録済みで、本人確認待ちにならない）
      pending_email = "e2e.pending.crc.#{tag}@example.invalid"
      um_rows = [ { "action" => "grant", "email" => pending_email, "name" => "架空 本人確認待ちの CRC", "role" => "CRC", "site" => site.site_code } ]
      um_reason = "通しのテストの施設の担当者（AI の一括）"
      demo.ai_user_bulk!(study.id, dm, um_rows, um_reason)

      # 医療機関の辞書（DS-04 21 章。2026-12-18）: 辞書の管理者（INSTITUTION_MGR）と、画面で取り込む架空の辞書の CSV（3 行。
      # make_institutions.py と同じ形）。辞書は全体に 1 つで通しのテストの DB に残るため、前の回の入れ替え待ちが残っていれば取り消す
      # （今の辞書は画面の入れ替えで置き換わる）
      inst_mgr = make_user.call("e2e.inst")
      demo.sys([]) do
        RoleAssignment.create!(user_id: inst_mgr.id, study_id: nil, role_id: Role.find_by!(study_id: nil, code: "INSTITUTION_MGR").id,
                               granted_by: User::SYSTEM_ID)
      end
      # 全体のアーカイブ（DS-13 6.4・10・11 章。段階 16 の 16-5）: E2P を DB から削除した後に、アーカイブの管理者（ARCHIVE_MGR）が
      # ファイルをダウンロードし、保存期間の延長と（満了日を昨日にしてから）廃棄を申請し、承認者（ARCHIVE_APPROVER）が電子署名で承認する
      ar = { mgr: "E2e-#{SecureRandom.alphanumeric(16)}", apr: "E2e-#{SecureRandom.alphanumeric(16)}" }
      ar_mgr = make_user.call("e2e.armgr", password: ar[:mgr])
      ar_apr = make_user.call("e2e.arapr", password: ar[:apr])
      demo.sys([]) do
        { ar_mgr => "ARCHIVE_MGR", ar_apr => "ARCHIVE_APPROVER" }.each do |user, code|
          RoleAssignment.create!(user_id: user.id, study_id: nil, role_id: Role.find_by!(study_id: nil, code:).id, granted_by: User::SYSTEM_ID)
        end
      end
      left = demo.sys([]) { InstitutionImport.staged.first }
      demo.ok!(Institutions::Discard.call(demo.web(inst_mgr), import_id: left.id)) if left
      inst_csv = Rails.root.join("tmp/e2e/institutions.csv")
      FileUtils.mkdir_p(inst_csv.dirname)
      File.write(inst_csv, "\uFEFF" + [
        Institutions::CsvFile::COLUMNS.join(","),
        "1319990001,通しのテスト架空大学病院,E2E Fictional University Hospital,ツウシノテストカクウダイガクビョウイン,hospital,13,1000001,千代田区架空町1-1,2026-12-01,2026-06-01",
        "1319990002,通しのテスト架空クリニック,,,clinic,13,,千代田区架空町2,2026-12-01,2026-06-01",
        "2719990003,通しのテスト浪速病院,E2E Naniwa Hospital,,hospital,27,5300001,大阪市架空1,2026-12-01,2026-06-01"
      ].join("\r\n") + "\r\n")

      # キーオープン（DS-09 8.1）: 別の試験 E2K（試験単位のロックで上の試験の入力を止めないため）に割付 1 例と試験単位のロックを用意し、
      # その試験だけの DM が画面で申請し、LEAD_DM が承認する（どちらも電子署名の再認証にパスワードを使う）
      ko = { dm: "E2e-#{SecureRandom.alphanumeric(16)}", lead: "E2e-#{SecureRandom.alphanumeric(16)}" }
      ko_dm = make_user.call("e2e.kodm", password: ko[:dm])
      ko_lead = make_user.call("e2e.kolead", password: ko[:lead])
      ko_study = demo.create_study!(oid: "E2K-#{tag}", name: "通しのテストのキーオープンの試験 E2K-#{tag}", dm: ko_dm, lead: ko_lead)
      ko_pi = make_user.call("e2e.kopi")
      ko_site = demo.enrolling_site!(ko_study.id, ko_dm, "31", "架空病院 31", ko_pi)
      ko_crc = make_user.call("e2e.kocrc")
      demo.grant!(ko_study.id, ko_crc, "CRC", ko_site.site_id)
      ko_subject = demo.ready_subject!(ko_study.id, ko_crc, ko_site)
      demo.ok!(Randomization::Allocate.call(demo.web(ko_pi), study: ko_study.id, subject: ko_subject))
      demo.ok!(Locks::Apply.call(demo.web(ko_dm), study: ko_study.id, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定（通しのテスト）"))

      # 試験の終了と再開（DS-13 6 章。段階 16 の 16-1・16-2）: 別の試験 E2L（終了すると書き込めなくなるため）に施設・症例と試験全体のロックを用意し、
      # その試験だけの DM が「終了とアーカイブ」の画面で申請し、LEAD_DM が電子署名で承認する。続けて再開も（電子署名の再認証にパスワード）
      lc = { dm: "E2e-#{SecureRandom.alphanumeric(16)}", lead: "E2e-#{SecureRandom.alphanumeric(16)}" }
      lc_dm = make_user.call("e2e.lcdm", password: lc[:dm])
      lc_lead = make_user.call("e2e.lclead", password: lc[:lead])
      lc_study = demo.create_study!(oid: "E2L-#{tag}", name: "通しのテストの試験の終了の試験 E2L-#{tag}", dm: lc_dm, lead: lc_lead)
      lc_site = demo.enrolling_site!(lc_study.id, lc_dm, "41", "架空病院 41", make_user.call("e2e.lcpi"))
      # 16-2 のアーカイブ（症例のいる施設の症例 PDF casebooks/41.zip）のため、患者背景が入力中の症例を 1 例
      lc_crc = make_user.call("e2e.lccrc")
      demo.grant!(lc_study.id, lc_crc, "CRC", lc_site.site_id)
      demo.ready_subject!(lc_study.id, lc_crc, lc_site, dm_complete: false)
      demo.ok!(Locks::Apply.call(demo.web(lc_dm), study: lc_study.id, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定（通しのテスト）"))

      # アーカイブの確定と DB からの削除（DS-13 6.3・9 章。段階 16 の 16-4）: 削除すると試験のデータと付与が消えるため、別の試験 E2P に
      # E2L と同じ準備をする。終了 → アーカイブ → 確定の申請と承認 → 定期処理 → 管理タスク（edc:archives:purge）
      pg = { dm: "E2e-#{SecureRandom.alphanumeric(16)}", lead: "E2e-#{SecureRandom.alphanumeric(16)}" }
      pg_dm = make_user.call("e2e.pgdm", password: pg[:dm])
      pg_lead = make_user.call("e2e.pglead", password: pg[:lead])
      pg_study = demo.create_study!(oid: "E2P-#{tag}", name: "通しのテストの DB からの削除の試験 E2P-#{tag}", dm: pg_dm, lead: pg_lead)
      pg_site = demo.enrolling_site!(pg_study.id, pg_dm, "51", "架空病院 51", make_user.call("e2e.pgpi"))
      pg_crc = make_user.call("e2e.pgcrc")
      demo.grant!(pg_study.id, pg_crc, "CRC", pg_site.site_id)
      demo.ready_subject!(pg_study.id, pg_crc, pg_site)
      demo.ok!(Locks::Apply.call(demo.web(pg_dm), study: pg_study.id, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定（通しのテスト）"))

      # OQ-SYS-09（DS-14。段階 19 の 19-2。2026-12-19 のユーザーの決定）: 試験の作成から検証済みのアーカイブまでを画面で通す。
      # 準備はアカウントだけ（試験・施設・試験の付与は画面で作る）: 試験の作成の管理者権限（STUDY_ADMIN）を持つ人、最初の担当者の
      # DM・LEAD_DM、施設の担当者の PI・CRC（DM が試験の利用者の画面で付与する）。LEAD_DM（終了の承認）と PI（署名）は電子署名の
      # 再認証にパスワードを使う。取り込む spec は例の spec の study.oid を書き換えたファイル（DM が画面で選ぶ）
      oq = { lead: "E2e-#{SecureRandom.alphanumeric(16)}", pi: "E2e-#{SecureRandom.alphanumeric(16)}" }
      oq_admin = make_user.call("e2e.oqadmin")
      oq_dm = make_user.call("e2e.oqdm")
      oq_lead = make_user.call("e2e.oqlead", password: oq[:lead])
      oq_pi = make_user.call("e2e.oqpi", password: oq[:pi])
      oq_crc = make_user.call("e2e.oqcrc")
      demo.sys([]) do
        RoleAssignment.create!(user_id: oq_admin.id, study_id: nil, role_id: Role.find_by!(study_id: nil, code: "STUDY_ADMIN").id,
                               granted_by: User::SYSTEM_ID)
      end
      oq_oid = "E2O-#{tag}"
      oq_spec = Rails.root.join("tmp/e2e/oq_sys09_spec.yaml")
      File.write(oq_spec, EdcDemoStudy::SAMPLE_SPEC.read.sub(/^  oid: EXAMPLE-001$/, "  oid: #{oq_oid}"))

      # OQ-SYS-07（DS-14。段階 20 の 20-2。2026-12-19 のユーザーの決定）: 画面・MCP・システムの 3 つの経路の監査証跡を、別の試験 E2A で
      # 確かめる（ほかのテストの症例・値を変えないため）。登録中の施設 61、CRC と、スクリーニングの 4 フォームを入力完了にした症例 1 例。
      # CRC が画面で ECOG を直し、DM が MCP（site_plan → site_apply）で施設名を変え、DM が依頼したデータの CSV を定期処理（経路 system）が作る。
      # MCP は DM の OAuth のアクセストークン（Claude Code のクライアント。同意を経ずに作る。1 時間）で、テストが /mcp に送る
      au_dm = make_user.call("e2e.audm")
      au_lead = make_user.call("e2e.aulead")
      au_study = demo.create_study!(oid: "E2A-#{tag}", name: "通しのテストの監査証跡の試験 E2A-#{tag}", dm: au_dm, lead: au_lead)
      au_site = demo.enrolling_site!(au_study.id, au_dm, "61", "架空病院 61", make_user.call("e2e.aupi"))
      au_crc = make_user.call("e2e.aucrc")
      demo.grant!(au_study.id, au_crc, "CRC", au_site.site_id)
      au_subject = demo.ready_subject!(au_study.id, au_crc, au_site)
      au_scr = demo.sys([ au_study.id ]) { EventInstance.find_by!(study_id: au_study.id, subject_id: au_subject.id, event_oid: "SCR", repeat_no: 1) }
      mcp_token = lambda do |owner|
        demo.sys([]) do
          conf = Mcp::Settings.claude_code
          app = OauthApplication.find_by(uid: conf.fetch(:uid)) ||
                OauthApplication.create!(uid: conf.fetch(:uid), name: conf.fetch(:name), redirect_uri: conf.fetch(:redirect_uri),
                                         scopes: Mcp::Policy.scopes.join(" "), confidential: false)
          Current.oauth_family = :new
          OauthAccessToken.create!(resource_owner_id: owner.id, application_id: app.id, scopes: "edc.read edc.admin", expires_in: 3600,
                                   resource: Mcp::Settings.resource).plaintext_token
        ensure
          Current.reset
        end
      end
      au_token = mcp_token.call(au_dm)

      # OQ-EC-03（DS-14。段階 20 の 20-3。2026-12-19 のユーザーの決定）: チェックの有効・無効の切り替えを、別の試験 E2C で確かめる（UAT 展開で
      # 版が変わるため）。登録中の施設 71、CRC と、スクリーニングを開いた症例 2 例（バイタルサインは未入力。CRC が画面で入れる）。
      # DM が画面編集で EC.VS.001 を無効・有効にして UAT に展開し、展開の後の全例バッチは edc:e2e:checks で流す
      ec_dm = make_user.call("e2e.ecdm")
      ec_study = demo.create_study!(oid: "E2C-#{tag}", name: "通しのテストのチェックの有効・無効の試験 E2C-#{tag}", dm: ec_dm,
                                    lead: make_user.call("e2e.eclead"))
      ec_site = demo.enrolling_site!(ec_study.id, ec_dm, "71", "架空病院 71", make_user.call("e2e.ecpi"))
      ec_crc = make_user.call("e2e.eccrc")
      demo.grant!(ec_study.id, ec_crc, "CRC", ec_site.site_id)
      ec_vs = Array.new(2) do # ブロックの中の名前は外の変数（scr など）と重ねない（外の変数を書き換えるため）
        ec_subject = demo.register!(ec_study.id, ec_crc, ec_site)
        ec_scr = demo.open_event!(ec_study.id, ec_crc, ec_subject, "SCR")
        { subject: ec_subject.subject_no, path: Rails.application.routes.url_helpers.form_entry_path(ec_study.id, ec_subject.id, ec_scr.id, "VS") }
      end

      # OQ-REG-01（DS-14。段階 20 の 20-4。2026-12-19 のユーザーの決定）: GCP（E2G）と GCP 非適用（E2N）の 2 つの架空の試験。例の spec の
      # regulatory_category だけを変える（署名・SDV は spec に enabled を書かず、区分の既定が効く。DS-10 決定 6）。どちらも、登録中の施設 81
      # （責任医師・CRC と、患者背景を入力完了にした症例 1 例）と、審査委員会の承認・長の許可の印と責任医師があり契約の印がない準備中の
      # 施設 82 を作る。DM・LEAD_DM・モニターは両方の試験に付く。CRC は試験ごとに別の人（片方の CRC がもう片方を開けないことを確かめる）
      reg_dm = make_user.call("e2e.regdm")
      reg_lead = make_user.call("e2e.reglead")
      reg_monitor = make_user.call("e2e.regmon")
      reg = %w[gcp non_gcp].to_h do |category|
        short = category == "gcp" ? "g" : "n"
        yaml = EdcDemoStudy::SAMPLE_SPEC.read.sub(/^  regulatory_category: gcp$/, "  regulatory_category: #{category}")
        reg_study = demo.create_study!(oid: "E2#{short.upcase}-#{tag}", name: "通しのテストの規制区分（#{category}）の試験 E2#{short.upcase}-#{tag}",
                                       dm: reg_dm, lead: reg_lead, yaml:, regulatory_category: category)
        reg_pi = make_user.call("e2e.regpi#{short}")
        reg_site = demo.enrolling_site!(reg_study.id, reg_dm, "81", "架空病院 81", reg_pi)
        reg_ctx = demo.web(reg_dm)
        reg_rows = [ { "site" => "82", "name" => { "ja" => "架空病院 82" }, "irb_approved" => true, "head_approved" => true } ]
        reg_digest = Db::Scope.read(reg_ctx, studies: [ reg_study.id ]) { Sites::BulkPlan.build(reg_ctx, study: reg_study.id, rows: reg_rows).digest }
        demo.ok!(Sites::ApplyBulk.call(reg_ctx, study: reg_study.id, rows: reg_rows, change_reason: "OQ-REG-01 の準備の施設", plan_digest: reg_digest,
                                                source: { "kind" => "csv", "file_name" => "demo.csv" }))
        reg_pending = demo.sys([ reg_study.id ]) { StudySite.find_by!(study_id: reg_study.id, site_code: "82") }
        demo.grant!(reg_study.id, make_user.call("e2e.regpi82#{short}"), "PI", reg_pending.site_id)
        demo.grant!(reg_study.id, reg_monitor, "MONITOR")
        reg_crc = make_user.call("e2e.regcrc#{short}")
        demo.grant!(reg_study.id, reg_crc, "CRC", reg_site.site_id)
        reg_subject = demo.register!(reg_study.id, reg_crc, reg_site)
        reg_scr = demo.open_event!(reg_study.id, reg_crc, reg_subject, "SCR")
        demo.save_form!(reg_study.id, reg_crc, reg_scr, "DM",
                        { "DM_MAIN" => [ { "row_no" => 1, "values" => { "BRTHDAT" => { "value" => "1960-04-01" }, "SEX" => { "value" => "M" } } } ] },
                        complete: true)
        [ category, { study: reg_study, pending: reg_pending, subject: reg_subject, scr: reg_scr, pi: reg_pi, crc: reg_crc } ]
      end

      # OQ-SIG-03（DS-14。段階 20 の 20-5。2026-12-19 のユーザーの決定）: 署名の表示と署名の記録の PDF を、別の試験 E2V で確かめる（署名は
      # ほかの通しのテストの症例の状態を変えるため）。登録中の施設 91（責任医師は電子署名の再認証にパスワードを使う）、CRC と、スクリーニングの
      # 4 フォームを入力完了にした症例 1 例
      sg = { pi: "E2e-#{SecureRandom.alphanumeric(16)}" }
      sg_dm = make_user.call("e2e.sgdm")
      sg_study = demo.create_study!(oid: "E2V-#{tag}", name: "通しのテストの署名の表示の試験 E2V-#{tag}", dm: sg_dm, lead: make_user.call("e2e.sglead"))
      sg_pi = make_user.call("e2e.sgpi", password: sg[:pi])
      sg_site = demo.enrolling_site!(sg_study.id, sg_dm, "91", "架空病院 91", sg_pi)
      sg_crc = make_user.call("e2e.sgcrc")
      demo.grant!(sg_study.id, sg_crc, "CRC", sg_site.site_id)
      sg_subject = demo.ready_subject!(sg_study.id, sg_crc, sg_site)

      # OQ-SYS-03（DS-14。段階 20 の 20-6。2026-12-19 のユーザーの決定「監査証跡の同じ行」）: タイムゾーンの違う 2 人（DM と LEAD_DM。どちらも
      # 監査証跡を見られる）が同じ記録を見る。LEAD_DM はテストの中で表示の設定（タイムゾーン・言語）を変えるため、ほかの通しのテストの人と
      # 分けて別の試験 E2T にする。見る記録は、理由を付けて施設 95 を追加した監査証跡の行
      tz_dm = make_user.call("e2e.tzdm")
      tz_lead = make_user.call("e2e.tzlead")
      tz_study = demo.create_study!(oid: "E2T-#{tag}", name: "通しのテストのタイムゾーンの試験 E2T-#{tag}", dm: tz_dm, lead: tz_lead)
      tz_ctx = demo.web(tz_dm)
      tz_rows = [ { "site" => "95", "name" => { "ja" => "架空病院 95" } } ]
      tz_digest = Db::Scope.read(tz_ctx, studies: [ tz_study.id ]) { Sites::BulkPlan.build(tz_ctx, study: tz_study.id, rows: tz_rows).digest }
      demo.ok!(Sites::ApplyBulk.call(tz_ctx, study: tz_study.id, rows: tz_rows, change_reason: "OQ-SYS-03 の準備の施設", plan_digest: tz_digest,
                                              source: { "kind" => "csv", "file_name" => "demo.csv" }))

      # OQ-IDN-04（DS-14。段階 21 の 21-1。2026-12-20 のユーザーの決定）: MCP の利用者の一括（user_plan → user_apply）を、別の試験 E2U で
      # 確かめる（試験の利用者を変えるため）。登録中の施設 65 と、登録済みの 3 人: 付与する人（試験の付与なし → MONITOR）、付け替える人
      # （施設 65 の CRC → 分担医師 SUBI。取り消し＋付与）、取り消す人（MONITOR）。登録のない新しい人は本人確認待ちに入り、DM が画面で
      # 本人確認を記録して招待する。MCP は DM の OAuth のアクセストークンで、テストが /mcp に送る（OQ-SYS-07 と同じ）
      us_dm = make_user.call("e2e.usdm")
      us_study = demo.create_study!(oid: "E2U-#{tag}", name: "通しのテストの利用者の一括の試験 E2U-#{tag}", dm: us_dm, lead: make_user.call("e2e.uslead"))
      us_site = demo.enrolling_site!(us_study.id, us_dm, "65", "架空病院 65", make_user.call("e2e.uspi"))
      us_mon = make_user.call("e2e.usmon")
      us_chg = make_user.call("e2e.uschg")
      demo.grant!(us_study.id, us_chg, "CRC", us_site.site_id)
      us_leave = make_user.call("e2e.usleave")
      demo.grant!(us_study.id, us_leave, "MONITOR")

      # OQ-SB-03（DS-14。段階 21 の 21-2。2026-12-20 のユーザーの決定）: 架空の試験 EX-001 の spec（studies/EX-001/EX-001_spec.yaml。AI 生成の
      # 印つき）を、spec のない試験 E2X に画面で取り込み、LEAD_DM がレビューし、DM が UAT に展開して、ビューアーと spec_get を見る。試験は
      # 試験の作成の画面と同じ処理（Studies::Create。作成の管理者権限 STUDY_ADMIN を持つ人）で作る（最初の担当者 DM・LEAD_DM）。取り込む
      # ファイルは EX-001 の試験 OID だけを書き換えたもの。英語の画面を見る人（MONITOR。言語 English）と、spec_get を呼ぶ DM のトークンも作る
      sb_admin = make_user.call("e2e.sbadmin")
      demo.sys([]) do
        RoleAssignment.create!(user_id: sb_admin.id, study_id: nil, role_id: Role.find_by!(study_id: nil, code: "STUDY_ADMIN").id,
                               granted_by: User::SYSTEM_ID)
      end
      sb_dm = make_user.call("e2e.sbdm")
      sb_lead = make_user.call("e2e.sblead")
      sb_oid = "E2X-#{tag}"
      sb_study = demo.ok!(Studies::Create.call(demo.web(sb_admin), oid: sb_oid, name_ja: "通しのテストの EX-001 の取り込みの試験 #{sb_oid}",
                                                                regulatory_category: "gcp", blinding: "double", retention_years: 25,
                                                                dm_user: sb_dm, lead_user: sb_lead, reason: "OQ-SB-03 の準備"))
      sb_en = make_user.call("e2e.sben", locale: "en")
      demo.grant!(sb_study.id, sb_en, "MONITOR")
      sb_spec = Rails.root.join("tmp/e2e/oq_sb03_spec.yaml")
      File.write(sb_spec, Rails.root.join("../studies/EX-001/EX-001_spec.yaml").read.sub(/^  oid: EX-001$/, "  oid: #{sb_oid}"))

      # OQ-SB-04（DS-14。段階 21 の 21-3。2026-12-20 のユーザーの決定）: 架空の試験 EX-001 の spec（試験 OID だけを書き換える）を UAT に
      # 展開した試験 E2F で、DM が版の「出力」から CRF 見本（1 フォーム・一式）と aCRF（一式）を日本語と英語の HTML・PDF で出す。
      # PDF の中身と spec の突き合わせは RSpec spec/requests/crf_pdf_spec.rb
      cf_dm = make_user.call("e2e.cfdm")
      cf_oid = "E2F-#{tag}"
      cf_study = demo.create_study!(oid: cf_oid, name: "通しのテストの CRF 見本・aCRF の試験 #{cf_oid}", dm: cf_dm, lead: make_user.call("e2e.cflead"),
                                    yaml: Rails.root.join("../studies/EX-001/EX-001_spec.yaml").read.sub(/^  oid: EX-001$/, "  oid: #{cf_oid}"))

      # OQ-RND-06（DS-14。段階 21 の 21-4。2026-12-20 のユーザーの決定）: 割付の群を書き換えるため別の試験 E2M（例の spec。最小化法）に
      # 割付 4 例と割付責任者（非盲検）を用意する。通しのテストが毎晩と同じジョブを流し（edc:e2e:rand_verify）、群を 1 件書き換えて
      # （edc:e2e:tamper_allocation）もう一度流す。知らせのメールの宛先と本文は RSpec spec/services/randomization_spec.rb
      rv_oid = "E2M-#{tag}"
      rv_dm = make_user.call("e2e.rvdm")
      rv_study = demo.create_study!(oid: rv_oid, name: "通しのテストの割付の再計算の試験 #{rv_oid}", dm: rv_dm, lead: make_user.call("e2e.rvlead"))
      rv_pi = make_user.call("e2e.rvpi")
      rv_site = demo.enrolling_site!(rv_study.id, rv_dm, "55", "架空病院 55", rv_pi)
      rv_crc = make_user.call("e2e.rvcrc")
      demo.grant!(rv_study.id, rv_crc, "CRC", rv_site.site_id)
      [ [ "0", "M", "1960-04-01" ], [ "1", "F", "1950-02-14" ], [ "0", "F", "1972-08-15" ], [ "2", "M", "1948-09-01" ] ].each do |ecog, sex, birth|
        subject = demo.ready_subject!(rv_study.id, rv_crc, rv_site, ecog:, sex:, birth:)
        demo.ok!(Randomization::Allocate.call(demo.web(rv_pi), study: rv_study.id, subject:))
      end
      rv_rand = make_user.call("e2e.rvrand")
      demo.grant!(rv_study.id, rv_rand, "RAND_MGR")
      # OQ-RND-07（段階 22）: 同じ試験の別の割付責任者が割付のシミュレーションを依頼する（セッションは 1 人 1 つのため、OQ-RND-06 と分ける）
      rs_rand = make_user.call("e2e.rsrand")
      demo.grant!(rv_study.id, rs_rand, "RAND_MGR")

      anon = RequestContext.system(channel: "web", client_ip: "127.0.0.1", user_agent: "e2e")
      start = ->(user) { Db::Scope.write(anon, studies: []) { Identity::Sessions.start!(anon, User.lock.find(user.id), now: Time.current) } }
      token = start.call(crc)
      routes = Rails.application.routes.url_helpers
      draft = demo.sys([ study.id ]) { StudyVersion.latest_draft(study.id).label }
      state = {
        cookie: { name: Identity::Settings.session_cookie, value: token },
        dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(dm) },
        monitor_cookie: { name: Identity::Settings.session_cookie, value: start.call(monitor) },
        pi_cookie: { name: Identity::Settings.session_cookie, value: start.call(pi) },
        rand_cookie: { name: Identity::Settings.session_cookie, value: start.call(rand_mgr) },
        signer_cookie: { name: Identity::Settings.session_cookie, value: start.call(signer) },
        signer: { login: signer.login, password: signer_password },
        lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(lead) },
        pi: { login: pi.login, password: pi_password },
        login: { login: login_user.login, **login },
        # DM が開く画面（ERB から React に移した画面の表示の確かめ。DS-05 19 章）
        dm_paths: [ routes.root_path, routes.study_path(study.id), routes.study_versions_path(study.id),
                    routes.study_version_path(study.id, draft), routes.new_spec_import_path(study.id),
                    routes.protocol_documents_path(study.id), routes.study_sites_path(study.id), routes.study_site_path(study.id, site.id),
                    routes.account_path, routes.connections_path ],
        study: oid,
        subjects_path: routes.subjects_path(study.id),
        subject_path: routes.subject_path(study.id, first.id),
        form_path: routes.form_entry_path(study.id, first.id, scr.id, "IE"),
        vs_path: routes.form_entry_path(study.id, first.id, scr.id, "VS"),
        ae_path: routes.form_entry_path(study.id, second.id, log.id, "AE"),
        cm_path: routes.form_entry_path(study.id, second.id, log.id, "CM"),
        ae_query: ae_query.id,
        queries_path: routes.queries_path(study.id),
        query_drafts_path: routes.query_drafts_path(study.id),
        first_subject: first.subject_no,
        ready_subject: ready.subject_no,
        ready_subject_path: routes.subject_path(study.id, ready.id),
        rand_allocations_path: routes.randomization_allocations_path(study.id),
        sign_subjects: signable.map(&:subject_no),
        sign_subject_path: routes.subject_path(study.id, signable[0].id),
        end_subject_path: routes.subject_path(study.id, ending.id),
        withdraw_subject: withdraw.subject_no,
        withdraw_subject_path: routes.subject_path(study.id, withdraw.id),
        withdraw_vs_path: routes.form_entry_path(study.id, withdraw.id, withdraw_scr.id, "VS"),
        schedule_subject: planned.subject_no,
        schedule_subject_path: routes.subject_path(study.id, planned.id),
        schedule_eot: eot_day.iso8601,
        signatures_path: routes.signatures_path(study.id),
        lock_form_path: routes.form_entry_path(study.id, signable[1].id, sign_scr.id, "ECOG"),
        sdv_path: routes.sdv_records_path(study.id),
        locks_path: routes.locks_path(study.id),
        release_path: routes.release_path(release_study.id),
        viewer_path: routes.study_version_path(study.id, viewer.label),
        review_path: routes.study_version_path(study.id, reviewed.label),
        edit_path: routes.study_version_path(edit_study.id, "r1"),
        # 監査証跡の画面（DS-12 8 章。DM が開く）: 1 例目の VS の入力を絞り込む
        audit_path: routes.audit_trails_path(study.id),
        audit_subject: first.subject_no,
        # 出力の画面（DS-12 7 章。DM が依頼する）
        exports_path: routes.exports_path(study.id),
        # 施設一覧の入力の形（DS-04 8 章。DM。登録中の施設 21 の印を外して確かめるだけで、保存しない）
        sites_path: routes.study_sites_path(study.id),
        # 管理者権限の付け外し（利用者の管理者）と試験の付与の取り消し（DM）。DS-01 5.6
        admin_cookie: { name: Identity::Settings.session_cookie, value: start.call(user_admin) },
        global_target: global_target.login,
        global_target_path: routes.admin_user_path(global_target),
        members_path: routes.study_members_path(study.id),
        revokee: revokee.login,
        pending_email:,
        # 利用者情報の変更（DS-02 3.1）: 利用者の管理者がメールを変える相手と、本人が氏名を変える（global_target の Cookie で）
        profile: { path: routes.admin_user_path(profile_target), login: profile_target.login, tag:,
                   self_cookie: { name: Identity::Settings.session_cookie, value: start.call(global_target) } },
        # 医療機関の辞書（DS-04 21 章）: 辞書の管理者が取り込んで入れ替え、DM が施設の追加の画面で候補を選ぶ（保存はしない）
        institutions: { cookie: { name: Identity::Settings.session_cookie, value: start.call(inst_mgr) },
                        path: routes.admin_institutions_path, csv: inst_csv.to_s, new_site_path: routes.new_study_site_path(study.id) },
        # キーオープン（DS-09 8.1）
        key_open: { study_path: routes.study_path(ko_study.id), key_open_path: routes.key_open_path(ko_study.id),
                    exports_path: routes.exports_path(ko_study.id),
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(ko_dm) },
                    lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(ko_lead) },
                    dm: { login: ko_dm.login, password: ko[:dm] }, lead: { login: ko_lead.login, password: ko[:lead] } },
        # 試験の終了と再開（DS-13 6 章）
        lifecycle: { study_path: routes.study_path(lc_study.id), lifecycle_path: routes.study_lifecycle_path(lc_study.id),
                     sites_path: routes.study_sites_path(lc_study.id),
                     dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(lc_dm) },
                     lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(lc_lead) },
                     dm: { login: lc_dm.login, password: lc[:dm] }, lead: { login: lc_lead.login, password: lc[:lead] } },
        # アーカイブの確定と DB からの削除（DS-13 6.3・9 章）
        purge: { study_id: pg_study.id, oid: pg_study.oid, lifecycle_path: routes.study_lifecycle_path(pg_study.id),
                 dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(pg_dm) },
                 lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(pg_lead) },
                 dm: { login: pg_dm.login, password: pg[:dm] }, lead: { login: pg_lead.login, password: pg[:lead] },
                 # 全体のアーカイブ（DS-13 6.4・10・11 章。16-5）
                 archives_path: routes.admin_archives_path,
                 mgr_cookie: { name: Identity::Settings.session_cookie, value: start.call(ar_mgr) },
                 apr_cookie: { name: Identity::Settings.session_cookie, value: start.call(ar_apr) },
                 mgr: { login: ar_mgr.login, password: ar[:mgr] }, apr: { login: ar_apr.login, password: ar[:apr] } },
        # OQ-SYS-09（DS-14）: 試験の作成から検証済みのアーカイブまで
        oq_sys09: { oid: oq_oid, spec_file: oq_spec.to_s,
                    admin_cookie: { name: Identity::Settings.session_cookie, value: start.call(oq_admin) },
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(oq_dm) },
                    lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(oq_lead) },
                    pi_cookie: { name: Identity::Settings.session_cookie, value: start.call(oq_pi) },
                    crc_cookie: { name: Identity::Settings.session_cookie, value: start.call(oq_crc) },
                    dm: { login: oq_dm.login }, lead: { login: oq_lead.login, password: oq[:lead] },
                    pi: { login: oq_pi.login, password: oq[:pi], email: oq_pi.email }, crc: { email: oq_crc.email } },
        # OQ-SYS-07（DS-14）: 画面・MCP・システムの 3 つの経路の監査証跡
        oq_sys07: { study: au_study.oid, subject: au_subject.subject_no, site: "61", site_name: "架空病院 61", mcp_token: au_token,
                    form_path: routes.form_entry_path(au_study.id, au_subject.id, au_scr.id, "ECOG"),
                    audit_path: routes.audit_trails_path(au_study.id), exports_path: routes.exports_path(au_study.id),
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(au_dm) },
                    crc_cookie: { name: Identity::Settings.session_cookie, value: start.call(au_crc) },
                    dm: { login: au_dm.login }, crc: { login: au_crc.login } },
        # OQ-EC-03（DS-14）: チェックの有効・無効の切り替え
        oq_ec03: { oid: ec_study.oid, version_path: routes.study_version_path(ec_study.id, "r1"), study_path: routes.study_path(ec_study.id),
                   queries_path: routes.queries_path(ec_study.id), audit_path: routes.audit_trails_path(ec_study.id), vs: ec_vs,
                   dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(ec_dm) },
                   crc_cookie: { name: Identity::Settings.session_cookie, value: start.call(ec_crc) }, dm: { login: ec_dm.login } },
        # OQ-REG-01（DS-14）: GCP と GCP 非適用の 2 つの試験
        oq_reg01: reg.transform_values do |r|
          { oid: r[:study].oid, study_path: routes.study_path(r[:study].id), subject: r[:subject].subject_no,
            subject_path: routes.subject_path(r[:study].id, r[:subject].id),
            dm_form_path: routes.form_entry_path(r[:study].id, r[:subject].id, r[:scr].id, "DM"),
            pending_site_path: routes.study_site_path(r[:study].id, r[:pending].id), audit_path: routes.audit_trails_path(r[:study].id),
            crc_cookie: { name: Identity::Settings.session_cookie, value: start.call(r[:crc]) },
            pi_cookie: { name: Identity::Settings.session_cookie, value: start.call(r[:pi]) }, crc: { login: r[:crc].login } }
        end.merge(dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(reg_dm) },
                  monitor_cookie: { name: Identity::Settings.session_cookie, value: start.call(reg_monitor) }), # 1 人 1 つのセッション
        # OQ-SIG-03（DS-14）: 署名の表示と署名の記録の PDF
        oq_sig03: { study: sg_study.oid, subject: sg_subject.subject_no, subject_path: routes.subject_path(sg_study.id, sg_subject.id),
                    exports_path: routes.exports_path(sg_study.id),
                    pi_cookie: { name: Identity::Settings.session_cookie, value: start.call(sg_pi) },
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(sg_dm) },
                    pi: { login: sg_pi.login, password: sg[:pi], name: sg_pi.name_ja } },
        # OQ-SYS-03（DS-14）: タイムゾーンの違う 2 人が同じ記録を見る・画面の言語の切り替え
        oq_sys03: { study: tz_study.oid, audit_path: routes.audit_trails_path(tz_study.id), reason: "OQ-SYS-03 の準備の施設",
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(tz_dm) },
                    lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(tz_lead) } },
        # OQ-IDN-04（DS-14）: MCP の利用者の一括と本人確認待ちの招待。新しい人のメールは準備ごとに変える（前の回の本人確認待ち・招待と重ねない）
        oq_idn04: { study: us_study.oid, site: "65", mcp_token: mcp_token.call(us_dm),
                    members_path: routes.study_members_path(us_study.id), audit_path: routes.audit_trails_path(us_study.id),
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(us_dm) }, dm: { login: us_dm.login },
                    mon: { login: us_mon.login, email: us_mon.email }, chg: { login: us_chg.login, email: us_chg.email },
                    leave: { login: us_leave.login, email: us_leave.email },
                    new: { email: "e2e.usnew.#{tag}@example.invalid", name: "架空 新しい CRC（OQ-IDN-04）" } },
        # OQ-SB-03（DS-14）: EX-001 の取り込みと、ビューアー・spec_get が spec どおりか
        oq_sb03: { study: sb_oid, study_path: routes.study_path(sb_study.id), spec_file: sb_spec.to_s, mcp_token: mcp_token.call(sb_dm),
                   dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(sb_dm) },
                   lead_cookie: { name: Identity::Settings.session_cookie, value: start.call(sb_lead) },
                   en_cookie: { name: Identity::Settings.session_cookie, value: start.call(sb_en) } },
        # OQ-SB-04（DS-14）: CRF 見本・aCRF の日本語・英語の HTML・PDF
        oq_sb04: { study: cf_oid, version_path: routes.study_version_path(cf_study.id, "u1"),
                   dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(cf_dm) } },
        # OQ-RND-06（DS-14）: 毎晩の割付の再計算の記録と、群を書き換えた後の不一致
        oq_rnd06: { study: rv_oid, verifications_path: routes.randomization_verifications_path(rv_study.id),
                    rand_cookie: { name: Identity::Settings.session_cookie, value: start.call(rv_rand) } },
        # OQ-RND-07（DS-14）: 割付のシミュレーション（同じ試験 E2M の割付責任者。実際の割付は使わない）
        oq_rnd07: { study: rv_oid, simulations_path: routes.randomization_simulations_path(rv_study.id),
                    rand_cookie: { name: Identity::Settings.session_cookie, value: start.call(rs_rand) },
                    dm_cookie: { name: Identity::Settings.session_cookie, value: start.call(rv_dm) } }
      }
      path = Rails.root.join("tmp/e2e/state.json")
      FileUtils.mkdir_p(path.dirname)
      File.write(path, JSON.pretty_generate(state), perm: 0o600)
      puts "通しのテストの試験 #{oid} を準備しました（#{path.relative_path_from(Rails.root)}）"
    end

    # 展開の後の全例バッチ（DS-06 7 章。Release::DeployUat がコミットの後に積む Checks::RequestJob と同じ publish_recheck の依頼）を、
    # この場で流す。通しのテストのサーバはジョブを動かさない（Active Job の :test）ため、OQ-EC-03 の通しのテストが展開の後に呼ぶ（DS-14。段階 20 の 20-3）
    desc "通しのテストだけ: 試験の全例バッチ（展開の直後と同じ依頼）を作ってこの場で流す（RAILS_ENV=test・EDC_DB_NAME=edc_e2e だけ）"
    task :checks, [ :oid ] => :environment do |_, args|
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_e2e でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_e2e"

      study_id = Db::Scope.read(RequestContext.system(global_read: true), studies: Exports::Build.all_study_ids) do
        Study.find_by(oid: args[:oid].to_s)&.id
      end
      abort "試験 #{args[:oid]} がありません" unless study_id
      run_id = Checks::Batch.request!(kind: "publish_recheck", study_id:)
      abort "全例バッチを依頼できませんでした（実行中・待ちのバッチがあるか、版がありません）" unless run_id
      Checks::Batch.perform(study_id:, run_id:)
      puts "試験 #{args[:oid]} の全例バッチ #{run_id} を流しました（通しのテストだけ）"
    end

    # 確定の後の満了日は延ばすことだけができる（DB のトリガ）。廃棄の通しのテストのために、管理タスクの接続（edc_migrator。
    # SET ROLE edc_owner）でトリガを止めて、試験とアーカイブの満了日と保持期限を昨日にする（DDL のテスト ⑫ と同じ。通しのテストの DB だけ）
    desc "通しのテストだけ: 確定したアーカイブの保存期間の満了日と保持期限を昨日にする（RAILS_ENV=test・EDC_DB_NAME=edc_e2e だけ）"
    task :expire_archive, [ :oid ] => :environment do |_, args|
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_e2e でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_e2e"

      conn = Archives::Purge.connection
      day = (Time.current.in_time_zone("Asia/Tokyo").to_date - 1).iso8601
      conn.transaction do
        conn.execute("SET LOCAL ROLE edc_owner")
        conn.select_value("SELECT set_config('app.study_ids', $1, true)", "e2e", [ "{#{Exports::Build.all_study_ids.join(',')}}" ])
        conn.execute("ALTER TABLE studies DISABLE TRIGGER studies_lifecycle_guard")
        id = conn.select_value("UPDATE studies SET retain_until = $1::date WHERE oid = $2 AND status = 'archived' RETURNING id", "e2e", [ day, args[:oid].to_s ])
        abort "アーカイブ済みの試験 #{args[:oid]} がありません" unless id
        conn.execute("ALTER TABLE studies ENABLE TRIGGER studies_lifecycle_guard")
        conn.select_value(<<~SQL.squish, "e2e", [ day, id ])
          UPDATE study_archives SET retain_until = $1::date, object_lock_until = $1::date
           WHERE study_id = $2 AND status IN ('finalized', 'purging', 'purged') RETURNING id
        SQL
      end
      puts "試験 #{args[:oid]} の保存期間の満了日と保持期限を #{day} にしました（通しのテストだけ）"
    ensure
      Archives::Purge::Connection.connection_pool.disconnect! if Archives::Purge::Connection.connected?
    end

    # 毎晩の処理（edc:jobs:rand_verify。DS-09 10.3）は割付のある試験の割付ごとに Randomization::VerifyJob を積む。テストのサーバとタスクは
    # ジョブを動かさないため、同じジョブを 1 つの試験だけその場で流す（OQ-RND-06 の通しのテストだけ。積むところは RSpec で確かめる）
    desc "通しのテストだけ: 試験の割付ごとに、毎晩の割付のリプレイ検証のジョブをその場で流す（RAILS_ENV=test・EDC_DB_NAME=edc_e2e だけ）"
    task :rand_verify, [ :oid ] => :environment do |_, args|
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_e2e でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_e2e"

      study_id, rand_ids = Db::Scope.read(RequestContext.system(global_read: true), studies: Exports::Build.all_study_ids) do
        id = Study.find_by(oid: args[:oid].to_s)&.id
        [ id, id && ApplicationRecord.lease_connection.select_values(Randomization::Verify::RAND_IDS_SQL, "e2e", [ id ]) ]
      end
      abort "試験 #{args[:oid]} がありません" unless study_id
      abort "試験 #{args[:oid]} に割付がありません" if rand_ids.empty?
      rand_ids.each do |rand_id|
        r = Randomization::VerifyJob.perform_now(study_id, rand_id)
        puts "試験 #{args[:oid]} の割付 #{rand_id} の毎晩の検証: #{r[:result]}（割付 #{r[:allocations]} 件、最初に違った割付順 #{r[:first_mismatch_seq] || '-'}）"
      end
    end

    # 割付のシミュレーション（DS-09 11 章）は画面の依頼が Randomization::SimulateJob を積む。テストのサーバはジョブを動かさないため、
    # その試験の実行中のシミュレーションのジョブをその場で流す（OQ-RND-07 の通しのテストだけ。積むところは RSpec で確かめる）
    desc "通しのテストだけ: 試験の実行中の割付のシミュレーションのジョブをその場で流す（RAILS_ENV=test・EDC_DB_NAME=edc_e2e だけ）"
    task :simulations, [ :oid ] => :environment do |_, args|
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_e2e でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_e2e"

      sys = RequestContext.system(global_read: true)
      study_id, ids = Db::Scope.read(sys, studies: Exports::Build.all_study_ids) do
        id = Study.find_by(oid: args[:oid].to_s)&.id
        [ id, id && ApplicationRecord.lease_connection.select_values(
          "SELECT id FROM rand_simulations WHERE study_id = $1 AND status = 'queued' ORDER BY id", "e2e", [ id ]
        ) ]
      end
      abort "試験 #{args[:oid]} がありません" unless study_id
      abort "試験 #{args[:oid]} に実行中のシミュレーションがありません" if ids.empty?
      ids.each do |id|
        Randomization::SimulateJob.perform_now(study_id, id)
        row = Db::Scope.read(sys, studies: [ study_id ]) do
          ApplicationRecord.lease_connection.select_one("SELECT status, rule_check FROM rand_simulations WHERE id = $1", "e2e", [ id ])
        end
        puts "試験 #{args[:oid]} のシミュレーション #{id}: #{row['status']}（規則の突き合わせ #{row['rule_check'] || '-'}）"
      end
    end

    # 割付の記録は追記だけ（DB のトリガ）。不一致の通しのテストのために、管理タスクの接続（edc_migrator。SET ROLE edc_owner）でトリガを
    # 止めて、割付順 seq の群を別の群に書き換える（DB を直に書き換えられた場面。expire_archive と同じやり方。通しのテストの DB だけ）
    desc "通しのテストだけ: 割付の記録の群を 1 件書き換える（RAILS_ENV=test・EDC_DB_NAME=edc_e2e だけ）"
    task :tamper_allocation, [ :oid, :seq ] => :environment do |_, args|
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_e2e でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_e2e"

      conn = Archives::Purge.connection
      conn.transaction do
        conn.execute("SET LOCAL ROLE edc_owner")
        conn.select_value("SELECT set_config('app.study_ids', $1, true)", "e2e", [ "{#{Exports::Build.all_study_ids.join(',')}}" ])
        study_id, allocation_id, arm, other = conn.select_rows(<<~SQL.squish, "e2e", [ args[:oid].to_s, args[:seq].to_i ]).first
          SELECT a.study_id, a.id, x.arm,
                 (SELECT c ->> 'code' FROM jsonb_array_elements(sv.spec_json -> 'randomization' -> 'arms') WITH ORDINALITY AS t(c, o)
                   WHERE c ->> 'code' <> x.arm ORDER BY o LIMIT 1)
            FROM studies s JOIN allocations a ON a.study_id = s.id
            JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
            JOIN study_versions sv ON sv.study_id = a.study_id AND sv.id = a.study_version_id
           WHERE s.oid = $1 AND a.seq = $2
        SQL
        abort "試験 #{args[:oid]} に割付順 #{args[:seq]} の割付がありません" unless allocation_id
        abort "spec にほかの群がありません" unless other
        conn.execute("ALTER TABLE unblinded.allocation_arms DISABLE TRIGGER allocation_arms_append_only")
        conn.select_value("UPDATE unblinded.allocation_arms SET arm = $1 WHERE study_id = $2 AND allocation_id = $3 RETURNING arm", "e2e",
                          [ other, study_id, allocation_id ])
        conn.execute("ALTER TABLE unblinded.allocation_arms ENABLE TRIGGER allocation_arms_append_only")
        puts "試験 #{args[:oid]} の割付順 #{args[:seq]} の群を #{arm} から #{other} に書き換えました（通しのテストだけ）"
      end
    ensure
      Archives::Purge::Connection.connection_pool.disconnect! if Archives::Purge::Connection.connected?
    end
  end
end
