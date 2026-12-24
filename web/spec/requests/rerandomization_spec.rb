# frozen_string_literal: true

require "rails_helper"
require "csv"

# 同じ症例の再割付（DS-09 決定 23。2026-12-17 のユーザーの決定）: 1 段目は例の最小化法の割付 R1（A・B）、2 段目は Visit RAND2 の
# 奏効の評価 RESP.RSORRES で対象を決める R2（1 段目が A かつ CR・PR: 維持療法 M・経過観察 O）と R2S（SD・PD: 1 段目の群で層別した
# 救援療法 S・T）。例の試験は二重盲検（画面は対象かだけを出し、対象でない理由と前の段の群は出さない）
RSpec.describe "同じ症例の再割付", type: :request do
  let!(:world) { uat_study! { |s| rerand_spec!(s) } }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:dm_staff) { staff!(study, "DM") }
  let(:today) { Date.iso8601(site_today(site)) }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def randomize(subject)
    post randomize_subject_path(study.id, subject.id)
    follow_redirect!
  end

  def panels(subject)
    get subject_path(study.id, subject.id)
    inertia.props[:randomizations]
  end

  # 1 段目を割り付けた症例
  def first_stage!
    subject, = ready_subject!(study, site, crc)
    allocate!(study, subject, pi)
    subject_of(study, subject)
  end

  it "2 段目の欄は対象かだけを出し、入力待ちは条件の項目のフォームへ。割り付けると 2 段目の割付日・対象・前の段の割付を残す",
     urs: %w[URS-RND-016] do
    subject = first_stage!
    sign_in(pi)
    first, second = panels(subject)
    expect(first).to include(stage: 1, multi_stage: true)
    expect(first[:allocation]).to be_present
    expect(first[:can]).to include(unblind: true)
    # RAND2 を開く前: 対象が決まらない（条件の項目のフォームがない）
    expect(second).to include(stage: 2, trigger_event: "RAND2", design: nil, method: nil, target: nil, allocation: nil, unblindings: [])
    check = second[:readiness][:checks].find { _1[:key] == "target" }
    expect(check).to include(ok: false, href: nil)
    expect(check[:label]).to eq(I18n.t("randomization.readiness.target_ng", item: "総合効果", stage: 2, locale: :ja))
    expect(second[:readiness][:checks].find { _1[:key] == "status_stage" }).to include(ok: true)
    expect(second[:can]).to include(allocate: false, unblind: false)

    resp!(study, site, crc, subject, "SD", complete: false)
    second = panels(subject).last
    expect(second[:readiness][:checks].find { _1[:key] == "target" }[:href]).to be_present # 入力完了でなければ入力待ち
    randomize(subject)
    expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.TARGET_INCOMPLETE", locale: :ja))

    resp!(study, site, crc, subject, "SD")
    second = panels(subject).last
    expect(second).to include(design: "割付 R2S（2 段目）", method: I18n.t("randomization.methods.stratified_block", locale: :ja))
    expect(second[:readiness]).to include(ready: true)
    # 前の段の群の因子は値・水準を出さない（盲検）
    expect(second[:readiness][:factors].map(&:symbolize_keys)).to eq([ { item: "SYS.ARMCD", label: "1 段目の群", ok: true, value: nil, level: nil } ])

    randomize(subject)
    expect(flash[:notice]).to include(subject.subject_no)
    alloc = allocation_of(study, subject, stage: 2)
    expect(alloc).to include("rand_id" => "R2S", "prev_allocation_id" => allocation_of(study, subject)["id"])
    expect(alloc["allocated_on"].to_s).to eq(today.iso8601)
    expect(JSON.parse(alloc["target"])).to include("item" => "RESP.RSORRES", "value" => "SD")
    # 盲検の試験では、前の段の群の因子の値・水準と層を伏せる（本当の値は非盲検の表）
    expect(JSON.parse(alloc["factors"])).to eq([ { "item" => "SYS.ARMCD", "level" => "*" } ])
    expect(alloc["stratum"]).to eq("SYS.ARMCD=*")
    expect(arm_of(study, subject, stage: 2)).to be_in(%w[S T])
    expect(subject_of(study, subject)).to have_attributes(status: "randomized", rand_dates: { "2" => today.iso8601 })

    stages = panels(subject)
    expect(stages.map { _1[:stage] }).to eq([ 1, 2 ]) # 3 段目の割付はない
    expect(stages.last[:allocation]).to include(allocated_on: today.iso8601)
    expect(stages.last[:allocation][:factors].sole).to include(item: "SYS.ARMCD", label: "1 段目の群", value: nil, level: "*")
    expect(stages.last[:can]).to include(allocate: false, unblind: false) # 緊急キーオープンは 1 段目の欄だけ
    expect(response.body).not_to include("救援療法", "維持療法", "XY-123")
    randomize(subject)
    expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.ALREADY_RANDOMIZED", locale: :ja))
  end

  it "2 段目の割付日を起点にする Visit の予定と、割付で評価し直すエディットチェックの値（SYS.RANDDT2）", urs: %w[URS-RND-016] do
    subject = first_stage!
    resp!(study, site, crc, subject, "SD")
    sign_in(crc)
    get subject_path(study.id, subject.id)
    w8 = inertia.props[:events].find { _1["oid"] == "W8" }["schedule"].sole
    expect(w8).to include("status" => "undetermined", "anchor" => "SYS.RANDDT2", "anchor_label" => "2 段目の割付日", "target_on" => nil)
    allocate!(study, subject, pi)
    get subject_path(study.id, subject.id)
    w8 = inertia.props[:events].find { _1["oid"] == "W8" }["schedule"].sole
    expect(w8).to include("target_on" => (today + 28).iso8601, "start_on" => (today + 25).iso8601, "end_on" => (today + 31).iso8601)
    expect(subject_of(study, subject).system_date("SYS.RANDDT2")).to eq(today)
    expect(subject_of(study, subject).system_date("SYS.RANDDT3")).to be_nil
  end

  it "KRI の期限超過の Visit: 2 段目の割付日（SYS.RANDDT2）が起点の Visit（W8）も、2 段目の割付の後から数える", urs: %w[URS-RND-016 URS-AI-007] do
    subject = first_stage!
    resp!(study, site, crc, subject, "SD")
    overdue = lambda do
      read_scope(study) { sql_value("SELECT sum(overdue_visits)::integer FROM kri_site_stats($1, $2)", study.id, today + 60) }
    end
    before = overdue.call
    allocate!(study, subject, pi)
    expect(overdue.call).to eq(before + 1) # W8 は 2 段目の割付日 + 28 日（許容 +3、猶予 7 日）で、60 日後には期限超過
  end

  context "2 段目の割付日（SYS.RANDDT2）を表示条件と AI の相対日の起点に使う" do
    let!(:world) do
      uat_study! do |s|
        rerand_spec!(s)
        s["study"]["ai"]["reference_date"] = "SYS.RANDDT2"
        s["forms"].find { _1["oid"] == "RESP" }["item_groups"][0]["items"] <<
          { "oid" => "RSCOM", "label" => { "ja" => "コメント", "en" => "Comment" }, "data_type" => "text", "length" => 200,
            "show_if" => "is_present(SYS.RANDDT2)" }
        s
      end
    end

    it "フォームの表示条件の値と AI の相対日の起点に、その症例の 2 段目の割付日を使う", urs: %w[URS-RND-016] do
      subject = first_stage!
      ei = resp!(study, site, crc, subject, "SD")
      allocate!(study, subject, pi)
      read_scope(study) do
        state = DataCapture::FormState.load(study_id: study.id, event_instance_id: ei.id, form_oid: "RESP")
        expect(state.context).to include("SYS.RANDDT2" => today.iso8601)
        defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id))
        expect(AiView::Reader.new(study_id: study.id, defn:).anchors([ Subject.find(subject.id) ])).to eq(subject.id => [ today, "reference" ])
      end
    end
  end

  context "2 段目の割付日（SYS.RANDDT2）を使うチェック" do
    let!(:world) do
      uat_study! do |s|
        rerand_spec!(s)
        s["edit_checks"] << { "oid" => "EC.RESP.001", "name" => { "ja" => "評価日は再割付の後", "en" => "Assessment after re-randomization" },
                              "category" => "consistency", "target" => "RESP.RSDAT", "assert" => "RESP.RSDAT > SYS.RANDDT2",
                              "message" => { "ja" => "評価日が再割付の日の後ではありません。", "en" => "Assessment date is not after re-randomization." } }
      end
    end

    def outcome(subject)
      read_scope(study) do
        sql_value(<<~SQL.squish, study.id, subject.id)
          SELECT string_agg(cr.outcome, ',') FROM check_results cr
           WHERE cr.study_id = $1 AND cr.subject_id = $2 AND cr.check_oid = 'EC.RESP.001'
        SQL
      end
    end

    it "2 段目の割付で評価し直す（割付の前は判定不能、割付の後は値で判定）", urs: %w[URS-RND-016] do
      subject = first_stage!
      resp!(study, site, crc, subject, "SD")
      expect(outcome(subject)).not_to eq("fail")
      allocate!(study, subject, pi)
      expect(outcome(subject)).to eq("fail") # 評価日 = 2 段目の割付日（今日）
    end
  end

  context "対象の重なりと対象でない症例（R2 は A・B かつ CR・PR・SD、R2S は SD だけ）" do
    let!(:world) do
      uat_study! do |s|
        rerand_spec!(s)
        list = s["randomizations"]["list"]
        list[1]["target"] = { "arms" => %w[A B], "condition" => "RESP.RSORRES in ['CR', 'PR', 'SD']" }
        list[2]["target"] = { "condition" => "RESP.RSORRES in ['SD']" }
        s
      end
    end

    it "対象でない・2 つ以上に当たる症例は、その旨だけを出して割り付けない（理由と前の段の群は出さない）", urs: %w[URS-RND-016] do
      none = first_stage!
      both = first_stage!
      resp!(study, site, crc, none, "PD")
      resp!(study, site, crc, both, "SD")
      sign_in(pi)
      second = panels(none).last
      expect(second).to include(stage: 2, target: { kind: "not_target" }, readiness: nil, design: nil)
      expect(second[:can]).to include(allocate: false)
      randomize(none)
      expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.NOT_RAND_TARGET", locale: :ja))
      second = panels(both).last
      expect(second).to include(target: { kind: "ambiguous" }, readiness: nil)
      randomize(both)
      expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.RAND_TARGET_AMBIGUOUS", locale: :ja))
      expect(allocation_of(study, none, stage: 2)).to be_nil
      expect(allocation_of(study, both, stage: 2)).to be_nil

      # CR は R2 だけ（1 段目の群によらない）
      resp!(study, site, crc, both, "CR", reason: "原資料の転記の誤り")
      expect(panels(both).last).to include(design: "割付 R2（2 段目）", target: nil)
    end
  end

  context "2 段目の割付の Visit にフォームがない（奏効の評価は W4）" do
    let!(:world) do
      uat_study! do |s|
        rerand_spec!(s)
        s["events"].find { _1["oid"] == "RAND2" }.merge!("forms" => [], "window" => { "anchor" => "SYS.RANDDT", "target_day" => 57, "minus" => 7, "plus" => 7 })
        s["events"].find { _1["oid"] == "W4" }["forms"] << "RESP"
        s
      end
    end

    def rand_status(subject, event)
      get subjects_path(study.id)
      inertia.props[:grid]["subjects"].find { _1["id"] == subject.id }["visits"][event]["status"]
    end

    # 症例の詳細の Visit の予定の印（Subjects::Schedule）
    def schedule_of(subject, event)
      get subject_path(study.id, subject.id)
      inertia.props[:events].find { _1["oid"] == event }["schedule"].map { _1["status"] }
    end

    def resp_w4!(subject, value)
      ei = open_event!(web_ctx(crc), study, subject_of(study, subject), "W4")
      save_form!(web_ctx(crc), study, ei, "RESP", one_row("RESP_MAIN", "RSDAT" => v(site_today(site)), "RSORRES" => v(value)), complete: true)
    end

    it "症例一覧の「割付待ち」は 2 段目を待つ症例だけ（対象の入力待ち・対象）。対象でない症例・割り付けた症例は「完了」", urs: %w[URS-RND-016] do
      before_first, = ready_subject!(study, site, crc)
      waiting = first_stage!
      done = first_stage!
      [ before_first, waiting, done ].each { open_event!(web_ctx(crc), study, subject_of(study, _1), "RAND2") }
      sign_in(crc)
      expect(rand_status(before_first, "RAND2")).to eq("complete") # 1 段目を待つ症例は 1 段目の割付の Visit だけ
      expect(rand_status(waiting, "RAND2")).to eq("rand_wait")     # 対象の入力待ち
      expect(schedule_of(waiting, "RAND2")).not_to include("done")  # 予定の印も割付を待つ間は完了にしない
      targets = read_scope(study) do
        defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id))
        Randomization::VisitTargets.new(study_id: study.id, defn:, subject_ids: [ waiting.id ])
      end
      expect(%w[RAND RAND2].map { targets.waiting?(waiting.id, _1) }).to eq([ false, true ]) # 入力待ちはその段の割付の Visit だけ
      resp_w4!(done, "SD")
      expect(rand_status(done, "RAND2")).to eq("rand_wait")        # 対象（R2S）
      allocate!(study, done, pi)
      expect(rand_status(done, "RAND2")).to eq("complete")
      expect(schedule_of(done, "RAND2")).to eq([ "done" ])
    end
  end

  it "緊急キーオープンはすべての段の群を段の順に返し、1 件の開示の記録にすべての段を残す", urs: %w[URS-RND-016 URS-RND-004] do
    subject = first_stage!
    resp!(study, site, crc, subject, "SD")
    allocate!(study, subject, pi)
    sign_in(pi)
    post emergency_unblind_subject_path(study.id, subject.id),
         params: { reason: "重篤な有害事象の治療方針を決めるため", login: pi.login, password: EdcFactory::PASSWORD }, as: :json
    body = response.parsed_body
    expect(body).to include("ok" => true, "allocation_no" => allocation_of(study, subject)["allocation_no"])
    expect(body["arms"].map { _1.values_at("stage", "code", "allocation_no") })
      .to eq([ [ 1, arm_of(study, subject), allocation_of(study, subject)["allocation_no"] ],
               [ 2, arm_of(study, subject, stage: 2), allocation_of(study, subject, stage: 2)["allocation_no"] ] ])
    expect(body["arms"].last["name"]).to eq({ "S" => "救援療法 X 群", "T" => "救援療法 Y 群" }.fetch(body["arms"].last["code"]))
    events = read_scope(study) do
      ApplicationRecord.lease_connection.select_all("SELECT allocation_ids FROM unblinding_events WHERE study_id = $1", "spec", [ study.id ]).to_a
    end
    expect(events.size).to eq(1)
    first, second = panels(subject)
    expect(first[:unblindings].size).to eq(1)
    expect(second[:unblindings]).to eq([]) # 開示の記録は症例に 1 つ（1 段目の欄だけに出す）
  end

  it "割付（非盲検）の一覧: 2 段目の層は本当の値（1 段目の群）。盲検の記録の * は出さない", urs: %w[URS-RND-016 URS-RND-007] do
    subject = first_stage!
    resp!(study, site, crc, subject, "SD")
    allocate!(study, subject, pi)
    sign_in(staff!(study, "RAND_MGR"))
    get randomization_allocations_path(study.id, rand: "R2S")
    expect(response).to have_http_status(:ok)
    expect(inertia.props[:rows].map { _1[:stratum] }).to eq([ "SYS.ARMCD=#{arm_of(study, subject)}" ])
  end

  it "不一致の一覧: 対象の条件の項目を直すと、割付は変えずに対象の条件の行を出す（前の段の群の因子は出さない）", urs: %w[URS-RND-016 URS-RND-006] do
    subject = first_stage!
    ei = resp!(study, site, crc, subject, "SD")
    allocate!(study, subject, pi)
    fi = form_instance(study, ei, "RESP")
    save_form!(web_ctx(crc), study, ei, "RESP", one_row("RESP_MAIN", "RSDAT" => v(site_today(site)), "RSORRES" => v("CR", reason: "原資料の転記の誤り")),
               lock_version: fi.lock_version, complete: true)
    sign_in(dm_staff)
    get randomization_mismatches_path(study.id)
    expect(inertia.props).to include(stages: true, multi: true, cohorts: false, method: nil)
    rows = inertia.props[:rows].select { _1[:rand_id] == "R2S" }
    expect(rows.size).to eq(1)
    expect(rows.sole).to include(item: "RESP.RSORRES", cohort: true, rand_level: "R2S", current_level: nil, level_changed: true,
                                 allocation_no: allocation_of(study, subject, stage: 2)["allocation_no"])
    expect(rows.sole[:form_href]).to be_present
    expect(allocation_of(study, subject, stage: 2)).to include("rand_id" => "R2S")
    get randomization_mismatches_path(study.id, format: :csv)
    csv = CSV.parse(response.body.delete_prefix("﻿"))
    expect(csv.first[3]).to eq(I18n.t("randomization.mismatches.csv.rand_id", locale: :ja))
    expect(csv.find { _1.include?("RESP.RSORRES") }[3]).to eq("R2S")
    expect(response.body).not_to include("SYS.ARMCD")
  end

  it "UAT のテストデータ: SYS.RANDDT2 は前の段の割付日の後だけ。テスト症例の 2 段目の割付日に入る", urs: %w[URS-RND-016] do
    plan = ->(values) do
      input = { "mode" => "append", "subjects" => [ { "subject" => "TEST-001", "site" => "11", "visits" => [], "system_values" => values } ] }
      [ input, read_scope(study) { DataCapture::TestData.plan(study_id: study.id, input:) } ]
    end
    _, bad = plan.call({ "SYS.RANDDT2" => (today - 1).iso8601 })
    expect(bad.errors.map(&:message)).to include(I18n.t("data_capture.test_data.no_prev_stage", key: "SYS.RANDDT2", locale: :ja))
    _, bad = plan.call({ "SYS.RANDDT" => (today - 1).iso8601, "SYS.RANDDT2" => (today - 2).iso8601 })
    expect(bad.errors.map(&:message)).to include(I18n.t("data_capture.test_data.stage_before_prev", key: "SYS.RANDDT2", locale: :ja))
    _, bad = plan.call({ "SYS.RANDDT" => (today - 2).iso8601, "SYS.RANDDT3" => (today - 1).iso8601 })
    expect(bad.errors.map(&:message)).to include(I18n.t("data_capture.test_data.no_stage", key: "SYS.RANDDT3", stage: 3, locale: :ja))

    input, good = plan.call({ "SYS.RANDDT" => (today - 30).iso8601, "SYS.RANDDT2" => (today - 2).iso8601 })
    expect(good.errors).to be_empty
    call!(DataCapture::TestData::Apply, web_ctx(dm), study: study.id, input:, plan_digest: good.digest, plan_id: nil)
    test_subject = read_scope(study) { Subject.find_by!(study_id: study.id, subject_no: "TEST-001") }
    expect(test_subject).to have_attributes(randomized_on: today - 30, rand_dates: { "2" => (today - 2).iso8601 })
    expect(test_subject.system_date("SYS.RANDDT2")).to eq(today - 2)
  end
end
