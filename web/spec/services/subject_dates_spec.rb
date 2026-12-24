# frozen_string_literal: true

require "rails_helper"

# 症例の日付（DS-05 4.2、決定 11。2026-12-14 のユーザーの決定）: 例の spec の study.subjects で、治療終了（DSEOT.DSSTDAT）・
# 観察終了（DSEOS の観察終了日・終了理由・同意撤回日）のフォームの入力完了で状態と日付が変わり、取り消し・修正で決め直す。
# 割付のある試験では割付の前の症例は治療終了にしない。完了・中止は画面では変えられない
RSpec.describe "症例の日付（DS-05 4.2）" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:ctx) { web_ctx(crc) }
  let(:day) { site_today(site) }

  def syncs = audit_events(study.id).select { _1.action == "subject.status_sync" }

  def reopen!(ei, form_oid)
    fi = form_instance(study, ei, form_oid)
    call!(DataCapture::ReopenForm, ctx, study:, form_instance: fi, lock_version: fi.lock_version, reason: "架空: 入力の誤り")
  end

  def eos_row(reason, withdrawal: nil)
    one_row("DSEOS_MAIN", { "DSSTDAT" => v(day), "DSDECOD" => v(reason), "DSWDDAT" => withdrawal && v(withdrawal) }.compact)
  end

  it "治療終了のフォームは割付の後に治療終了（観察中）にし、観察終了のフォームの終了理由で完了・中止。取り消すと戻る", urs: %w[URS-DAT-007] do
    subject, = ready_subject!(study, site, crc)
    eot = open_event!(ctx, study, subject, "EOT")
    save_form!(ctx, study, eot, "DSEOT", one_row("DSEOT_MAIN", "DSSTDAT" => v(day), "DSDECOD" => v("COMPLETED")), complete: true)
    expect(subject_of(study, subject)).to have_attributes(status: "enrolled", treatment_ended_on: nil)

    allocate!(study, subject, pi)
    s = subject_of(study, subject)
    expect(s).to have_attributes(status: "treatment_ended", treatment_ended_on: Date.parse(day), randomized_on: Date.parse(day))
    expect(s.transitions(by_form: true)).to eq([])
    refused = Subjects::ChangeStatus.call(ctx, study:, subject: s, lock_version: s.lock_version, to: "completed", date: day, reason: "完了")
    expect([ refused.code, refused.message ]).to match([ :STATE_CONFLICT, include("DSEOS") ])

    eos = open_event!(ctx, study, s, "EOS")
    save_form!(ctx, study, eos, "DSEOS", eos_row("WITHDRAWAL BY SUBJECT", withdrawal: day), complete: true)
    expect(subject_of(study, subject)).to have_attributes(status: "discontinued", ended_on: Date.parse(day),
                                                          consent_withdrawn_on: Date.parse(day), withdrawal_data_use: "retain")
    fix = "架空: 終了理由の誤り"
    save_form!(ctx, study, eos, "DSEOS", one_row("DSEOS_MAIN", "DSSTDAT" => v(day), "DSDECOD" => v("COMPLETED", reason: fix),
                                                 "DSWDDAT" => v("", reason: fix)), complete: true)
    expect(subject_of(study, subject)).to have_attributes(status: "completed", consent_withdrawn_on: nil, withdrawal_data_use: nil)

    reopen!(eos, "DSEOS")
    expect(subject_of(study, subject)).to have_attributes(status: "treatment_ended", ended_on: nil)
    reopen!(eot, "DSEOT")
    expect(subject_of(study, subject)).to have_attributes(status: "randomized", treatment_ended_on: nil)
    expect(syncs.map { [ _1.old_value["status"], _1.new_value["status"], _1.form_oid, _1.origin ] }).to eq(
      [ [ "randomized", "treatment_ended", nil, "system" ], %w[treatment_ended discontinued DSEOS system],
        %w[discontinued completed DSEOS system], %w[completed treatment_ended DSEOS system],
        %w[treatment_ended randomized DSEOT system] ]
    )
  end

  it "日付の前後が合わない入力完了は保存ごと断り、どの項目の値かを言う", urs: %w[URS-DAT-007] do
    subject, = ready_subject!(study, site, crc)
    eos = open_event!(ctx, study, subject, "EOS")
    before = (Date.parse(day) - 1).iso8601
    result = save_form(ctx, study, eos, "DSEOS", one_row("DSEOS_MAIN", "DSSTDAT" => v(before), "DSDECOD" => v("COMPLETED")), complete: true)
    expect(result.code).to eq(:INVALID_INPUT)
    expect(result.message).to include("観察終了日（DSEOS.DSSTDAT の #{before}）", "登録日")
    expect(form_instance(study, eos, "DSEOS")).to be_nil
    expect(subject_of(study, subject)).to have_attributes(status: "enrolled", ended_on: nil)
  end
end
