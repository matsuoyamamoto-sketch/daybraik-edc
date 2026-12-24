# frozen_string_literal: true

# 割付（DS-09）のテストの準備: 例の spec（最小化法。因子 ECOG.ECOG101・DM.SEX・DM.AGE、割付の Visit は RAND、適格性は IE）で、
# 割り付けられる症例（同意・背景・適格性・ECOG が入力完了、組み入れ済み、RAND を開始済み）を作る
module RandomizationHelpers
  def site_today(ss) = Time.current.in_time_zone(ss.timezone).to_date.iso8601

  def one_row(group, values) = { group => [ { "row_no" => 1, "values" => values } ] }

  # 割り付けられる症例。[症例, RAND の Visit]。cohort: 群ごとの割付（cohort_spec!）の群の項目 DM.DMCOHORT の値（dm_complete: false で
  # 患者背景を一時保存のままにする。群が決まらない症例）
  def ready_subject!(study, ss, user, ecog: "0", sex: "M", birth: "1960-04-01", rand_event: true, cohort: nil, dm_complete: true)
    ctx = web_ctx(user)
    day = site_today(ss)
    subject = register!(ctx, study, ss)
    scr = open_event!(ctx, study, subject, "SCR")
    save_form!(ctx, study, scr, "IC", one_row("IC_MAIN", "DSSTDAT" => v(day)), complete: true)
    dm = { "BRTHDAT" => v(birth), "SEX" => v(sex) }.merge(cohort ? { "DMCOHORT" => v(cohort) } : {})
    save_form!(ctx, study, scr, "DM", one_row("DM_MAIN", dm), complete: dm_complete)
    save_form!(ctx, study, scr, "IE", one_row("IE_MAIN", "IEYN" => v("Y")), complete: true)
    save_form!(ctx, study, scr, "ECOG", one_row("ECOG_MAIN", "RSDAT" => v(day), "ECOG101" => v(ecog)), complete: true)
    subject = subject_of(study, subject)
    call!(Subjects::ChangeStatus, ctx, study:, subject:, lock_version: subject.lock_version, to: "enrolled", date: day, reason: "適格性を確認")
    rand = rand_event ? open_event!(ctx, study, subject_of(study, subject), "RAND") : nil
    [ subject_of(study, subject), rand ]
  end

  # 例の spec を群ごとの割付（DS-09 決定 22）にする（spec/tests/test_cohort_rand.py の cohort と同じ）: 群の項目 DM.DMCOHORT
  # （パート A・B・C）。パート B は例の最小化法の割付 RB（群 BA・BP）、パート C は置換ブロック法の割付 RC（群 CA 2・CP 1）、
  # パート A は割付なしで決まった群 XA
  def cohort_spec!(s)
    s["codelists"] << { "oid" => "CL.COHORT", "name" => { "ja" => "パート", "en" => "Part" }, "data_type" => "text",
                        "items" => %w[A B C].map { { "code" => _1, "decode" => { "ja" => "パート #{_1}", "en" => "Part #{_1}" } } } }
    dm = s["forms"].find { _1["oid"] == "DM" }
    dm["item_groups"][0]["items"] << { "oid" => "DMCOHORT", "label" => { "ja" => "パート", "en" => "Part" }, "data_type" => "single_choice",
                                       "codelist" => "CL.COHORT", "control" => "radio", "required" => true, "cdash" => "DMCOHORT",
                                       "sdtm" => [ { "domain" => "DM", "variable" => "ARMNRS" } ] }
    rb = { "id" => "RB", "cohorts" => [ "B" ] }.merge(s.delete("randomization"))
    rb["arms"] = [ { "code" => "BA", "name" => { "ja" => "XY-123 群", "en" => "XY-123" }, "ratio" => 1 },
                   { "code" => "BP", "name" => { "ja" => "プラセボ群", "en" => "Placebo" }, "ratio" => 1 } ]
    rc = { "id" => "RC", "stage" => 1, "cohorts" => [ "C" ], "method" => "permuted_block", "trigger_event" => "RAND", "eligibility_form" => "IE",
           "arms" => [ { "code" => "CA", "name" => { "ja" => "XY-123 高用量群", "en" => "XY-123 high dose" }, "ratio" => 2 },
                       { "code" => "CP", "name" => { "ja" => "プラセボ群（パート C）", "en" => "Placebo (Part C)" }, "ratio" => 1 } ],
           "block_sizes" => [ 3, 6 ] }
    s["randomizations"] = { "cohort_item" => "DM.DMCOHORT",
                            "fixed_arms" => [ { "cohort" => "A", "code" => "XA", "name" => { "ja" => "XY-123 群（パート A）", "en" => "XY-123 (Part A)" } } ],
                            "list" => [ rb, rc ] }
    s
  end

  # 例の spec を同じ症例の再割付（DS-09 決定 23）のある試験にする（spec/tests/test_rerand.py の rerand と同じ。群の項目なし）:
  # 1 段目は例の最小化法の割付 R1（A・B）。奏効の評価のフォーム RESP（総合効果 RSORRES: CR・PR・SD・PD）を Visit RAND2 に置き、
  # 2 段目は R2（1 段目が A かつ CR・PR: 維持療法 M・経過観察 O の置換ブロック法）と R2S（SD・PD: 1 段目の群で層別した層別ブロック法の
  # 救援療法 S・T）。Visit W8 は 2 段目の割付日（SYS.RANDDT2）が起点
  def rerand_spec!(s)
    s["codelists"] << { "oid" => "CL.RESP", "name" => { "ja" => "総合効果", "en" => "Overall response" }, "data_type" => "text",
                        "items" => %w[CR PR SD PD].map { { "code" => _1, "decode" => { "ja" => _1, "en" => _1 } } } }
    s["forms"] << { "oid" => "RESP", "name" => { "ja" => "奏効の評価", "en" => "Response assessment" }, "domains" => [ "RS" ],
                    "source" => { "version" => "1.0", "section" => "8.2.3" },
                    "item_groups" => [ { "oid" => "RESP_MAIN", "items" => [
                      { "oid" => "RSDAT", "label" => { "ja" => "評価日", "en" => "Assessment Date" }, "data_type" => "date", "required" => true,
                        "sdtm" => [ { "domain" => "RS", "variable" => "RSDTC" } ] },
                      { "oid" => "RSORRES", "label" => { "ja" => "総合効果", "en" => "Overall response" }, "data_type" => "single_choice",
                        "codelist" => "CL.RESP", "control" => "radio", "required" => true, "sdtm" => [ { "domain" => "RS", "variable" => "RSORRES" } ] }
                    ] } ] }
    i = s["events"].index { _1["oid"] == "W4" }
    s["events"].insert(i + 1, { "oid" => "RAND2", "name" => { "ja" => "再割付", "en" => "Re-randomization" }, "type" => "scheduled",
                                "visitnum" => 3.1, "forms" => [ "RESP" ] })
    s["events"].insert(i + 2, { "oid" => "W8", "name" => { "ja" => "再割付の 4 週後", "en" => "Week 4 after re-randomization" },
                                "type" => "scheduled", "visitnum" => 3.2,
                                "window" => { "anchor" => "SYS.RANDDT2", "target_day" => 29, "minus" => 3, "plus" => 3 }, "forms" => [ "VS" ] })
    r1 = { "id" => "R1" }.merge(s.delete("randomization"))
    r2 = { "id" => "R2", "stage" => 2, "target" => { "arms" => [ "A" ], "condition" => "RESP.RSORRES in ['CR', 'PR']" },
           "method" => "permuted_block", "trigger_event" => "RAND2",
           "arms" => [ { "code" => "M", "name" => { "ja" => "維持療法群", "en" => "Maintenance" }, "ratio" => 1 },
                       { "code" => "O", "name" => { "ja" => "経過観察群", "en" => "Observation" }, "ratio" => 1 } ],
           "block_sizes" => [ 2, 4 ] }
    r2s = { "id" => "R2S", "stage" => 2, "target" => { "condition" => "RESP.RSORRES in ['SD', 'PD']" },
            "method" => "stratified_block", "trigger_event" => "RAND2",
            "arms" => [ { "code" => "S", "name" => { "ja" => "救援療法 X 群", "en" => "Rescue X" }, "ratio" => 1 },
                        { "code" => "T", "name" => { "ja" => "救援療法 Y 群", "en" => "Rescue Y" }, "ratio" => 1 } ],
            "block_sizes" => [ 2 ], "factors" => [ { "item" => "SYS.ARMCD" } ] }
    s["randomizations"] = { "list" => [ r1, r2, r2s ] }
    s
  end

  # 再割付の Visit RAND2 の奏効の評価（開いていなければ開く）。[Visit, フォームの記録]
  def resp!(study, ss, user, subject, value, complete: true, reason: nil)
    ctx = web_ctx(user)
    ei = read_scope(study) { EventInstance.find_by(study_id: study.id, subject_id: subject.id, event_oid: "RAND2") } ||
         open_event!(ctx, study, subject_of(study, subject), "RAND2")
    fi = form_instance(study, ei, "RESP")
    save_form!(ctx, study, ei, "RESP", one_row("RESP_MAIN", "RSDAT" => v(site_today(ss)), "RSORRES" => v(value, reason:)),
               complete:, **(fi ? { lock_version: fi.lock_version } : {}))
    ei
  end

  # PI が割り付ける。割付の値（allocation_no など）
  def allocate!(study, subject, pi) = call!(Randomization::Allocate, web_ctx(pi), study:, subject:)

  def allocation_of(study, subject, stage: 1) = read_scope(study) do
    ApplicationRecord.lease_connection.select_one("SELECT * FROM allocations WHERE study_id = $1 AND subject_id = $2 AND stage = $3", "spec",
                                                  [ study.id, subject.id, stage ])
  end

  # 群（非盲検の表。テストだけが SET ROLE で読む）。stage は段（同じ症例の再割付。DS-09 決定 23）
  def arm_of(study, subject, stage: 1)
    ctx = RequestContext.system(global_read: true)
    Db::Scope.unblinded(ctx, studies: [ study.id ], read_only: true) do |s|
      s.connection.select_value(<<~SQL.squish, "spec", [ study.id, subject.id, stage ])
        SELECT x.arm FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
         WHERE a.study_id = $1 AND a.subject_id = $2 AND a.stage = $3
      SQL
    end
  end
end

RSpec.configure do |config|
  config.include RandomizationHelpers
end
