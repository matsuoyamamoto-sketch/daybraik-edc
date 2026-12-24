# frozen_string_literal: true

require "rails_helper"

# Visit の予定（DS-05 決定 14・7.2。2026-12-14・15 のユーザーの決定）: 例の spec は SCR・W4 が割付日（SYS.RANDDT）、
# 追跡調査 FU（繰り返し）が治療終了日（DSEOT.DSSTDAT）を起点にする。許容範囲の 7 日前から「もうすぐ」、許容範囲の中は「実施できる」、
# 許容範囲の後は「入力待ち」、入力期限（許容範囲の終わり + 14 日）の後は「期限切れ」。起点の日がなければ「予定日未定」
RSpec.describe "Visit の予定（DS-05 7.2）" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:ctx) { web_ctx(crc) }
  let(:today) { Date.parse(site_today(site)) }

  # 試験の今の版の Subjects::Schedule（Db::Scope の中で）
  def with_schedule
    read_scope(study) do
      defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id))
      yield Subjects::Schedule.new(study_id: study.id, defn:)
    end
  end

  def slots(subject, days: 0)
    now = Time.current + days.days
    record = subject_of(study, subject)
    with_schedule { _1.call([ record ], now:) }.fetch(subject.id)
  end

  def slot(subject, event, repeat = 1, days: 0) = slots(subject, days:).find { _1.event_oid == event && _1.repeat_no == repeat }

  # 施設の準備（enrolling_site!）で付けた責任医師
  def site_pi_email
    sql = "SELECT u.email FROM access_effective_permissions p JOIN users u ON u.id = p.user_id " \
          "WHERE p.study_id = $1 AND p.site_id = $2 AND p.role_code = 'PI' AND u.id <> $3 LIMIT 1"
    read_scope(study) { sql_value(sql, study.id, site.site_id, pi.id) }
  end

  # 割付済みの症例（今日が割付日 = Day 1）
  def randomized!
    subject, = ready_subject!(study, site, crc)
    allocate!(study, subject, pi)
    subject_of(study, subject)
  end

  it "日付は Day 1 が起点で Day 0 はなく、n 回目は interval_days ずつずれる（in_window と同じ）" do
    d1 = Date.new(2027, 1, 10)
    expect(Subjects::Schedule.window_dates({ "target_day" => 29, "minus" => 3, "plus" => 3 }, d1, 1))
      .to eq([ Date.new(2027, 2, 7), Date.new(2027, 2, 4), Date.new(2027, 2, 10) ])
    expect(Subjects::Schedule.window_dates({ "target_day" => -14, "minus" => 14, "plus" => 13 }, d1, 1))
      .to eq([ Date.new(2026, 12, 27), Date.new(2026, 12, 13), Date.new(2027, 1, 9) ])
    expect(Subjects::Schedule.window_dates({ "target_day" => 85, "minus" => 14, "plus" => 14, "interval_days" => 84 }, d1, 2))
      .to eq([ Date.new(2027, 6, 27), Date.new(2027, 6, 13), Date.new(2027, 7, 11) ])
    # 許容範囲の端の Day 0 は、始まりなら Day 1、終わりなら Day -1
    expect(Subjects::Schedule.window_dates({ "target_day" => 1, "minus" => 1 }, d1, 1)).to eq([ d1, d1, d1 ])
    expect(Subjects::Schedule.window_dates({ "target_day" => -1, "plus" => 1 }, d1, 1)).to eq([ d1 - 1, d1 - 1, d1 - 1 ])
  end

  it "一覧のセルの印は、その Visit の回のうちいちばん急ぐもの（予定・入力完了は印にしない）。入力の猶予日数の既定は 14 日" do
    slot = ->(status) { Subjects::Schedule::Slot.new(event_oid: "FU", repeat_no: 1, instance_id: nil, status:, anchor: "SYS.RANDDT", target_on: nil,
                                                     start_on: nil, end_on: nil, due_on: nil) }
    mark = ->(*statuses) { Subjects::Schedule.mark(statuses.map { slot.call(_1) })&.status }
    expect(mark.call("done", "soon", "overdue", "open")).to eq("overdue")
    expect(mark.call("awaiting", "overdue")).to eq("overdue")
    expect(mark.call("undetermined", "soon", "awaiting", "open")).to eq("awaiting")
    expect(mark.call("undetermined", "soon", "open")).to eq("open")
    expect(mark.call("undetermined", "soon")).to eq("soon")
    expect(mark.call("planned", "undetermined")).to eq("undetermined")
    expect(mark.call("planned", "done")).to be_nil
    expect(DataCapture::Definition.new({ "study" => {} }).entry_grace_days).to eq(14)
    expect(DataCapture::Definition.new({ "study" => { "visit_schedule" => { "entry_grace_days" => 0 } } }).entry_grace_days).to eq(0)
  end

  it "登録日の起点・試験ごとの入力の猶予日数・繰り返しの上限・施設の時刻帯の今日。log・unscheduled・使用終了・ウィンドウのない Visit は出さない" do
    subject = randomized!
    open_event!(ctx, study, subject, "FU")
    record = subject_of(study, subject)
    # spec の Visit を差し替えた定義（入力の猶予 3 日）
    defn = Struct.new(:events, :entry_grace_days) do
      def event(oid) = events.find { _1["oid"] == oid }
      def event_forms(_oid) = [ [ "SURV", false ] ]
      def spec = {} # 割付のない定義（割付の Visit は Randomization::VisitTargets が spec から読む）
    end
    win = { "anchor" => "SYS.ENRLDT", "target_day" => 8, "plus" => 2 }
    events = [ { "oid" => "A", "type" => "scheduled", "window" => win },
               { "oid" => "FU", "type" => "follow_up", "repeating" => true, "max_repeats" => 1, "window" => win.merge("interval_days" => 7) },
               { "oid" => "L", "type" => "log", "window" => win }, { "oid" => "U", "type" => "unscheduled", "window" => win },
               { "oid" => "X", "type" => "scheduled", "window" => win, "retired" => { "protocol_version" => "2.0" } },
               { "oid" => "N", "type" => "scheduled" } ]
    schedule = lambda do |evs, date, rec = record|
      zone = Time.find_zone(site.timezone)
      now = zone.local(date.year, date.month, date.day, 0, 30).utc # 施設の時刻の 0 時 30 分（UTC ではまだ前の日。今の時刻は UTC で渡る）
      read_scope(study) { Subjects::Schedule.new(study_id: study.id, defn: defn.new(evs, 3)).call([ rec ], now:).fetch(rec.id) }
    end
    expect(Time.find_zone(site.timezone).utc_offset).to be_positive # 施設の時刻帯は UTC より進んでいる（日付が UTC と違う時刻を作るため）

    d1 = record.enrolled_on
    list = schedule.call(events, d1 + 7)
    expect(list.map { [ _1.event_oid, _1.repeat_no, _1.opened? ] }).to eq([ [ "A", 1, false ], [ "FU", 1, true ] ]) # FU は上限 1 回で次の回を出さない
    expect(list.first).to have_attributes(anchor: "SYS.ENRLDT", target_on: d1 + 7, start_on: d1 + 7, end_on: d1 + 9, due_on: d1 + 12, status: "open")
    expect(schedule.call(events, d1 + 12).first.status).to eq("awaiting")
    expect(schedule.call(events, d1 + 13).first.status).to eq("overdue") # 許容範囲の終わり + 3 日の後
    # 割り付けていない症例も登録日を起点にする
    screening = subject_of(study, register!(ctx, study, site))
    expect(screening.randomized_on).to be_nil
    expect(schedule.call(events, d1 + 7, screening).find { _1.event_oid == "A" })
      .to have_attributes(target_on: screening.enrolled_on + 7, status: "open")
    more = events.map { _1["oid"] == "FU" ? _1.merge("max_repeats" => 2) : _1 }
    expect(schedule.call(more, d1).select { _1.event_oid == "FU" }.map { [ _1.repeat_no, _1.opened? ] }).to eq([ [ 1, true ], [ 2, false ] ])
  end

  it "割付日を起点に、予定 → もうすぐ → 実施できる → 入力待ち → 期限切れ。フォームがすべて入力完了なら印を出さない", urs: %w[URS-DAT-004] do
    subject = randomized!
    w4 = slot(subject, "W4")
    expect(w4).to have_attributes(status: "planned", instance_id: nil, anchor: "SYS.RANDDT", target_on: today + 28,
                                  start_on: today + 25, end_on: today + 31, due_on: today + 45)
    expect({ 17 => slot(subject, "W4", days: 17).status, 18 => slot(subject, "W4", days: 18).status, 24 => slot(subject, "W4", days: 24).status,
             25 => slot(subject, "W4", days: 25).status, 31 => slot(subject, "W4", days: 31).status, 32 => slot(subject, "W4", days: 32).status,
             45 => slot(subject, "W4", days: 45).status, 46 => slot(subject, "W4", days: 46).status })
      .to eq(17 => "planned", 18 => "soon", 24 => "soon", 25 => "open", 31 => "open", 32 => "awaiting", 45 => "awaiting", 46 => "overdue")

    # SCR は開いていて VS が入力中のまま（許容範囲は Day -28〜-1 で、今日は入力待ち）。割付の Visit はウィンドウがなく予定を出さない
    expect(slot(subject, "SCR")).to have_attributes(status: "awaiting", end_on: today - 1, due_on: today + 13)
    expect(slots(subject).map(&:event_oid)).not_to include("RAND", "EOT", "EOS", "LOG")
    scr = read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: subject.id, event_oid: "SCR") }
    save_form!(ctx, study, scr, "VS", one_row("VS_MAIN", "VSDAT" => v(today.iso8601), "SYSBP" => v("120"), "DIABP" => v("80"),
                                              "PULSE" => v("70")), complete: true)
    expect(slot(subject, "SCR")).to have_attributes(status: "done", instance_id: scr.id)

    ei = open_event!(ctx, study, subject_of(study, subject), "W4")
    expect(slot(subject, "W4", days: 46)).to have_attributes(status: "overdue", instance_id: ei.id) # 開いても入力完了でなければ期限切れ
    save_form!(ctx, study, ei, "VS", one_row("VS_MAIN", "VSDAT" => v(today.iso8601), "SYSBP" => v("120"), "DIABP" => v("80"),
                                             "PULSE" => v("70")), complete: true)
    expect(slot(subject, "W4", days: 46).status).to eq("overdue") # ECOG がまだ
    save_form!(ctx, study, ei, "ECOG", one_row("ECOG_MAIN", "RSDAT" => v(today.iso8601), "ECOG101" => v("0")), complete: true)
    expect(slot(subject, "W4", days: 46).status).to eq("done")
  end

  it "起点の日がなければ予定日未定。日付の項目の起点は一時保存の値でも予定が出て、繰り返しは開いた回の次の 1 回を出す" do
    screening = register!(ctx, study, site)
    expect(slot(screening, "W4")).to have_attributes(status: "undetermined", anchor: "SYS.RANDDT", start_on: nil, due_on: nil)
    expect(with_schedule { _1.anchor_label("SYS.RANDDT") }).to eq("割付日")

    subject = randomized!
    fu = slot(subject, "FU")
    expect(fu).to have_attributes(status: "undetermined", anchor: "DSEOT.DSSTDAT", repeat_no: 1)
    expect(with_schedule { _1.props(fu) }).to include(anchor_label: "治療終了日")

    eot = open_event!(ctx, study, subject, "EOT")
    save_form!(ctx, study, eot, "DSEOT", one_row("DSEOT_MAIN", "DSSTDAT" => v(today.iso8601))) # 一時保存
    expect(slot(subject, "FU")).to have_attributes(status: "planned", target_on: today + 84, start_on: today + 70, end_on: today + 98)
    expect(subject_of(study, subject).status).to eq("randomized") # 一時保存では治療終了にならない
    expect(slot(subject, "W4")&.status).to eq("planned")

    save_form!(ctx, study, eot, "DSEOT", one_row("DSEOT_MAIN", "DSSTDAT" => v(today.iso8601), "DSDECOD" => v("COMPLETED")), complete: true)
    expect(subject_of(study, subject).status).to eq("treatment_ended")
    # 治療終了日の後に許容範囲が始まる、まだ開いていない scheduled の Visit は出さない（follow_up は出す）
    expect(slots(subject).map(&:event_oid)).to contain_exactly("SCR", "FU")

    fu1 = open_event!(ctx, study, subject_of(study, subject), "FU")
    expect(slots(subject).select { _1.event_oid == "FU" }.map { [ _1.repeat_no, _1.opened?, _1.target_on ] })
      .to eq([ [ 1, true, today + 84 ], [ 2, false, today + 168 ] ])
    expect(slot(subject, "FU", 1).instance_id).to eq(fu1.id)
  end

  it "MCP の逸脱一覧の window は、その回の許容範囲を AI の起点の相対日にする（起点の日がなければ返さない）" do
    subject = randomized!
    record = subject_of(study, subject)
    windows = read_scope(study) do
      defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id))
      points = Queries::Points.new(study_id: study.id, defn:)
      expect(Subjects::Schedule.new(study_id: study.id, defn:).window_on(record, "W4", 1)).to eq([ today + 28, today + 25, today + 31 ])
      %w[W4 FU RAND].map { Mcp::Tools::DeviationList.window(defn, _1, 1, record, points) }
    end
    # AI の起点は割付日（Day 1 = 今日）。FU は起点の治療終了日がまだなく、RAND はウィンドウがない
    expect(windows).to eq([ { "dy_min" => 26, "dy_max" => 32 }, nil, nil ])

    # 逸脱の行の回を使う: FU は治療終了日（今日。一時保存の値）を Day 1 に Day 85 ± 14 で 84 日ごと。2 回目は Day 155〜183
    eot = open_event!(ctx, study, subject, "EOT")
    save_form!(ctx, study, eot, "DSEOT", one_row("DSEOT_MAIN", "DSSTDAT" => v(today.iso8601)))
    row = { "subject_no" => record.subject_no, "site_code" => site.site_code, "check_oid" => "EC.SURV.901", "event_oid" => "FU",
            "repeat_no" => "2", "form_oid" => "SURV", "item_oid" => "SSDAT", "row_no" => "1" }
    fu = read_scope(study) do
      defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id))
      points = Queries::Points.new(study_id: study.id, defn:)
      [ Mcp::Tools::DeviationList.item(row, points, defn), Mcp::Tools::DeviationList.item(row.merge("repeat_no" => "1"), points, defn) ]
    end
    expect(fu.map { _1["window"] }).to eq([ { "dy_min" => 155, "dy_max" => 183 }, { "dy_min" => 71, "dy_max" => 99 } ])
  end

  it "終了した症例と同意撤回の症例には予定を出さない" do
    subject = randomized!
    eos = open_event!(ctx, study, subject, "EOS")
    save_form!(ctx, study, eos, "DSEOS", one_row("DSEOS_MAIN", "DSSTDAT" => v(today.iso8601), "DSDECOD" => v("WITHDRAWAL BY SUBJECT"),
                                                 "DSWDDAT" => v(today.iso8601)), complete: true)
    expect(subject_of(study, subject).status).to eq("discontinued")
    expect(slots(subject)).to eq([])
  end

  context "責任医師のロールに data.entry がなく、全施設の付与のロールに data.entry がある試験" do
    let!(:world) do
      uat_study! do |spec|
        spec["roles"].find { _1["code"] == "PI" }["permissions"] -= [ "data.entry" ]
        spec["roles"] << { "code" => "CENTRAL", "name" => { "ja" => "中央の入力担当", "en" => "Central data entry" },
                           "permissions" => %w[study.read data.view data.entry] }
      end
    end

    it "まとめメールは、data.entry がなくても施設の責任医師に送り、全施設の付与の人には data.entry があっても送らない" do
      subject = randomized!
      staff!(study, "CENTRAL") # 全施設の付与で data.entry を持つ人
      ActionMailer::Base.deliveries.clear
      zone = Time.find_zone(site.timezone)
      monday = (zone.now + 46.days).beginning_of_week(:monday) + 1.week + 8.hours + 30.minutes
      expect(with_schedule { _1.call([ subject ], now: monday) }.fetch(subject.id).map(&:status)).to include("overdue")
      expect(Subjects::ScheduleDigest.run!(now: monday)).to eq(3)
      expect(sent_mails.map { _1[:to] }).to contain_exactly(crc.email, pi.email, site_pi_email) # central には送らない
    end
  end

  describe "画面", type: :request do
    before { https! }

    def sign_in(user)
      enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
      cookies[Identity::Settings.session_cookie] = start_session!(user)
    end

    it "症例一覧のセルにいちばん急ぐ回の印を、症例の詳細に Visit ごとの予定を渡す" do
      subject = randomized!
      sign_in(crc)
      get subjects_path(study.id)
      row = inertia.props[:grid]["subjects"].find { _1["id"] == subject.id }
      expect(row["schedule"].keys).to contain_exactly("SCR", "FU")
      expect(row["schedule"]["SCR"]).to include("status" => "awaiting", "start_on" => (today - 28).iso8601, "end_on" => (today - 1).iso8601,
                                                "due_on" => (today + 13).iso8601, "anchor_label" => "割付日", "opened" => true)
      expect(row["schedule"]["FU"]).to include("status" => "undetermined", "anchor" => "DSEOT.DSSTDAT", "anchor_label" => "治療終了日")

      get subject_path(study.id, subject.id)
      events = inertia.props[:events].index_by { _1["oid"] }
      expect(events["W4"]["schedule"]).to eq([ { "event_oid" => "W4", "repeat_no" => 1, "opened" => false, "status" => "planned",
                                                 "anchor" => "SYS.RANDDT", "anchor_label" => "割付日", "target_on" => (today + 28).iso8601,
                                                 "start_on" => (today + 25).iso8601, "end_on" => (today + 31).iso8601,
                                                 "due_on" => (today + 45).iso8601 } ])
      expect(events["RAND"]["schedule"]).to eq([])
    end
  end

  it "施設の時刻で月曜の 8 時台に、期限切れの Visit のある施設のデータ入力の人と責任医師へ件数とリンクだけを送る" do
    subject = randomized!
    other = enrolling_site!(study, dm, "12")
    staff!(study, "CRC", other.site_id) # 期限切れのない施設には送らない
    # テスト症例（UAT のテストデータ）は数えない: 60 日前に割り付けた症例で、W4 は期限切れでも件数に入らない
    input = { "mode" => "append", "subjects" => [ { "subject" => "TEST-001", "site" => "11", "visits" => [],
                                                     "system_values" => { "SYS.ENRLDT" => (today - 61).iso8601,
                                                                          "SYS.RANDDT" => (today - 60).iso8601 } } ] }
    digest = read_scope(study) { DataCapture::TestData.plan(study_id: study.id, input:).digest }
    call!(DataCapture::TestData::Apply, web_ctx(dm), study: study.id, input:, plan_digest: digest, plan_id: nil)
    test_subject = read_scope(study) { Subject.find_by!(study_id: study.id, subject_no: "TEST-001") }
    expect(test_subject).to have_attributes(is_test: true, randomized_on: today - 60)
    expect(slot(test_subject, "W4", days: 46).status).to eq("overdue")
    ActionMailer::Base.deliveries.clear

    zone = Time.find_zone(site.timezone)
    monday = (zone.now + 46.days).beginning_of_week(:monday) + 1.week + 8.hours + 30.minutes
    expect(Subjects::ScheduleDigest.run!(now: monday + 1.hour)).to eq(0) # 8 時台でなければ送らない
    expect(Subjects::ScheduleDigest.run!(now: monday + 1.day)).to eq(0)  # 月曜でなければ送らない
    expect(Subjects::ScheduleDigest.run!(now: monday)).to eq(3)          # 施設 11 の CRC と責任医師 2 人（施設の準備の人と割付をした人）
    mails = sent_mails
    expect(mails.map { _1[:to] }).to contain_exactly(crc.email, pi.email, site_pi_email)
    mail = mails.find { _1[:to] == crc.email }
    expect(mail[:subject]).to eq("[EDC] 入力期限を過ぎた Visit のお知らせ（#{study.oid}）")
    # SCR（VS が入力中）と W4（開いていない）。症例番号・日付は書かない
    expect(mail[:body]).to include("入力期限を過ぎた Visit が 2 件", "許容範囲の終わりから 14 日後", "#{Rails.application.routes.url_helpers.subjects_path(study.id)}?site=#{site.id}")
    expect(mail[:body]).not_to include(subject.subject_no, test_subject.subject_no, today.iso8601)

    # 入力待ち（許容範囲の後で入力期限の前）は数えない: W4 が入力待ちの月曜は、期限切れの SCR の 1 件だけ
    early = (zone.now + 32.days).beginning_of_week(:monday) + 1.week + 8.hours + 30.minutes
    at_early = with_schedule { _1.call([ subject ], now: early) }.fetch(subject.id).to_h { [ _1.event_oid, _1.status ] }
    expect(at_early.values_at("SCR", "W4")).to eq(%w[overdue awaiting])
    ActionMailer::Base.deliveries.clear
    expect(Subjects::ScheduleDigest.run!(now: early)).to eq(3)
    expect(sent_mails.find { _1[:to] == crc.email }[:body]).to include("入力期限を過ぎた Visit が 1 件")

    # 終了した施設には送らない（登録終了 → 終了）
    %w[enrollment_closed closed].each do |to|
      ss = read_scope(study) { StudySite.find_by!(study_id: study.id, id: site.id) }
      call!(Sites::ChangeStatus, web_ctx(dm), study:, study_site: ss, lock_version: ss.lock_version, to:, reason: "架空の施設の終了")
      expect(Subjects::ScheduleDigest.run!(now: monday)).to eq(to == "closed" ? 0 : 3) # 登録終了の施設には送る
    end
  end
end
