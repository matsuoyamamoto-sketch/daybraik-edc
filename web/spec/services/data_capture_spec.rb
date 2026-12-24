# frozen_string_literal: true

require "rails_helper"

# 症例とデータ入力（DS-05）: 登録・状態・Visit・フォームの保存（正規化・検証・表示条件・自動計算・未実施・理由・繰り返しの行・
# 入力完了と取り消し）・施設の移動・UAT 展開（DS-11 4 章）・症例 × Visit の表
RSpec.describe "症例とデータ入力（DS-05）" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site_a) { enrolling_site!(study, dm, "11") }
  let!(:site_b) { enrolling_site!(study, dm, "12") }
  let(:crc) { staff!(study, "CRC", site_a.site_id) }
  let(:ctx) { web_ctx(crc) }
  let(:day) { Time.current.in_time_zone(site_a.timezone).to_date.iso8601 } # 施設の今日（= 登録日）

  def events(action) = audit_events(study.id).select { _1.action == action }
  def vs(values) = { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }

  describe "症例の登録" do
    it "施設の data.entry で登録し、番号（施設番号-連番）・登録日・初めの状態は DB が付ける", urs: %w[URS-DAT-001] do
      s = register!(ctx, study, site_a)
      expect(s).to have_attributes(subject_no: "11-001", status: "screening", study_site_id: site_a.id, registered_study_site_id: site_a.id)
      expect(s.enrolled_on).to be_present
      expect(register!(ctx, study, site_a).subject_no).to eq("11-002")
      expect(events("subject.register").map { _1.new_value["subject_no"] }).to eq(%w[11-001 11-002])
    end

    it "ほかの施設には登録できず、登録中でない施設には登録できない", urs: %w[URS-DAT-001 URS-SITE-002] do
      expect(Subjects::Register.call(ctx, study:, study_site: site_b).code).to eq(:PERMISSION_DENIED)

      apply_bulk!(web_ctx(dm), study, [ { "site" => "13", "name" => { "ja" => "架空病院 13" } } ])
      pending_site = study_site(study, "13")
      other = staff!(study, "CRC", pending_site.site_id)
      expect(Subjects::Register.call(web_ctx(other), study:, study_site: pending_site).code).to eq(:STATE_CONFLICT)
    end
  end

  describe "症例の状態" do
    # 完了・中止を画面で変える試験（spec に observation_end がない。observation_end のある試験は subject_dates_spec.rb。DS-05 4.2）
    let!(:world) { uat_study! { |spec| spec["study"]["subjects"].delete("observation_end") } }

    it "組み入れは適格性の確認日、終了は観察終了日が要り、未来の日付は DB が拒む。訂正で元に戻す", urs: %w[URS-DAT-007] do
      s = register!(ctx, study, site_a)
      change = ->(subject, **args) { Subjects::ChangeStatus.call(ctx, study:, subject:, lock_version: subject.lock_version, **args) }
      apply_change = ->(subject, **args) { call!(Subjects::ChangeStatus, ctx, study:, subject:, lock_version: subject.lock_version, **args) }
      expect(change.(s, to: "enrolled", reason: "適格").code).to eq(:INVALID_INPUT)
      expect(change.(s, to: "enrolled", date: (Date.current + 3).iso8601, reason: "適格").code).to eq(:INVALID_INPUT)
      expect(change.(s, to: "enrolled", date: (Date.parse(day) - 1).iso8601, reason: "適格").message).to include("登録日")
      expect(change.(s, to: "enrolled", date: day, reason: "").code).to eq(:REASON_REQUIRED)
      expect(change.(s, to: "randomized", reason: "割付").code).to eq(:STATE_CONFLICT)

      s = apply_change.(s, to: "enrolled", date: day, reason: "適格性を確認")
      expect(s).to have_attributes(status: "enrolled", eligibility_confirmed_on: Date.parse(day))
      expect(change.(s, to: "completed", date: day, consent_withdrawn_on: day, reason: "完了").code).to eq(:INVALID_INPUT)
      s = apply_change.(s, to: "discontinued", date: day, consent_withdrawn_on: day, reason: "同意撤回")
      expect(s).to have_attributes(status: "discontinued", ended_on: Date.parse(day), consent_withdrawn_on: Date.parse(day))
      expect(s.transitions).to eq(%w[enrolled])

      stale = s.lock_version
      s = apply_change.(s, to: "enrolled", reason: "誤って中止にした")
      expect(s).to have_attributes(status: "enrolled", ended_on: nil, consent_withdrawn_on: nil, eligibility_confirmed_on: Date.parse(day))
      expect(Subjects::ChangeStatus.call(ctx, study:, subject: s, lock_version: stale, to: "completed", date: day, reason: "完了").code)
        .to eq(:STALE_OBJECT)
      expect(events("subject.status_change").map { [ _1.old_value["status"], _1.new_value["status"], _1.reason ] })
        .to eq([ %w[screening enrolled 適格性を確認], %w[enrolled discontinued 同意撤回], %w[discontinued enrolled 誤って中止にした] ])
    end
  end

  describe "Visit を開く" do
    it "登録で随時記録（log）を開く。1 回のイベントは 1 回、繰り返しは次の回。終了後は follow_up・log だけで、ほかは終了日以前の確認で開く",
       urs: %w[URS-DAT-002 URS-DAT-007] do
      s = register!(ctx, study, site_a)
      # 種類が log の Visit は登録と同じトランザクションで開いている（2026-12-13 のユーザーの決定）。1 回だけのため、もう開けない
      expect(log_event(study, s)).to have_attributes(repeat_no: 1, opened_after_end_confirmed: false, opened_by: crc.id, channel: "web")
      expect(events("event_instance.open").map { [ _1.event_oid, _1.new_value ] })
        .to eq([ [ "LOG", { "repeat_no" => 1, "opened_after_end_confirmed" => false, "opened_on_registration" => true } ] ])
      expect(Subjects::OpenEvent.call(ctx, study:, subject: s, event_oid: "LOG").code).to eq(:STATE_CONFLICT)
      expect(open_event!(ctx, study, s, "SCR").repeat_no).to eq(1)
      expect(Subjects::OpenEvent.call(ctx, study:, subject: s, event_oid: "SCR").code).to eq(:STATE_CONFLICT)
      expect(Subjects::OpenEvent.call(ctx, study:, subject: s, event_oid: "NOPE").code).to eq(:INVALID_INPUT)
      open_event!(ctx, study, s, "FU")
      expect(open_event!(ctx, study, s, "FU").repeat_no).to eq(2)

      s = call!(Subjects::ChangeStatus, ctx, study:, subject: s, lock_version: s.lock_version, to: "screen_failed", date: day, reason: "不適格")
      result = Subjects::OpenEvent.call(ctx, study:, subject: s, event_oid: "W4")
      expect(result.code).to eq(:STATE_CONFLICT)
      expect(result.details).to include(confirm_after_end: true)
      expect(open_event!(ctx, study, s, "W4", confirm_after_end: true)).to have_attributes(opened_after_end_confirmed: true)
      expect(open_event!(ctx, study, s, "FU")).to have_attributes(opened_after_end_confirmed: false, repeat_no: 3)
      expect(events("event_instance.open").size).to eq(6)
      expect(events("event_instance.open").last.new_value).not_to have_key("opened_on_registration")
    end

    it "同意撤回の症例では追跡調査を開けない", urs: %w[URS-DAT-007] do
      s = register!(ctx, study, site_a)
      s = call!(Subjects::ChangeStatus, ctx, study:, subject: s, lock_version: s.lock_version, to: "screen_failed", date: day,
                                         consent_withdrawn_on: day, reason: "同意撤回")
      expect(Subjects::OpenEvent.call(ctx, study:, subject: s, event_oid: "FU").code).to eq(:STATE_CONFLICT)
    end
  end

  describe "Visit を閉じて戻す" do
    def close(user, subject, ei) = Subjects::CloseEvent.call(web_ctx(user), study:, subject:, event_instance: ei)
    def opened(s) = read_scope(study) { EventInstance.where(study_id: study.id, subject_id: s.id).order(:event_oid, :repeat_no).pluck(:event_oid, :repeat_no) }

    it "フォームのない Visit を開く前に戻す（理由なし）。監査証跡に開いたときの記録。繰り返しは最後の回だけで、log とフォームのある Visit は閉じない",
       urs: %w[URS-DAT-002 URS-AUD-001] do
      s = register!(ctx, study, site_a)
      scr = open_event!(ctx, study, s, "SCR")
      w4 = open_event!(ctx, study, s, "W4")
      fu1 = open_event!(ctx, study, s, "FU")
      fu2 = open_event!(ctx, study, s, "FU")
      save_form!(ctx, study, scr, "IC", one_row("IC_MAIN", "DSSTDAT" => v(day)))

      result = close(crc, s, w4)
      expect(result).to be_success
      expect(result.value).to include(event_oid: "W4", repeat_no: 1, repeating: false, name: "4 週目")
      expect(opened(s)).to eq([ [ "FU", 1 ], [ "FU", 2 ], [ "LOG", 1 ], [ "SCR", 1 ] ])
      closed = events("event_instance.close")
      expect(closed.size).to eq(1)
      expect(closed.first).to have_attributes(target_type: "event_instance", target_id: w4.id, target_ref: "W4", event_oid: "W4",
                                              subject_id: s.id, actor_id: crc.id, channel: "web", origin: "human", reason: nil, new_value: nil)
      expect(closed.first.old_value).to include("repeat_no" => 1, "opened_after_end_confirmed" => false, "opened_by" => crc.id, "channel" => "web")
      expect(closed.first.old_value["opened_at"]).to be_present
      expect(close(crc, s, w4).code).to eq(:NOT_FOUND)
      expect(open_event!(ctx, study, s, "W4").repeat_no).to eq(1) # また開ける（同じ回）

      not_last = close(crc, s, fu1)
      expect(not_last.code).to eq(:STATE_CONFLICT)
      expect(not_last.message).to eq(I18n.t("subjects.errors.close_not_last", n: 2))
      expect(close(crc, s, fu2).value).to include(repeat_no: 2, repeating: true)
      expect(close(crc, s, fu1)).to be_success
      expect(opened(s).map(&:first)).not_to include("FU")

      expect(close(crc, s, log_event(study, s)).message).to eq(I18n.t("subjects.errors.close_log"))
      expect(close(crc, s, scr).message).to eq(I18n.t("subjects.errors.close_forms"))
      expect(events("event_instance.close").size).to eq(3)
    end

    it "症例の施設の data.entry を持つ人だけ。ほかの症例の Visit・ほかの施設の症例は閉じられない", urs: %w[URS-DAT-002 URS-USR-002] do
      s = register!(ctx, study, site_a)
      w4 = open_event!(ctx, study, s, "W4")
      expect(close(staff!(study, "CRC", site_b.site_id), s, w4).code).to eq(:PERMISSION_DENIED)
      expect(close(staff!(study, "MONITOR", site_a.site_id), s, w4).code).to eq(:PERMISSION_DENIED)
      other = register!(ctx, study, site_a)
      expect(close(crc, other, w4).code).to eq(:NOT_FOUND)
      expect(opened(s)).to include([ "W4", 1 ])
      expect(events("event_instance.close")).to be_empty
    end

    it "フリーズ中の症例では閉じられない（DB のロックの守り）。外れれば閉じられる", urs: %w[URS-DAT-002 URS-LCK-001] do
      s = register!(ctx, study, site_a)
      w4 = open_event!(ctx, study, s, "W4")
      dm_staff = staff!(study, "DM")
      lock_id = call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "subject", target_id: s.id, level: "freeze", reason: "中間解析のため")
      frozen = close(crc, s, w4)
      expect(frozen.code).to eq(:STATE_CONFLICT)
      expect(frozen.details[:reason_code]).to eq("FORM_FROZEN")
      call!(Locks::Release, web_ctx(dm_staff), study:, lock: lock_id, reason: "中間解析が終わった")
      expect(close(crc, s, w4)).to be_success
    end
  end

  describe "フォームの保存" do
    let(:subj) { register!(ctx, study, site_a) }
    let(:scr) { open_event!(ctx, study, subj, "SCR") }

    it "正規化と検証。誤りが 1 つでもあれば何も保存しない。値の監査証跡は DB が書く", urs: %w[URS-DAT-002 URS-AUD-001] do
      bad = save_form(ctx, study, scr, "VS", vs("VSDAT" => v("2026/12/01"), "SYSBP" => v("500"), "WEIGHT" => v("65.25"), "PULSE" => v("７２")))
      expect(bad.code).to eq(:INVALID_INPUT)
      expect(bad.details[:errors].keys).to contain_exactly("VS_MAIN.1.SYSBP", "VS_MAIN.1.WEIGHT")
      expect(form_instance(study, scr, "VS")).to be_nil

      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026/12/01"), "SYSBP" => v("120"), "WEIGHT" => v("065.2"), "PULSE" => v("７２")))
      expect(stored_values(study, scr, "VS")).to eq(
        "VS_MAIN.1.VSDAT" => %w[2026-12-01 value entry], "VS_MAIN.1.SYSBP" => %w[120 value entry],
        "VS_MAIN.1.WEIGHT" => %w[65.2 value entry], "VS_MAIN.1.PULSE" => %w[72 value entry]
      )
      expect(form_instance(study, scr, "VS")).to have_attributes(entry_status: "in_progress", lock_version: 1)
      expect(events("form_instance.create").size).to eq(1)
      expect(events("item_data.create").size).to eq(4)
    end

    it "一時保存の間は保存済みの値を理由なしで変えられ、入力完了にした後（取り消した後も）は理由が要る。同じ値は何もしない。" \
       "先に保存されていれば STALE_OBJECT", urs: %w[URS-DAT-003 URS-AUD-001] do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("120")))
      # 一時保存の間（一度も入力完了にしていない）は理由が要らない。監査証跡の理由は空（DS-05 決定 13）
      save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("125"), "WEIGHT" => v("60")))
      save_form!(ctx, study, scr, "VS", vs("WEIGHT" => v("")))
      expect(events("item_data.update").map { [ _1.item_oid, _1.reason ] }).to eq([ [ "SYSBP", nil ], [ "WEIGHT", nil ] ])
      expect(save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("125")))[:changed]).to eq(0)

      save_form!(ctx, study, scr, "VS", {}, complete: true)
      bad = save_form(ctx, study, scr, "VS", vs("SYSBP" => v("130")))
      expect(bad.details[:errors]).to eq("VS_MAIN.1.SYSBP:reason" => I18n.t("data_capture.errors.reason_required"))
      save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("130", reason: "転記の誤り")))
      expect(stored_values(study, scr, "VS")).to include("VS_MAIN.1.SYSBP" => %w[130 value entry])
      update = events("item_data.update").reverse.find { _1.item_oid == "SYSBP" }
      expect(update).to have_attributes(reason: "転記の誤り")
      expect(update.old_value).to include("value" => "125")

      # 入力完了を取り消して入力中に戻しても、理由は要る（初めて入力完了にした日時は残る）
      fi = form_instance(study, scr, "VS")
      DataCapture::ReopenForm.call(ctx, study:, form_instance: fi, lock_version: fi.lock_version, reason: "SDV で誤りを確認").value
      expect(form_instance(study, scr, "VS")).to have_attributes(entry_status: "in_progress", completed_at: nil, first_completed_at: fi.completed_at)
      bad = save_form(ctx, study, scr, "VS", vs("SYSBP" => v("135")))
      expect(bad.details[:errors]).to eq("VS_MAIN.1.SYSBP:reason" => I18n.t("data_capture.errors.reason_required"))
      expect(save_form(ctx, study, scr, "VS", vs("SYSBP" => v("140", reason: "再測定")), lock_version: 0).code).to eq(:STALE_OBJECT)
    end

    it "未実施の理由は入力必須の項目だけ、一時保存でも新しく付けるときも要る", urs: %w[URS-DAT-003] do
      save_form!(ctx, study, scr, "VS", vs("PULSE" => v(nil, not_done: true), "VSDAT" => v("2026-12-01"))) # 入力必須でない項目は要らない
      expect(save_form(ctx, study, scr, "VS", vs("VSDAT" => v(nil, not_done: true))).details[:errors].keys).to eq(%w[VS_MAIN.1.VSDAT:reason])
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v(nil, not_done: true, reason: "来院できず")))
      expect(stored_values(study, scr, "VS")).to eq("VS_MAIN.1.PULSE" => [ nil, "not_done", "entry" ], "VS_MAIN.1.VSDAT" => [ nil, "not_done", "entry" ])
      expect(events("item_data.update").find { _1.item_oid == "VSDAT" }).to have_attributes(reason: "来院できず")
      # 新しく付けるとき（入力必須の IEYN）
      ie = { "IE_MAIN" => [ { "row_no" => 1, "values" => { "IEYN" => v(nil, not_done: true) } } ] }
      expect(save_form(ctx, study, scr, "IE", ie).details[:errors].keys).to eq(%w[IE_MAIN.1.IEYN:reason])
    end

    it "入力完了は表示中の必須項目がそろうときだけ。完了後に必須を空にするときは確かめて入力中に戻す。取り消しは理由が要る", urs: %w[URS-DAT-002] do
      bad = save_form(ctx, study, scr, "VS", vs("SYSBP" => v("120")), complete: true)
      expect(bad.details[:errors]).to eq("VS_MAIN.1.VSDAT" => I18n.t("data_capture.errors.required"))
      save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("120"), "VSDAT" => v("2026-12-01")), complete: true)
      fi = form_instance(study, scr, "VS")
      expect(fi).to have_attributes(entry_status: "complete", completed_by: crc.id)

      reopen = save_form(ctx, study, scr, "VS", vs("VSDAT" => v("", reason: "日付の誤り")))
      expect(reopen.code).to eq(:STATE_CONFLICT)
      expect(reopen.details).to include(confirm_reopen: true, missing: %w[VS_MAIN.1.VSDAT])
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("", reason: "日付の誤り")), confirm_reopen: true)
      expect(form_instance(study, scr, "VS")).to have_attributes(entry_status: "in_progress", completed_by: nil)
      expect(events("form_instance.reopen").last.reason).to eq(I18n.t("data_capture.auto_reopen_reason"))

      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-02", reason: "日付を入れ直す")), complete: true)
      fi = form_instance(study, scr, "VS")
      reopen = ->(**args) { DataCapture::ReopenForm.call(ctx, study:, form_instance: fi, lock_version: fi.lock_version, **args) }
      other = web_ctx(staff!(study, "CRC", site_b.site_id)) # ほかの施設の CRC は取り消せない
      expect(DataCapture::ReopenForm.call(other, study:, form_instance: fi, lock_version: fi.lock_version, reason: "SDV で誤りを確認").code)
        .to eq(:PERMISSION_DENIED)
      expect(reopen.(reason: "").code).to eq(:REASON_REQUIRED)
      expect(reopen.(reason: "SDV で誤りを確認").value).to have_attributes(entry_status: "in_progress")
      expect(events("form_instance.reopen").last.reason).to eq("SDV で誤りを確認")
      expect(reopen.(reason: "もう一度").code).to eq(:STALE_OBJECT)
    end

    it "表示条件に当たらない項目に値が残れば、消すよう求める（自動では消さない。一時保存の間は理由が要らない）", urs: %w[URS-DAT-002] do
      rows = { "IE_MAIN" => [ { "row_no" => 1, "values" => { "IEYN" => v("N") } } ],
               "IE_UNMET" => [ { "key" => "n1", "values" => { "IETESTCD" => v("IN02") } } ] }
      save_form!(ctx, study, scr, "IE", rows)
      expect(stored_values(study, scr, "IE")).to include("IE_UNMET.1.IETESTCD" => %w[IN02 value entry])

      bad = save_form(ctx, study, scr, "IE", { "IE_MAIN" => [ { "row_no" => 1, "values" => { "IEYN" => v("Y") } } ] })
      expect(bad.details[:errors]).to eq("IE_UNMET.1.IETESTCD" => I18n.t("data_capture.errors.hidden_has_value"))
      save_form!(ctx, study, scr, "IE", { "IE_MAIN" => [ { "row_no" => 1, "values" => { "IEYN" => v("Y") } } ],
                                          "IE_UNMET" => [ { "row_no" => 1, "values" => { "IETESTCD" => v("") } } ] })
    end

    it "自動計算はサーバで計算し source は derived。ほかのフォーム（同じ Visit の IC）の値を参照する", urs: %w[URS-DAT-002 URS-DAT-008] do
      # 計算できない間（同意取得日がない）も、自動計算の項目に送られた値は使わない
      save_form!(ctx, study, scr, "DM", { "DM_MAIN" => [ { "row_no" => 1, "values" => { "SEX" => v("F"), "AGE" => v("99") } } ] })
      expect(stored_values(study, scr, "DM")).to eq("DM_MAIN.1.SEX" => %w[F value entry])

      save_form!(ctx, study, scr, "IC", { "IC_MAIN" => [ { "row_no" => 1, "values" => { "DSSTDAT" => v("2026-12-01") } } ] })
      save_form!(ctx, study, scr, "DM", { "DM_MAIN" => [ { "row_no" => 1, "values" => { "BRTHDAT" => v("1960-05-10"), "SEX" => v("F"), "AGE" => v("1") } } ] })
      expect(stored_values(study, scr, "DM")).to include("DM_MAIN.1.AGE" => %w[66 value derived])

      save_form!(ctx, study, scr, "DM", { "DM_MAIN" => [ { "row_no" => 1, "values" => { "BRTHDAT" => v("1960-12-10", reason: "転記の誤り") } } ] })
      expect(stored_values(study, scr, "DM")).to include("DM_MAIN.1.AGE" => %w[65 value derived])
      derived = events("item_data.update").find { _1.item_oid == "AGE" }
      expect(derived).to have_attributes(reason: I18n.t("data_capture.derived_reason"), origin: "system")
    end

    it "繰り返しの行: 新しい行は仮の名前で送り、削除しても行の値は残る。削除の理由は入力完了にした行だけ要る", urs: %w[URS-DAT-003] do
      log = log_event(study, subj)
      ae = ->(term) { { "AETERM" => v(term), "AESTDAT" => v("2026-11"), "AEONGO" => v("Y"), "AETOXGR" => v("1"), "AESER" => v("N"), "AEREL" => v("RELATED") } }
      save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae.("頭痛") }, { "key" => "n2", "values" => ae.("発熱") },
                                                         { "key" => "n3", "values" => { "AETERM" => v("") } } ] })
      expect(stored_values(study, log, "AE").keys.map { _1.split(".")[1] }.uniq).to eq(%w[1 2])

      # 一度も入力完了にしていない行は、理由なしで削除できる（DS-05 決定 13）
      save_form!(ctx, study, log, "AE", {}, removals: [ { "group" => "AE_MAIN", "row_no" => 1, "reason" => "" } ])
      row = read_scope(study) { ItemGroupRow.find_by(study_id: study.id, group_oid: "AE_MAIN", row_no: 1) }
      expect(row).to have_attributes(remove_reason: nil, removed_by: crc.id)
      expect(row.removed_at).to be_present
      expect(stored_values(study, log, "AE")).to include("AE_MAIN.1.AETERM" => %w[頭痛 value entry])
      bad = save_form(ctx, study, log, "AE", { "AE_MAIN" => [ { "row_no" => 1, "values" => { "AETERM" => v("片頭痛", reason: "修正") } } ] })
      expect(bad.details[:errors]).to eq("AE_MAIN.1.AETERM" => I18n.t("data_capture.errors.row_removed"))

      # 入力完了にした行の削除は理由が要る
      save_form!(ctx, study, log, "AE", {}, complete: true, row: { "group" => "AE_MAIN", "row_no" => 2 })
      bad = save_form(ctx, study, log, "AE", {}, removals: [ { "group" => "AE_MAIN", "row_no" => 2, "reason" => "" } ])
      expect(bad.details[:errors].keys).to eq(%w[AE_MAIN.2:remove])
      save_form!(ctx, study, log, "AE", {}, removals: [ { "group" => "AE_MAIN", "row_no" => 2, "reason" => "重複して登録" } ])
      expect(events("item_group_row.remove").map { [ _1.row_no, _1.reason ] }).to eq([ [ 1, nil ], [ 2, "重複して登録" ] ])
    end

    it "ほかの施設の症例のフォームは保存できない", urs: %w[URS-DAT-002] do
      other = staff!(study, "CRC", site_b.site_id)
      expect(save_form(web_ctx(other), study, scr, "VS", vs("SYSBP" => v("120"))).code).to eq(:PERMISSION_DENIED)
    end
  end

  describe "画面の入力の評価（Draft・Presenter）" do
    it "新しい行の表示条件を、画面の行の名前で返す（同じ行の値を参照）", urs: %w[URS-DAT-002] do
      s = register!(ctx, study, site_a)
      log = log_event(study, s)
      logic = read_scope(study) do
        state = DataCapture::FormState.load(study_id: study.id, event_instance_id: log.id, form_oid: "AE")
        rows = { "AE_MAIN" => [ { "key" => "n1", "values" => { "AEONGO" => { "value" => "Y" } } },
                                { "key" => "n2", "values" => { "AEONGO" => { "value" => "N" } } } ] }
        DataCapture::Presenter.logic(*DataCapture::Draft.evaluate(state, rows))
      end
      expect(logic[:hidden]).to include("AE_MAIN.n1.AEENDAT")
      expect(logic[:hidden]).not_to include("AE_MAIN.n2.AEENDAT")
    end
  end

  describe "施設の移動" do
    it "site.manage を持つ人（DM）が 1 人で移すと、すぐに今の施設が変わる（申請・承認なし。登録した施設は変わらない）",
       urs: %w[URS-DAT-001 URS-DAT-009] do
      s = register!(ctx, study, site_a)
      move = ->(who, from: site_a, reason: "転居のため施設を移る") do
        Subjects::Transfer.call(web_ctx(who), study:, subject: s, from_study_site: from, to_study_site: site_b, reason:)
      end
      expect(move.call(dm, reason: "転居").code).to eq(:REASON_REQUIRED)
      expect(Subjects::Transfer.call(ctx, study:, subject: s, from_study_site: site_a, to_study_site: site_b, reason: "転居のため施設を移る").code)
        .to eq(:PERMISSION_DENIED)
      expect(move.call(staff!(study, "LEAD_DM")).code).to eq(:PERMISSION_DENIED) # site.manage のない LEAD_DM では移せない
      expect(move.call(dm, from: site_b).code).to eq(:STATE_CONFLICT) # 確認の窓で見せた今の施設と違う

      moved = call!(Subjects::Transfer, web_ctx(dm), study:, subject: s, from_study_site: site_a, to_study_site: site_b, reason: "転居のため施設を移る")
      expect(moved).to have_attributes(study_site_id: site_b.id, registered_study_site_id: site_a.id, subject_no: "11-001")
      event = events("subject.transfer").sole
      expect(event).to have_attributes(actor_id: dm.id, reason: "転居のため施設を移る")
      expect(event.new_value).to include("site_code" => "12")
      expect(read_scope(study) { ChangeRequest.where(study_id: study.id).count }).to eq(0)
      expect(move.call(dm).code).to eq(:STATE_CONFLICT) # 同じ確認の内容では重ねて移せない
      expect(Subjects::OpenEvent.call(ctx, study:, subject: s, event_oid: "SCR").code).to eq(:PERMISSION_DENIED)
    end
  end

  describe "UAT 展開" do
    it "下書きから UAT 版を作り、UAT のフォームを新しい版に付け替える。release.request と説明（5 文字以上）が要る", urs: %w[URS-REL-003] do
      s = register!(ctx, study, site_a)
      scr = open_event!(ctx, study, s, "SCR")
      save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("120")))
      first = form_instance(study, scr, "VS").study_version_id

      expect(Release::DeployUat.call(web_ctx(dm), study:, draft: world[2], note: "短い").code).to eq(:INVALID_INPUT)
      expect(Release::DeployUat.call(ctx, study:, draft: world[2], note: "UAT に再展開する").code).to eq(:PERMISSION_DENIED)
      uat = deploy_uat!(dm, study, world[2], note: "UAT に再展開する")
      expect(uat).to have_attributes(kind: "uat", seq: 2, based_on_id: world[2].id)
      expect(first).not_to eq(uat.id)
      expect(form_instance(study, scr, "VS").study_version_id).to eq(uat.id)
      expect(read_scope(study) { DataCapture::Definition.current_version(study.id).id }).to eq(uat.id)
      expect(audit_events(study.id).map(&:action)).to include("release.deploy_uat", "release.migrate_form")
    end
  end

  describe "症例 × Visit の表" do
    it "開いた Visit の状態を数え、施設を限った付与ではその施設の症例だけ", urs: %w[URS-DAT-004] do
      a = register!(ctx, study, site_a)
      register!(web_ctx(staff!(study, "CRC", site_b.site_id)), study, site_b)
      scr = open_event!(ctx, study, a, "SCR")
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01")), complete: true)

      grid = ->(site_ids, **filters) do
        read_scope(study) do
          defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id))
          Subjects::Grid.new(study_id: study.id, defn:, site_ids:, filters:).call
        end
      end
      all = grid.(nil)
      expect(all[:total]).to eq(2)
      row = all[:subjects].find { _1[:subject_no] == "11-001" }
      expect(row[:visits]["SCR"]).to include(status: "partial", repeats: 1, counts: { "complete" => 1, "missing" => 4 })
      expect(row[:visits]).not_to have_key("W4")
      expect(grid.([ site_a.site_id ])[:subjects].map { _1[:subject_no] }).to eq(%w[11-001])
      expect(grid.(nil, status: "enrolled")[:total]).to eq(0)
      expect(grid.(nil, q: "12-")[:subjects].map { _1[:subject_no] }).to eq(%w[12-001])
    end
  end
end
