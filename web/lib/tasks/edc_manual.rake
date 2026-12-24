# frozen_string_literal: true

require_relative "support/edc_demo_study"
require_relative "support/edc_manual_studies"

# 操作マニュアル（../manual）の画面の画像を撮る準備（ローカル専用）。撮り方は ../manual/README.md
#
#   RAILS_ENV=test EDC_DB_NAME=edc_manual bin/rails edc:db:rebuild       … 画像専用の DB を作り直す（症例番号・利用者をいつも同じにするため、毎回）
#   RAILS_ENV=test EDC_DB_NAME=edc_manual bin/rails edc:manual:prepare   … 架空の試験 DEMO-101（施設の担当者）・DEMO-102・103（DM・モニター・管理者）・
#                                                                          DEMO-105・106（割付責任者）・施設・利用者・症例を作る（support/edc_manual_studies.rb）
#   RAILS_ENV=test EDC_DB_NAME=edc_manual_prod EDC_ENVIRONMENT=production bin/rails edc:db:rebuild
#   RAILS_ENV=test EDC_DB_NAME=edc_manual_prod EDC_ENVIRONMENT=production bin/rails edc:manual:prepare_production
#                                                                        … 公開の承認の画像の本番環境の側（DEMO-102 の枠と DM・LEAD_DM だけ）
#   RAILS_ENV=test EDC_DB_NAME=edc_manual bin/rails edc:manual:simulations
#                                                                        … 撮影の中で依頼した割付のシミュレーションを流す（テストのサーバはジョブを動かさない）
#
# パスワードなどは tmp/manual/state.json・production.json（.gitignore の tmp/）に書く。人・施設・試験はすべて架空
module EdcManualPeople
  module_function

  # 有効な利用者を作る。[User, ログインの情報]
  def create!(login, name, now: Time.current)
    password = "Demo-#{SecureRandom.alphanumeric(16)}"
    secret = ROTP::Base32.random
    user = EdcDemoStudy.sys([]) do
      User.create!(login:, email: login, name_ja: name, status: "active", locale: "ja", password:, password_changed_at: now, activated_at: now,
                   identity_verified_at: now, identity_verified_by: User::SYSTEM_ID, identity_verification_method: "staff_directory").tap do |u|
        credential = MfaCredential.create!(user_id: u.id, secret:, confirmed_at: now)
        Identity::RecoveryCodes.generate!(u, credential, now:) # ないとアカウントの画面に「残りが 0 個」の注意が出る
      end
    end
    [ user, { login:, password:, secret: } ]
  end

  def write_state(name, state)
    path = Rails.root.join("tmp/manual", name)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, JSON.pretty_generate(state), perm: 0o600)
    path.relative_path_from(Rails.root)
  end
end

namespace :edc do
  namespace :manual do
    desc "操作マニュアルの画像の試験・症例・利用者を作る（RAILS_ENV=test・EDC_DB_NAME=edc_manual だけ）"
    task prepare: :environment do
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_manual でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_manual"
      abort "先に edc:db:rebuild で DB を作り直してください" if User.find_by_login("crc@example.org")

      demo = EdcDemoStudy
      now = Time.current
      person = ->(login, name) { EdcManualPeople.create!(login, name, now:) }
      dm, dm_login = person.call("dm@example.org", "見本 真理（DM）")
      lead, lead_login = person.call("lead@example.org", "見本 直樹（LEAD_DM）")
      monitor, monitor_login = person.call("monitor@example.org", "見本 健（モニター）")
      pi, pi_login = person.call("pi@example.org", "見本 太郎（責任医師）")
      crc, crc_login = person.call("crc@example.org", "見本 花子（CRC）")

      study = demo.create_study!(oid: "DEMO-101", name: "架空薬 XY-123 の第 II 相試験（操作マニュアルの見本）", dm:, lead:)
      demo.grant!(study.id, lead, "LEAD_DM")
      demo.grant!(study.id, monitor, "MONITOR")
      site = demo.enrolling_site!(study.id, dm, "01", "架空病院", pi)
      demo.grant!(study.id, crc, "CRC", site.site_id)
      today = now.in_time_zone(site.timezone).to_date
      vitals = { "VSDAT" => today.iso8601, "SYSBP" => "124", "DIABP" => "78", "PULSE" => "72", "WEIGHT" => "61.5" }
      screening = ->(subject) { demo.event_of(study.id, subject, "SCR") }

      # 01-001: 全フォームが入力完了（署名できる）
      signable = demo.ready_subject!(study.id, crc, site)
      demo.save_form!(study.id, crc, screening.call(signable), "VS", demo.one_row("VS_MAIN", vitals), complete: true)
      demo.save_form!(study.id, crc, demo.event_of(study.id, signable, "RAND"), "VS", demo.one_row("VS_MAIN", vitals), complete: true)
      # 01-002: 割付の前提条件がそろっている
      ready = demo.ready_subject!(study.id, crc, site, ecog: "1", sex: "F", birth: "1955-06-20")
      demo.save_form!(study.id, crc, screening.call(ready), "VS", demo.one_row("VS_MAIN", vitals), complete: true)
      # 01-003: 有害事象 3 行と、モニターのクエリ（システムクエリは撮影の中で画面から出す）
      logged = demo.ready_subject!(study.id, crc, site, sex: "F", birth: "1971-11-03")
      rows = [ %w[発熱 1], %w[悪心 2], %w[発疹 1] ].each_with_index.map do |(term, grade), i|
        { "key" => "n#{i + 1}", "values" => { "AETERM" => { "value" => term }, "AESTDAT" => { "value" => today.iso8601 },
                                             "AEONGO" => { "value" => "Y" }, "AETOXGR" => { "value" => grade } } }
      end
      ae = demo.save_form!(study.id, crc, demo.log_event(logged), "AE", { "AE_MAIN" => rows })[:form_instance]
      demo.ok!(Queries::Raise.call(demo.web(monitor), study: study.id, form_instance: ae.id, group: "AE_MAIN", row: 3, item: "AETERM",
                                                      text: "発疹の部位を原資料でご確認ください。", confirm_warnings: true))
      # 01-004: 治療終了日を 120 日前で一時保存（追跡調査の予定が期限切れになる）
      planned = demo.register!(study.id, crc, site)
      demo.save_form!(study.id, crc, demo.open_event!(study.id, crc, planned, "EOT"), "DSEOT",
                      demo.one_row("DSEOT_MAIN", "DSSTDAT" => (today - 120).iso8601))

      # 招待中の CRC（リンクから有効化する画面）
      invitee = demo.sys([]) do
        User.create!(login: "newcrc@example.org", email: "newcrc@example.org", name_ja: "見本 新子（CRC）", status: "invited", locale: "ja",
                     identity_verified_at: now, identity_verified_by: User::SYSTEM_ID, identity_verification_method: "staff_directory")
      end
      demo.grant!(study.id, invitee, "CRC", site.site_id)
      token = demo.sys([]) do
        Identity::OneTimeTokens.issue!(invitee, purpose: Identity::Invitation::PURPOSE, created_by: User::SYSTEM_ID, valid_for: 72.hours, now:)
      end

      routes = Rails.application.routes.url_helpers
      state = { study: study.oid, crc: crc_login, pi: pi_login, invitation_path: routes.invitation_path(token:),
                study_path: routes.study_path(study.id), subjects_path: routes.subjects_path(study.id), queries_path: routes.queries_path(study.id),
                signatures_path: routes.signatures_path(study.id), members_path: routes.study_members_path(study.id), account_path: routes.account_path,
                exports_path: routes.exports_path(study.id), today: today.iso8601,
                signable: { no: signable.subject_no, path: routes.subject_path(study.id, signable.id) },
                ready: { no: ready.subject_no, path: routes.subject_path(study.id, ready.id) },
                ae_path: routes.form_entry_path(study.id, logged.id, ae.event_instance_id, "AE"),
                planned: { no: planned.subject_no, path: routes.subject_path(study.id, planned.id) } }

      # DM・モニター・管理者の分（DEMO-102・103）
      center = { dm:, lead:, monitor: }
      { pi: [ "pi2@example.org", "見本 次郎（責任医師）" ], pi2: [ "pi3@example.org", "見本 三郎（責任医師）" ],
        crc: [ "crc2@example.org", "見本 桜（CRC）" ], crc2: [ "crc3@example.org", "見本 楓（CRC）" ] }.each { |key, args| center[key], = person.call(*args) }
      daily = EdcManualStudies.daily_study!(center)
      closing = EdcManualStudies.closing_study!(center)
      # 割付責任者の分（DEMO-105・106）
      rand_user, rand_login = person.call("rand@example.org", "見本 円（割付責任者）")
      rand_dm, = person.call("dm2@example.org", "見本 遥（DM）")
      rand_lead, = person.call("lead2@example.org", "見本 薫（LEAD_DM）")
      rand_people = center.merge(rand: rand_user, rand_dm:, rand_lead:)
      rand = EdcManualStudies.rand_study!(rand_people)
      list = EdcManualStudies.list_study!(rand_people)
      new_list = Rails.root.join("tmp/manual/randlist_2.csv")
      FileUtils.mkdir_p(new_list.dirname)
      File.write(new_list, EdcManualStudies.list_csv(1, F: %w[B A A B], M: %w[A B B A]))
      admin, admin_login = person.call("admin@example.org", "見本 守（管理者）")
      approver, approver_login = person.call("approver@example.org", "見本 光（アーカイブの承認）")
      locked, = person.call("locked@example.org", "見本 葵（CRC）")
      demo.grant!(daily[:study].id, locked, "CRC", demo.sys([ daily[:study].id ]) { StudySite.find_by!(study_id: daily[:study].id, site_code: "002") }.site_id)
      demo.sys([]) do
        Access::GlobalRoles.sync!
        Audit.flush!
        locked.update!(failed_attempts: 5, locked_at: now, lock_reason: "failed_attempts")
      end
      EdcManualStudies.grant_global!(admin, "USER_ADMIN", "STUDY_ADMIN", "INSTITUTION_MGR", "AUDIT_GLOBAL", "ARCHIVE_MGR")
      EdcManualStudies.grant_global!(approver, "ARCHIVE_APPROVER")
      # 医療機関の辞書: 今の辞書を入れておき、撮影の中で管理者が新しい CSV を取り込む
      csv = ->(rows, on) { EdcManualStudies.institutions_csv(rows, on.iso8601) }
      staged = demo.ok!(Institutions::Stage.call(demo.web(admin), file_name: "institutions_#{(today << 6).strftime('%Y%m')}.csv",
                                                                  bytes: csv.call(EdcManualStudies::INSTITUTIONS, today << 6)))
      demo.ok!(Institutions::Apply.call(demo.web(admin), import_id: staged.id))
      new_csv = Rails.root.join("tmp/manual/institutions_#{today.strftime('%Y%m')}.csv")
      FileUtils.mkdir_p(new_csv.dirname)
      File.write(new_csv, csv.call(EdcManualStudies::NEW_INSTITUTIONS, today))
      # 取り込みの画像の spec: 今の下書き（AI の改訂）に、年齢のラベルの変更を足したファイル
      spec_file = Rails.root.join("tmp/manual/DEMO-102_spec.yaml")
      File.write(spec_file, demo.with_ai_weight_check(EdcManualStudies.spec_yaml)
                                .sub("label: {ja: 年齢（同意取得時）, en: Age at Consent}", "label: {ja: 同意取得時の年齢, en: Age at Consent}"))

      did = daily[:study].id
      cid = closing.id
      rid = rand[:study].id
      state.merge!(
        dm: dm_login, lead: lead_login, monitor: monitor_login, admin: admin_login, approver: approver_login,
        daily: { oid: daily[:study].oid, draft: daily[:draft].label, spec_file: spec_file.to_s, new_institutions: new_csv.to_s,
                 path: routes.study_path(did), versions: routes.study_versions_path(did), import: routes.new_spec_import_path(did),
                 release: routes.release_path(did), sites: routes.study_sites_path(did), new_site: routes.new_study_site_path(did),
                 site_import: routes.new_site_import_path(did), members: routes.study_members_path(did), protocols: routes.protocol_documents_path(did),
                 checks: routes.study_check_runs_path(did), queries: routes.queries_path(did), drafts: routes.query_drafts_path(did),
                 stats: routes.query_stats_path(did), subjects: routes.subjects_path(did), sdv: routes.sdv_records_path(did),
                 mismatches: routes.randomization_mismatches_path(did), locks: routes.locks_path(did), kri: routes.kri_path(did),
                 exports: routes.exports_path(did), audit: routes.audit_trails_path(did), first: daily[:first].subject_no,
                 second: daily[:second].subject_no, first_vs: daily[:first_vs], second_vs: daily[:second_vs] },
        closing: { oid: closing.oid, key_open: routes.key_open_path(cid), lifecycle: routes.study_lifecycle_path(cid), sites: routes.study_sites_path(cid) },
        rand: rand_login,
        randomization: { oid: rand[:study].oid, allocations: routes.randomization_allocations_path(rid), verifications: routes.randomization_verifications_path(rid),
                         simulations: routes.randomization_simulations_path(rid), exports: routes.randomization_exports_path(rid),
                         subject: routes.subject_path(rid, rand[:first].id), list_oid: list[:study].oid,
                         lists: routes.randomization_lists_path(list[:study].id), new_list: new_list.to_s },
        locked_user: routes.admin_user_path(locked.id), monitor_user: routes.admin_user_path(monitor.id), users: routes.admin_users_path,
        institutions: routes.admin_institutions_path, archives: routes.admin_archives_path, global_audit: routes.admin_audit_trails_path
      )
      puts "操作マニュアルの画像の試験 #{[ study, daily[:study], closing, rand[:study], list[:study] ].map(&:oid).join('・')} を準備しました（#{EdcManualPeople.write_state('state.json', state)}）"
    end

    # 画面の依頼が積むのと同じジョブ（Randomization::SimulateJob）を、その場で流す
    desc "撮影の中で依頼した割付のシミュレーションを流す（RAILS_ENV=test・EDC_DB_NAME=edc_manual だけ）"
    task simulations: :environment do
      abort "RAILS_ENV=test・EDC_DB_NAME=edc_manual でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_manual"

      queued = EdcDemoStudy.sys(Exports::Build.all_study_ids) do
        ApplicationRecord.lease_connection.select_rows("SELECT study_id, id FROM rand_simulations WHERE status = 'queued' ORDER BY id")
      end
      abort "実行中のシミュレーションがありません" if queued.empty?
      queued.each { |study_id, id| Randomization::SimulateJob.perform_now(study_id, id) }
    end

    desc "公開の承認の画像の本番環境の側を作る（RAILS_ENV=test・EDC_DB_NAME=edc_manual_prod・EDC_ENVIRONMENT=production だけ）"
    task prepare_production: :environment do
      unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_manual_prod" && Mcp::Settings.env == "production"
        abort "RAILS_ENV=test・EDC_DB_NAME=edc_manual_prod・EDC_ENVIRONMENT=production でだけ使えます"
      end
      abort "先に edc:db:rebuild で DB を作り直してください" if User.find_by_login("dm@example.org")

      demo = EdcDemoStudy
      dm, = EdcManualPeople.create!("dm@example.org", "見本 真理（DM）")
      lead, lead_login = EdcManualPeople.create!("lead@example.org", "見本 直樹（LEAD_DM）")
      admin, admin_login = EdcManualPeople.create!("admin@example.org", "見本 守（管理者）")
      demo.sys([]) do
        Access::GlobalRoles.sync!
        Audit.flush!
      end
      EdcManualStudies.grant_global!(admin, "USER_ADMIN", "STUDY_CREATOR")
      study = demo.ok!(Studies::Create.call(demo.web(admin), oid: EdcManualStudies::OID, name_ja: EdcManualStudies::NAME, regulatory_category: "gcp",
                                                             blinding: "double", retention_years: 15, dm_user: dm, lead_user: lead))
      state = { lead: lead_login, admin: admin_login, requests: Rails.application.routes.url_helpers.change_requests_path(study.id) }
      puts "操作マニュアルの画像の本番環境の側を準備しました（#{EdcManualPeople.write_state('production.json', state)}）"
    end
  end
end
