# frozen_string_literal: true

require "rails_helper"

# クエリの画面（DS-07 11 章）: 手動クエリの発行・回答・再質問・クローズ・取り消し、システムクエリの「データは正しい」と逸脱、
# 文面の警告、一覧（施設の範囲・絞り込み・CSV）、フォームの項目の印、ホームの件数
RSpec.describe "クエリの画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm_staff) { staff!(study, "DM") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def vs(values) = { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }

  # CRC が症例を登録し、SCR の VS に値を保存する。[症例, Visit, フォームの記録, フォームの画面の URL]
  def visit_with_vs!(values, complete: false, ss: site, user: crc)
    ctx = web_ctx(user)
    subject = register!(ctx, study, ss)
    ei = open_event!(ctx, study, subject, "SCR")
    save_form!(ctx, study, ei, "VS", vs(values), complete:)
    [ subject, ei, form_instance(study, ei, "VS"), form_entry_path(study.id, subject.id, ei.id, "VS") ]
  end

  def query(id) = read_scope(study) { Query.find_by!(study_id: study.id, id:) }
  def last_query = read_scope(study) { Query.where(study_id: study.id).order(:id).last }

  def raise_query(fi, path, text:, item: "SYSBP", confirm: nil)
    post queries_path(study.id), params: { form_instance_id: fi.id, group: "VS_MAIN", row: 1, item:, text:, confirm_warnings: confirm,
                                           return_to: path }.compact
  end

  def respond(q, kind, body, return_to: queries_path(study.id)) = post(respond_query_path(study.id, q.id), params: { kind:, body:, return_to: })

  def threads(id)
    get query_threads_path(study.id, id:), headers: { "Accept" => "application/json" }
    response.parsed_body["threads"]
  end

  it "DM が項目に出したクエリに施設が回答し、DM が再質問・クローズする。手動クエリは値を直しても閉じない",
     urs: %w[URS-QRY-001 URS-QRY-002] do
    _subject, _ei, fi, path = visit_with_vs!({ "VSDAT" => v("2026-12-01"), "SYSBP" => v("120") })

    sign_in(dm_staff)
    raise_query(fi, path, text: "収縮期血圧の単位をご確認ください。")
    q = last_query
    expect(response).to redirect_to(path) # 送った画面へ戻す
    expect(flash[:notice]).to eq(I18n.t("queries.raised", label: "Q-#{q.id}", locale: :ja))
    expect(q).to have_attributes(origin: "dm", status: "open", channel: "web", raised_by: dm_staff.id, item_oid: "SYSBP",
                                 text: { "ja" => "収縮期血圧の単位をご確認ください。" })
    expect(q.number).to match(/\Aqry_[0-9A-Z]{26}\z/)

    sign_in(crc)
    get path
    expect(inertia.props[:queries]).to include("can_raise" => false, "form_instance_id" => fi.id)
    expect(inertia.props[:queries]["markers"]).to eq("VS_MAIN.1.SYSBP" => { "open" => 1, "answered" => 0, "closed" => 0 })
    expect(inertia.props[:queries]["open_query_cell"]).to be_nil
    # 一覧の「フォームを開く」で来たら、そのクエリの項目を渡す（画面はその行を開いて動かす。DS-05 13 章）。このフォームのクエリでなければ渡さない
    get "#{path}?query=#{q.id}"
    expect(inertia.props[:queries]).to include("open_query" => q.id, "open_query_cell" => "VS_MAIN.1.SYSBP")
    get "#{path}?query=#{q.id + 1000}"
    expect(inertia.props[:queries]).to include("open_query" => q.id + 1000, "open_query_cell" => nil)
    _other, _other_ei, _other_fi, other_path = visit_with_vs!({ "VSDAT" => v("2026-12-02") }) # ほかの症例のフォーム
    get "#{other_path}?query=#{q.id}"
    expect(inertia.props[:queries]).to include("open_query" => q.id, "open_query_cell" => nil)
    # 値を直しても手動クエリは閉じず、回答を促す（決定 2）
    post path, params: { lock_version: fi.lock_version, rows: vs("SYSBP" => v("125", reason: "転記の誤り")) }
    expect(flash[:notice]).to include(I18n.t("queries.answer_reminder", n: 1, locale: :ja))
    expect(query(q.id).status).to eq("open")

    respond(q, "answer", "原資料を確認し、値を直しました。", return_to: path)
    expect(response).to redirect_to(path)
    expect(query(q.id)).to have_attributes(status: "answered", answer_count: 1)
    respond(q, "requery", "もう一度ご確認ください。")
    expect(flash[:alert]).to eq(I18n.t("errors.codes.PERMISSION_DENIED", locale: :ja)) # 施設は再質問できない

    sign_in(dm_staff)
    thread = threads(q.id).first
    expect(thread).to include("label" => "Q-#{q.id}", "mcp_id" => q.number, "status" => "answered", "origin_label" => "DM",
                              "actions" => %w[requery resolve cancel], "value" => { "state" => "value", "text" => "125 mmHg" })
    expect(thread["messages"].map { [ _1["kind"], _1["body"] ] })
      .to eq([ [ "raise", "収縮期血圧の単位をご確認ください。" ], [ "answer", "原資料を確認し、値を直しました。" ] ])
    respond(q, "requery", "転記元の記録の日付もご確認ください。")
    expect(query(q.id)).to have_attributes(status: "open", reopen_count: 1)

    sign_in(crc)
    respond(q, "answer", "日付も確認しました。")
    sign_in(dm_staff)
    respond(q, "resolve", "確認しました。")
    expect(query(q.id)).to have_attributes(status: "closed", close_kind: "resolved", closed_by: dm_staff.id)
    respond(q, "requery", "閉じた後の再質問")
    expect(flash[:alert]).to eq(I18n.t("queries.errors.closed", locale: :ja)) # 閉じたクエリにはもう書けない
    actions = audit_events(study.id).select { _1.target_type == "query" && _1.target_id == q.id }.map(&:action)
    expect(actions).to eq(%w[query.raise query.answer query.requery query.answer query.close])
  end

  it "モニターが出すと発行元は monitor。相対日・盲検語の警告は確かめてから出し、警告の種類を監査証跡に残す",
     urs: %w[URS-QRY-002 URS-QRY-007] do
    _subject, _ei, fi, path = visit_with_vs!({ "VSDAT" => v("2026-12-01"), "SYSBP" => v("120") })
    monitor = staff!(study, "MONITOR")
    sign_in(monitor)

    post query_check_text_path(study.id), params: { text: "Day 8 の値は XY-123 群として妥当ですか。" }, as: :json
    expect(response.parsed_body["warnings"].map { _1["code"] }).to eq(%w[day_in_text blinded_term]) # 群名は spec の arms から
    raise_query(fi, path, text: "Day 8 の値をご確認ください。")
    expect(flash[:alert]).to eq(I18n.t("queries.errors.confirm_warnings", locale: :ja))
    expect(last_query).to be_nil

    raise_query(fi, path, text: "Day 8 の値をご確認ください。", confirm: true)
    q = last_query
    expect(q).to have_attributes(origin: "monitor", status: "open")
    record = audit_events(study.id).find { _1.action == "query.confirm_warnings" }
    expect(record).to have_attributes(target_id: q.id, target_ref: q.number)
    expect(record.new_value).to eq("warnings" => %w[day_in_text])

    # 取り消し（手動クエリ）
    respond(q, "cancel", "誤って出しました。")
    expect(query(q.id)).to have_attributes(status: "cancelled", close_kind: "cancelled")
  end

  it "戻り先はこの試験の画面だけ。保存していない行・定義にない項目には出せない" do
    _subject, _ei, fi, path = visit_with_vs!({ "VSDAT" => v("2026-12-01"), "SYSBP" => v("120") })
    sign_in(dm_staff)
    bad = [ "//evil.example/studies/#{study.id}/", "https://evil.example/", "/studies/#{study.id + 1}/queries",
            "/studies/#{study.id}/x#{92.chr}y", "/studies/#{study.id}/x#{13.chr}y" ] # 92: バックスラッシュ、13: CR
    bad.each do |to|
      raise_query(fi, to, text: "戻り先の確かめ")
      expect(response).to redirect_to(queries_path(study.id))
    end
    expect(read_scope(study) { Query.where(study_id: study.id).count }).to eq(5)

    post queries_path(study.id), params: { form_instance_id: fi.id, group: "VS_MAIN", row: 2, item: "SYSBP", text: "2 行目", return_to: path }
    expect(flash[:alert]).to eq(I18n.t("queries.errors.target_not_found", locale: :ja))
    raise_query(fi, path, text: "定義にない項目", item: "NOSUCH")
    expect(flash[:alert]).to eq(I18n.t("queries.errors.target_not_found", locale: :ja))
    expect(read_scope(study) { Query.where(study_id: study.id).count }).to eq(5)
  end

  describe "システムクエリ" do
    let!(:world) do
      uat_study! { |spec| spec["edit_checks"].find { _1["oid"] == "EC.VS.001" }["deviation"] = true }
    end

    it "取り消せず、fail の間は「データは正しい」で閉じて逸脱を記録する。同じ値では出し直さず、値が変われば出し直す",
       urs: %w[URS-EC-004 URS-QRY-001] do
      subject, ei, fi, = visit_with_vs!({ "VSDAT" => v("2026-12-01"), "SYSBP" => v("230") }, complete: true)
      q = last_query
      expect(q).to have_attributes(origin: "system", status: "open", check_oid: "EC.VS.001")

      sign_in(dm_staff)
      thread = threads(q.id).first
      expect(thread).to include("actions" => %w[data_correct], "deviation" => true, "outcome" => "fail", "check" => "EC.VS.001")
      respond(q, "cancel", "取り消したい")
      expect(flash[:alert]).to eq(I18n.t("queries.errors.system_cancel", locale: :ja))
      respond(q, "data_correct", "原資料で 230 mmHg を確認した。")
      expect(query(q.id)).to have_attributes(status: "closed", close_kind: "data_correct")
      deviations = read_scope(study) { sql_value("SELECT count(*) FROM deviations WHERE study_id = $1 AND query_id = $2", study.id, q.id).to_i }
      expect(deviations).to eq(1)

      # 毎晩の全例バッチで同じ値を評価し直しても出し直さない（抑止の指紋。DS-06 決定 2）
      run_id = Checks::Batch.request!(kind: "nightly", study_id: study.id)
      Checks::Batch.perform(study_id: study.id, run_id:)
      expect(last_query.id).to eq(q.id)
      # 値が変われば新しいシステムクエリ
      save_form!(web_ctx(crc), study, ei, "VS", vs("SYSBP" => v("240", reason: "再測定")))
      expect(last_query).to have_attributes(origin: "system", status: "open", subject_id: subject.id, form_instance_id: fi.id)
      expect(last_query.id).not_to eq(q.id)
    end
  end

  it "一覧は施設を限った付与ではその施設のクエリだけ。発行者側の初めの絞り込みは確認待ち。CSV とホームの件数",
     urs: %w[URS-QRY-006] do
    site12 = enrolling_site!(study, dm, "12")
    _s1, _e1, fi11, path11 = visit_with_vs!({ "VSDAT" => v("2026-12-01"), "SYSBP" => v("120") })
    crc12 = staff!(study, "CRC", site12.site_id)
    _s2, _e2, fi12, path12 = visit_with_vs!({ "VSDAT" => v("2026-12-02"), "SYSBP" => v("121") }, ss: site12, user: crc12)
    sign_in(dm_staff)
    raise_query(fi11, path11, text: "施設 11 への質問です。")
    q11 = last_query
    raise_query(fi12, path12, text: "施設 12 への質問です。")
    q12 = last_query

    get queries_path(study.id)
    expect(inertia.component).to eq("Queries/Index")
    expect(inertia.props[:filters]).to include("status" => "answered")
    expect(inertia.props[:list]["total"]).to eq(0)
    get queries_path(study.id, status: "open,answered", site: "12")
    expect(inertia.props[:list]["rows"].map { _1["id"] }).to eq([ q12.id ])
    expect(inertia.props[:list]["rows"].first).to include("label" => "Q-#{q12.id}", "subject_no" => "12-001", "status_label" => "未回答",
                                                          "item" => "収縮期血圧")
    get queries_path(study.id, status: "open", format: :csv)
    csv = response.body.delete_prefix("\u{FEFF}").split("\r\n")
    expect(csv.first).to start_with("番号,MCP の ID,症例番号,施設")
    expect(csv.size).to eq(3)

    sign_in(crc)
    get queries_path(study.id)
    expect(inertia.props[:filters]).to include("status" => "open")
    expect(inertia.props[:list]["rows"].map { _1["id"] }).to eq([ q11.id ])
    expect(threads(q12.id)).to eq([]) # ほかの施設のクエリは見えない
    respond(q12, "answer", "ほかの施設のクエリへの回答")
    expect(response).to have_http_status(:not_found) # ないものとして扱う
    expect(query(q12.id).status).to eq("open")
    expect(inertia.props[:nav].flat_map { _1["links"] }.map { _1["key"] }).to include("queries") if inertia.props[:nav]
    get root_path
    row = inertia.props[:studies].find { _1["id"] == study.id }
    expect(row["queries"]).to eq([ { "status" => "open", "count" => 1, "label" => "未回答 1",
                                     "url" => queries_path(study.id, status: "open") } ])
  end

  it "施設の朝 8 時に、未回答のクエリのある施設の担当者（施設に限った付与の query.answer）へ件数とリンクだけを送る" do
    _subject, _ei, fi, path = visit_with_vs!({ "VSDAT" => v("2026-12-01"), "SYSBP" => v("120") })
    sign_in(dm_staff)
    raise_query(fi, path, text: "症例 11-001 の収縮期血圧 120 をご確認ください。")
    all_sites = builder!(study, permissions: %w[study.read query.read query.answer], code: "QA_ALL")
    expect(Access::Policy.allowed?(web_ctx(all_sites), "query.answer", study: study.id, site: site.site_id)).to be(true)
    ActionMailer::Base.deliveries.clear

    nine = Time.find_zone("Asia/Tokyo").now.change(hour: 9)
    expect(Queries::DailyDigest.run!(now: nine)).to eq(0) # 施設の 8 時台でなければ送らない
    eight = nine.change(hour: 8, min: 30)
    expect(Queries::DailyDigest.run!(now: eight)).to eq(2) # 施設 11 の CRC と責任医師（全施設の付与の人には送らない）
    mails = sent_mails
    expect(mails.map { _1[:to] }).to contain_exactly(crc.email, read_scope(study) { pi_email(site) })
    mail = mails.find { _1[:to] == crc.email }
    expect(mail[:subject]).to eq("[EDC] 未回答のクエリのお知らせ（#{study.oid}）")
    expect(mail[:body]).to include("未回答のクエリが 1 件", "#{queries_path(study.id)}?site=11&status=open")
    expect(mail[:body]).not_to include("11-001", "収縮期血圧", "120") # 臨床データ・症例番号・文面は書かない
  end

  def pi_email(ss)
    sql = "SELECT u.email FROM access_effective_permissions p JOIN users u ON u.id = p.user_id "           "WHERE p.study_id = $1 AND p.site_id = $2 AND p.role_code = 'PI' LIMIT 1"
    sql_value(sql, study.id, ss.site_id)
  end
end
