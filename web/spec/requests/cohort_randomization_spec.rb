# frozen_string_literal: true

require "rails_helper"

# 群ごとの割付（DS-09 決定 22。2026-12-17 のユーザーの決定）: 群の項目 DM.DMCOHORT（パート A・B・C）の値で割付を選ぶ。
# パート B は最小化法の割付 RB、パート C は置換ブロック法の割付 RC、パート A は割付なし（決まった群 XA）。
# 症例の詳細の割付の欄・割付・群の訂正の不一致・非盲検の画面の割付の選択・割付ごとのリプレイ検証
RSpec.describe "群ごとの割付", type: :request do
  let!(:world) { uat_study! { |s| cohort_spec!(s) } }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }
  let(:dm_staff) { staff!(study, "DM") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def randomize(subject)
    post randomize_subject_path(study.id, subject.id)
    follow_redirect!
  end

  it "群の値でその群の割付を選ぶ。割付の欄に割付の名前を出し、割付に割付の id と群を残す", urs: %w[URS-RND-014] do
    b, = ready_subject!(study, site, crc, cohort: "B")
    c, = ready_subject!(study, site, crc, cohort: "C")
    sign_in(pi)
    get subject_path(study.id, b.id)
    rand = inertia.props[:randomizations].first
    expect(rand).to include(trigger_event: "RAND", method: I18n.t("randomization.methods.minimization", locale: :ja),
                            design: "割付 RB（群 B（パート B））", cohort: "B（パート B）", unrandomized: nil)
    expect(rand[:readiness][:checks].find { _1[:key] == "cohort" }).to include(ok: true)
    expect(rand[:readiness][:ready]).to be(true)

    randomize(b)
    expect(flash[:notice]).to include(b.subject_no)
    randomize(c)
    expect(allocation_of(study, b)).to include("rand_id" => "RB")
    expect(allocation_of(study, c)).to include("rand_id" => "RC")
    expect(JSON.parse(allocation_of(study, b)["cohort"])).to include("item" => "DM.DMCOHORT", "value" => "B")
    expect(arm_of(study, b)).to be_in(%w[BA BP])
    expect(arm_of(study, c)).to be_in(%w[CA CP])
    get subject_path(study.id, c.id)
    expect(inertia.props[:randomizations].first).to include(design: "割付 RC（群 C（パート C））")
    expect(inertia.props[:randomizations].first[:allocation]).to include(seq: 2) # 割付順は割付をまたいで試験で通す
    expect(response.body).not_to include("XY-123", "プラセボ")
  end

  it "群が決まらない症例は群の項目だけを確かめ、割り付けない", urs: %w[URS-RND-014] do
    subject, = ready_subject!(study, site, crc, cohort: "B", dm_complete: false)
    sign_in(pi)
    get subject_path(study.id, subject.id)
    rand = inertia.props[:randomizations].first
    expect(rand).to include(method: nil, design: nil, cohort: nil, unrandomized: nil)
    check = rand[:readiness][:checks].find { _1[:key] == "cohort" }
    expect(check).to include(ok: false)
    expect(check[:href]).to be_present
    expect(rand[:readiness]).to include(ready: false, factors: [])
    expect(rand[:can]).to include(allocate: false)

    randomize(subject)
    expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.COHORT_INCOMPLETE", locale: :ja))
    expect(allocation_of(study, subject)).to be_nil
  end

  it "割付のない群の症例には「割付なし」と決まった群を出し、割り付けない", urs: %w[URS-RND-014] do
    subject, = ready_subject!(study, site, crc, cohort: "A")
    sign_in(pi)
    get subject_path(study.id, subject.id)
    rand = inertia.props[:randomizations].first
    expect(rand).to include(method: nil, design: nil, cohort: "A（パート A）", readiness: nil,
                            unrandomized: { fixed_arm: "XA XY-123 群（パート A）" })
    expect(rand[:can]).to include(allocate: false)

    randomize(subject)
    expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.COHORT_NOT_RANDOMIZED", locale: :ja))
    expect(subject_of(study, subject).status).to eq("enrolled")
  end

  it "割付の後に群の項目を直すと、割付は変えずに不一致の一覧に割付とともに出す", urs: %w[URS-RND-015 URS-RND-006] do
    subject, = ready_subject!(study, site, crc, cohort: "B")
    allocate!(study, subject, pi)
    scr = read_scope(study) { EventInstance.where(study_id: study.id, subject_id: subject.id, event_oid: "SCR").first }
    fi = form_instance(study, scr, "DM")
    save_form!(web_ctx(crc), study, scr, "DM",
               one_row("DM_MAIN", "BRTHDAT" => v("1960-04-01"), "SEX" => v("M"), "DMCOHORT" => v("C", reason: "原資料の転記の誤り")),
               lock_version: fi.lock_version, complete: true)

    sign_in(dm_staff)
    get randomization_mismatches_path(study.id)
    expect(inertia.props).to include(cohorts: true, method: nil)
    row = inertia.props[:rows].find { _1[:item] == "DM.DMCOHORT" }
    expect(row).to include(rand_id: "RB", cohort: true, rand_level: "RB", current_level: "RC", level_changed: true)
    expect(row[:rand_value]).to eq("B（パート B）")
    expect(row[:form_href]).to be_present
    expect(allocation_of(study, subject)).to include("rand_id" => "RB")

    get randomization_mismatches_path(study.id, format: :csv)
    csv = CSV.parse(response.body.delete_prefix("﻿"))
    expect(csv.first[3]).to eq(I18n.t("randomization.mismatches.csv.rand_id", locale: :ja)) # 割付の列は割付番号の後（「割付番号」などの見出しと見分ける）
    cohort_row = csv.find { _1.include?("DM.DMCOHORT") }
    expect(cohort_row[3]).to eq("RB")
    expect(cohort_row).to include("RC")
    expect(response.body).not_to match(/XY-123|プラセボ/)
  end

  context "割付の Visit にフォームがない（DS-05 9 章）" do
    # パート C の割付 RC は別の割付の Visit RAND2（フォームなし）で割り付ける
    let!(:world) do
      uat_study! do |s|
        cohort_spec!(s)
        rand = s["events"].find { _1["oid"] == "RAND" }
        rand["forms"] = []
        s["events"].insert(s["events"].index(rand) + 1,
                           rand.deep_dup.merge("oid" => "RAND2", "name" => { "ja" => "割付（パート C）", "en" => "Randomization (Part C)" }, "forms" => []))
        s["randomizations"]["list"][1]["trigger_event"] = "RAND2"
      end
    end

    def rand_status(subject, event = "RAND")
      get subjects_path(study.id)
      inertia.props[:grid]["subjects"].find { _1["id"] == subject.id }["visits"][event]["status"]
    end

    it "症例一覧の「割付待ち」は症例の群の割付の Visit だけ。割付のない群の症例は開けば「完了」、群が決まらない症例は「割付待ち」", urs: %w[URS-RND-014] do
      a, = ready_subject!(study, site, crc, cohort: "A")
      b, = ready_subject!(study, site, crc, cohort: "B")
      pending, = ready_subject!(study, site, crc, cohort: "B", dm_complete: false)
      [ b, pending ].each { open_event!(web_ctx(crc), study, subject_of(study, _1), "RAND2") }
      sign_in(crc)
      expect(rand_status(a)).to eq("complete")
      expect(rand_status(b)).to eq("rand_wait")
      expect(rand_status(b, "RAND2")).to eq("complete") # パート B の症例には RC の割付の Visit は割付待ちにしない
      expect(rand_status(pending)).to eq("rand_wait")
      expect(rand_status(pending, "RAND2")).to eq("rand_wait") # 群が決まらない症例は 1 段目のどの割付の Visit も
      allocate!(study, b, pi)
      expect(rand_status(b)).to eq("complete")
    end

    it "割付のない群の症例は、割付をせずに治療終了にできる（組み入れ → 治療終了。DS-05）", urs: %w[URS-RND-014] do
      a, = ready_subject!(study, site, crc, cohort: "A")
      b, = ready_subject!(study, site, crc, cohort: "B")
      [ a, b ].each do |subject|
        eot = open_event!(web_ctx(crc), study, subject_of(study, subject), "EOT")
        save_form!(web_ctx(crc), study, eot, "DSEOT", one_row("DSEOT_MAIN", "DSSTDAT" => v(site_today(site)), "DSDECOD" => v("COMPLETED")), complete: true)
      end
      expect(subject_of(study, a)).to have_attributes(status: "treatment_ended", treatment_ended_on: be_present)
      expect(subject_of(study, b)).to have_attributes(status: "enrolled", treatment_ended_on: nil) # 割付のある群は割付の前は治療終了にしない
    end
  end

  describe "非盲検の画面" do
    before do
      [ "B", "C", "C" ].each do |cohort|
        subject, = ready_subject!(study, site, crc, cohort:)
        allocate!(study, subject, pi)
      end
    end

    it "割付を選ぶ欄を出し、割付の一覧・割付表・リプレイ検証は選んだ割付だけ。出力のタブは割付を選ばない", urs: %w[URS-RND-014 URS-RND-007] do
      sign_in(rand_mgr)
      get randomization_allocations_path(study.id)
      rands = inertia.props[:tabs][:rands]
      expect(rands[:active]).to eq("RB")
      expect(rands[:items].map { _1[:id] }).to eq(%w[RB RC])
      expect(rands[:items].last[:url]).to eq(randomization_allocations_path(study.id, rand: "RC"))
      expect(inertia.props[:tabs][:items].find { _1[:key] == "lists" }[:url]).to eq(randomization_lists_path(study.id, rand: "RB"))
      expect(inertia.props[:rows].map { _1[:arm] }).to all(be_in(%w[BA BP]))
      expect(inertia.props[:arms].map { _1[:code] }).to eq(%w[BA BP])

      get randomization_allocations_path(study.id, rand: "RC")
      expect(inertia.props[:tabs][:rands][:active]).to eq("RC")
      expect(inertia.props[:rows].size).to eq(2)
      expect(inertia.props[:rows].map { _1[:arm] }).to all(be_in(%w[CA CP]))
      expect(inertia.props[:method]).to eq(I18n.t("randomization.methods.permuted_block", locale: :ja))
      log = access_logs(study_id: study.id).select { _1.event == "unblinded_view" }.last
      expect(log.filters).to include("view" => "allocations", "rand" => "RC")

      get randomization_allocations_path(study.id, rand: "RZ")
      expect(response).to have_http_status(:not_found)

      post randomization_verifications_path(study.id, rand: "RC")
      expect(response).to redirect_to(randomization_verifications_path(study.id, rand: "RC"))
      follow_redirect!
      expect(inertia.props[:verifications].first).to include(result: "match", allocations: 2, rand_id: "RC")
      get randomization_verifications_path(study.id)
      expect(inertia.props[:verifications]).to be_empty # RB はまだ検証していない

      get randomization_exports_path(study.id)
      expect(inertia.props[:tabs][:rands]).to be_nil
    end

    it "毎晩の検証は割付ごとにジョブを積む", urs: %w[URS-RND-007] do
      expect { Randomization::Verify.nightly! }.to have_enqueued_job(Randomization::VerifyJob).with(study.id, "RB")
        .and have_enqueued_job(Randomization::VerifyJob).with(study.id, "RC")
    end
  end
end
