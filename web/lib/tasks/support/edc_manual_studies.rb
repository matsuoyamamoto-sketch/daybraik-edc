# frozen_string_literal: true

require_relative "edc_demo_study"

# 操作マニュアル（../manual）の DM・モニター・割付責任者・管理者の分の画像に使う架空の試験（edc:manual:prepare・edc:manual:prepare_production が使う）。
#   DEMO-102 … 日々の仕事（定義の改訂・施設・メンバー・クエリ・SDV・ロック・出力・公開の申請）
#   DEMO-103 … 試験の終わり（試験全体のロックがかかっている。キーオープン・終了・アーカイブ）
#   DEMO-105・106 … 割付責任者の分（最小化法で割付 8 例・割付表方式で割付 3 例）。DEMO-104 は管理者の撮影の中で画面から作る。DM・LEAD_DM も
#                    分けて、ほかの分のホームの画像に出さない
# 施設の担当者の分の DEMO-101 とは試験・施設の担当者を分ける（施設の担当者の画像を変えないため）
module EdcManualStudies
  D = EdcDemoStudy
  OID = "DEMO-102"
  NAME = "架空薬 XY-123 の第 III 相試験（操作マニュアルの見本）"
  CLOSING_OID = "DEMO-103"
  CLOSING_NAME = "架空薬 XY-123 の第 I 相試験（操作マニュアルの見本）"
  RAND_OID = "DEMO-105"
  RAND_NAME = "架空薬 XY-789 の第 III 相試験（操作マニュアルの見本）"
  LIST_OID = "DEMO-106"
  LIST_NAME = "架空薬 XY-789 の割付表方式の試験（操作マニュアルの見本）"
  # DEMO-105 で割り付ける症例（施設の番目・ECOG・性別・生年月日）
  RAND_SUBJECTS = [ [ 0, "0", "M", "1950-02-14" ], [ 1, "1", "F", "1966-07-07" ], [ 0, "1", "F", "1955-06-20" ], [ 0, "0", "F", "1971-11-03" ],
                    [ 1, "0", "M", "1948-09-01" ], [ 1, "1", "M", "1969-12-24" ], [ 0, "0", "M", "1962-05-10" ], [ 1, "0", "F", "1958-03-03" ] ].freeze
  # 今の辞書（make_institutions.py と同じ形。架空の医療機関だけ）。管理者の画像で取り込む新しい辞書は 1 件増え、1 件減り、1 件名前が変わる
  INSTITUTIONS = [
    "1319990001,架空大学病院,Kakuu University Hospital,カクウダイガクビョウイン,hospital,13,1000001,千代田区架空町1-1,%<on>s,2026-06-01",
    "1319990002,架空クリニック,,,clinic,13,,千代田区架空町2,%<on>s,2026-06-01",
    "2719990003,架空中央病院,Kakuu Central Hospital,カクウチュウオウビョウイン,hospital,27,5300001,大阪市架空1,%<on>s,2026-06-01"
  ].freeze
  NEW_INSTITUTIONS = [
    INSTITUTIONS[0],
    INSTITUTIONS[2].sub("架空中央病院", "架空中央医療センター").sub("Kakuu Central Hospital", "Kakuu Central Medical Center"),
    "2719990004,架空みなと病院,,カクウミナトビョウイン,hospital,27,5520001,大阪市架空2,%<on>s,2026-06-01"
  ].freeze

  module_function

  def institutions_csv(rows, on) = "\uFEFF#{[ Institutions::CsvFile::COLUMNS.join(','), *rows.map { format(_1, on:) } ].join("\r\n")}\r\n"

  def find_form(study_id, event_instance, form_oid)
    D.sys([ study_id ]) { FormInstance.find_by!(study_id:, event_instance_id: event_instance.id, form_oid:) }
  end

  # 入力完了のフォームの値を理由を付けて直す（画面の修正と同じ）
  def correct_form!(study_id, user, event_instance, form_oid, group, values, reason)
    lock_version = find_form(study_id, event_instance, form_oid).lock_version
    rows = { group => [ { "row_no" => 1, "values" => values.transform_values { { "value" => _1, "reason" => reason } } } ] }
    D.ok!(DataCapture::SaveForm.call(D.web(user), study: study_id, event_instance: event_instance.id, form_oid:, lock_version:, complete: true, rows:))
  end

  def answer!(study_id, user, query, body) = D.ok!(Queries::Respond.call(D.web(user), study: study_id, query:, action: "answer", body:))

  # people: dm・lead・monitor・pi・pi2・crc・crc2（User）。戻り値は画像のスクリプトが使う値
  def daily_study!(people)
    dm, monitor, crc, crc2 = people.values_at(:dm, :monitor, :crc, :crc2)
    study = D.create_study!(oid: OID, name: NAME, dm:, lead: people[:lead])
    id = study.id
    D.grant!(id, people[:lead], "LEAD_DM")
    D.grant!(id, monitor, "MONITOR")
    site = D.enrolling_site!(id, dm, "001", "架空病院", people[:pi])
    site2 = D.enrolling_site!(id, dm, "002", "架空医療センター", people[:pi2])
    D.grant!(id, crc, "CRC", site.site_id)
    D.grant!(id, crc2, "CRC", site2.site_id)
    today = Time.current.in_time_zone(site.timezone).to_date
    vitals = { "VSDAT" => today.iso8601, "SYSBP" => "124", "DIABP" => "78", "PULSE" => "72", "WEIGHT" => "61.5" }
    scr = ->(subject) { D.event_of(id, subject, "SCR") }
    save_vs = ->(user, event, values, complete: true) { D.save_form!(id, user, event, "VS", D.one_row("VS_MAIN", values), complete:) }

    # 001-001: SDV 済みの後に脈拍が直った（SDV 後に修正）
    first = D.ready_subject!(id, crc, site)
    save_vs.call(crc, scr.call(first), vitals)
    D.ok!(Sdv::Record.call(D.web(monitor), study: id, form_instance: find_form(id, scr.call(first), "VS").id))
    correct_form!(id, crc, scr.call(first), "VS", "VS_MAIN", { "PULSE" => "78" }, "転記の誤り")
    # 001-002: 範囲外の血圧のシステムクエリに施設が回答した。割付の後に層別因子（ECOG）が直った
    second = D.ready_subject!(id, crc, site, ecog: "1", sex: "F", birth: "1955-06-20")
    save_vs.call(crc, scr.call(second), vitals.merge("SYSBP" => "210"))
    system_query = D.sys([ id ]) { Query.find_by!(study_id: id, origin: "system") }
    answer!(id, crc, system_query, "原資料を確認しました。測定値のとおりです。")
    D.ok!(Randomization::Allocate.call(D.web(people[:pi]), study: id, subject: second))
    correct_form!(id, crc, scr.call(second), "ECOG", "ECOG_MAIN", { "ECOG101" => "0" }, "判定の転記の誤り")
    # 001-003: 有害事象 3 行。モニターのクエリに施設が回答した
    third = D.ready_subject!(id, crc, site, sex: "F", birth: "1971-11-03")
    rows = [ %w[発熱 1], %w[悪心 2], %w[発疹 1] ].each_with_index.map do |(term, grade), i|
      { "key" => "n#{i + 1}", "values" => { "AETERM" => { "value" => term }, "AESTDAT" => { "value" => today.iso8601 },
                                           "AEONGO" => { "value" => "Y" }, "AETOXGR" => { "value" => grade } } }
    end
    ae = D.save_form!(id, crc, D.log_event(third), "AE", { "AE_MAIN" => rows })[:form_instance]
    monitor_query = D.ok!(Queries::Raise.call(D.web(monitor), study: id, form_instance: ae.id, group: "AE_MAIN", row: 3, item: "AETERM",
                                                             text: "発疹の部位を原資料でご確認ください。", confirm_warnings: true))
    answer!(id, crc, monitor_query, "原資料を確認しました。部位は前腕です。")
    # 002-001: バイタルサインの拡張期血圧が空のまま一時保存。AI のクエリの下書き
    fourth = D.register!(id, crc2, site2)
    save_vs.call(crc2, D.open_event!(id, crc2, fourth, "SCR"), vitals.except("DIABP"), complete: false)
    ai_draft!(study, dm, fourth)
    # 002-002: 治療終了日が 120 日前（追跡調査の予定が期限切れ）
    overdue = D.register!(id, crc2, site2)
    D.save_form!(id, crc2, D.open_event!(id, crc2, overdue, "EOT"), "DSEOT", D.one_row("DSEOT_MAIN", "DSSTDAT" => (today - 120).iso8601))
    test_subject!(id, dm, crc2, today)

    # 準備中の施設（契約の印がまだ）と、AI の一括で残った本人確認待ち
    pending_site!(id, dm, "003", "架空クリニック")
    D.ai_user_bulk!(id, dm, [ { "action" => "grant", "email" => "newcrc2@example.org", "name" => "見本 歩（CRC）", "role" => "CRC", "site" => "003" } ],
                    "施設 003 の担当者の登録")
    D.release_ready!(id, dm, people[:lead]) # プロトコルの原本と UAT の試行
    draft = D.ai_revise_spec!(id, dm, D.with_ai_weight_check(spec_yaml), "体重の範囲のチェックを足した（プロトコル 8.2）")
    vs = ->(subject) { Rails.application.routes.url_helpers.form_entry_path(id, subject.id, scr.call(subject).id, "VS") }
    { study:, draft:, first:, second:, first_vs: vs.call(first), second_vs: vs.call(second) }
  end

  # 例の spec を DEMO-102 の OID にしたもの（取り込みの画像は、これに小さな変更を足したファイルを使う）
  def spec_yaml = D::SAMPLE_SPEC.read.sub(/^  oid: EXAMPLE-001$/, "  oid: #{OID}")

  def ai_draft!(study, dm, subject)
    mcp = RequestContext.mcp(actor: dm, request_id: Edc::Ids.request_id, client_ip: "127.0.0.1", user_agent: "edc-demo")
    point = { "subject" => subject.subject_no, "event" => "SCR", "form" => "VS" }
    drafts = [ { "target" => point.merge("item" => "DIABP"), "text" => { "ja" => "拡張期血圧が未入力です。原資料をご確認ください。" },
                 "reason" => "収縮期血圧は入力済みで、拡張期血圧だけが空です。転記もれの可能性があります。",
                 "evidence" => [ { "point" => point.merge("item" => "SYSBP"), "value_seen" => 124 } ] } ]
    plan = Db::Scope.write(mcp, studies: [ study.id ]) do
      built = Queries::Drafts::Plan.build(study:, drafts:)
      raise "AI の下書きを作れません: #{built.excluded}" if built.accepted.empty?

      Mcp::PlanStore.create!(study_id: study.id, tool: "query_draft_plan", input: { "drafts" => drafts }, base: { "plan_digest" => built.digest },
                             changes: built.accepted, validation: { "errors" => [], "warnings" => [] }, applicable: true, client: "edc-demo")
    end
    D.ok!(Queries::Drafts::Create.call(mcp, study: study.id, plan:) { Mcp::PlanStore.apply!(study.id, plan.number, plan.digest) })
  end

  # UAT の試行で評価するテスト症例（TEST-001）
  def test_subject!(id, dm, crc, today)
    input = { "mode" => "append",
              "subjects" => [ { "subject" => "TEST-001", "site" => "002", "system_values" => { "SYS.ENRLDT" => (today - 30).iso8601 },
                                "visits" => [ { "event" => "SCR", "repeat" => 1, "forms" => [] } ] } ] }
    digest = Db::Scope.read(D.web(dm), studies: [ id ]) { DataCapture::TestData.plan(study_id: id, input:).digest }
    D.ok!(DataCapture::TestData::Apply.call(D.web(dm), study: id, input:, plan_digest: digest, plan_id: nil))
    subject = D.sys([ id ]) { Subject.find_by!(study_id: id, subject_no: "TEST-001") }
    values = { "VSDAT" => (today - 30).iso8601, "SYSBP" => "118", "DIABP" => "74", "PULSE" => "70", "WEIGHT" => "58.0" }
    D.save_form!(id, crc, D.event_of(id, subject, "SCR"), "VS", D.one_row("VS_MAIN", values), complete: true)
  end

  def pending_site!(id, dm, code, name)
    rows = [ { "site" => code, "name" => { "ja" => name }, "irb_approved" => true, "head_approved" => true } ]
    digest = Db::Scope.read(D.web(dm), studies: [ id ]) { Sites::BulkPlan.build(D.web(dm), study: id, rows:).digest }
    D.ok!(Sites::ApplyBulk.call(D.web(dm), study: id, rows:, change_reason: "操作マニュアルの画像の準備", plan_digest: digest,
                                           source: { "kind" => "csv", "file_name" => "demo.csv" }))
  end

  # 割付済みの症例 1 例と、試験全体のロック
  def closing_study!(people)
    dm = people[:dm]
    study = D.create_study!(oid: CLOSING_OID, name: CLOSING_NAME, dm:, lead: people[:lead])
    D.grant!(study.id, people[:lead], "LEAD_DM")
    site = D.enrolling_site!(study.id, dm, "001", "架空病院", people[:pi])
    D.grant!(study.id, people[:crc], "CRC", site.site_id)
    subject = D.ready_subject!(study.id, people[:crc], site)
    D.ok!(Randomization::Allocate.call(D.web(people[:pi]), study: study.id, subject:))
    D.ok!(Locks::Apply.call(D.web(dm), study: study.id, scope: "study", target_id: nil, level: "lock", reason: "最終解析のためのデータの固定"))
    study
  end

  # 割付責任者の画面（割付の一覧・検証・シミュレーション・出力）: 2 施設で 8 例を最小化法で割り付け、毎晩のリプレイ検証を 1 回流す
  def rand_study!(people)
    study, sites = rand_base!(people, RAND_OID, RAND_NAME, D::SAMPLE_SPEC.read, [ %w[001 架空病院], %w[002 架空医療センター] ])
    subjects = RAND_SUBJECTS.map { |i, ecog, sex, birth| allocate_new!(study.id, people, sites, i, ecog:, sex:, birth:) }
    result = Randomization::VerifyJob.perform_now(study.id, design_of(study.id).id)
    raise "リプレイ検証が一致しません: #{result}" unless result[:result] == "match"

    { study:, first: subjects.first }
  end

  # 割付表方式の画面: 性別で層別した 1 つ目の割付表（層ごとに 4 行）を登録し、3 例に使った
  def list_study!(people)
    study, sites = rand_base!(people, LIST_OID, LIST_NAME, list_spec_yaml, [ %w[001 架空病院] ])
    bytes = list_csv(1, F: %w[A B B A], M: %w[B A B A])
    D.ok!(Randomization::Lists.upload(D.web(people[:rand]), study_id: study.id, design: design_of(study.id), file_name: "randlist_1.csv", bytes:,
                                                            reason: "最初の割付表の登録", expected_sha256: Digest::SHA256.hexdigest(bytes)))
    [ [ "F", "1955-06-20" ], [ "M", "1950-02-14" ], [ "F", "1971-11-03" ] ].each { |sex, birth| allocate_new!(study.id, people, sites, 0, sex:, birth:) }
    { study: }
  end

  # 割付表の CSV（層 = 性別）
  def list_csv(first_seq, **strata)
    rows = strata.flat_map { |sex, arms| arms.each_with_index.map { |arm, i| "DM.SEX=#{sex},#{first_seq + i},#{arm}" } }
    "#{[ 'stratum,seq,arm', *rows ].join("\r\n")}\r\n"
  end

  def list_spec_yaml
    spec = EdcSpec::Loader.load(D::SAMPLE_SPEC.read).first or raise "例の spec が読めません"
    spec["randomization"] = spec["randomization"].slice("trigger_event", "eligibility_form", "arms").merge("method" => "list", "factors" => [ { "item" => "DM.SEX" } ])
    YAML.dump(spec)
  end

  def rand_base!(people, oid, name, yaml, site_rows)
    dm, lead = people.values_at(:rand_dm, :rand_lead)
    study = D.create_study!(oid:, name:, dm:, lead:, yaml:)
    D.grant!(study.id, lead, "LEAD_DM")
    D.grant!(study.id, people[:rand], "RAND_MGR")
    sites = site_rows.zip(people.values_at(:pi, :pi2), people.values_at(:crc, :crc2)).map do |(code, site_name), pi, crc|
      D.enrolling_site!(study.id, dm, code, site_name, pi).tap { D.grant!(study.id, crc, "CRC", _1.site_id) }
    end
    [ study, sites ]
  end

  def allocate_new!(id, people, sites, index, **attrs)
    subject = D.ready_subject!(id, people.values_at(:crc, :crc2)[index], sites[index], **attrs)
    D.ok!(Randomization::Allocate.call(D.web(people.values_at(:pi, :pi2)[index]), study: id, subject:))
    subject
  end

  def design_of(study_id)
    D.sys([ study_id ]) { Randomization::Design.for(DataCapture::Definition.for_version(DataCapture::Definition.current_version(study_id))) }
  end

  # 管理者権限を付ける
  def grant_global!(user, *codes)
    D.sys([]) do
      codes.each do |code|
        RoleAssignment.create!(user_id: user.id, study_id: nil, role_id: Role.find_by!(study_id: nil, code:).id, granted_by: User::SYSTEM_ID)
      end
    end
  end
end
