# frozen_string_literal: true

require "rails_helper"

# 症例とデータ入力の画面（DS-05 13 章。React・Mantine・Inertia）: 症例一覧・登録・詳細・状態・Visit・フォーム入力（評価・保存・
# 誤りの返し方・値の履歴）・施設の移動の申請と承認・UAT 展開のボタン・無操作の延長・未ログインの Inertia の要求
RSpec.describe "症例とデータ入力の画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site_a) { enrolling_site!(study, dm, "11") }
  let!(:site_b) { enrolling_site!(study, dm, "12") }
  let(:crc) { staff!(study, "CRC", site_a.site_id) }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def find_subject(no) = read_scope(study) { Subject.find_by!(study_id: study.id, subject_no: no) }

  it "症例一覧は施設を限った付与ではその施設の症例だけ。登録すると症例の詳細に移る", urs: %w[URS-DAT-001 URS-DAT-004] do
    register!(web_ctx(staff!(study, "CRC", site_b.site_id)), study, site_b)
    sign_in(crc)
    get study_path(study.id) # 試験の画面から症例一覧へ入れる
    expect(inertia.props[:links].map { _1["url"] }).to include(subjects_path(study.id))
    get subjects_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("Subjects/Index")
    expect(inertia.props[:grid][:total]).to eq(0)
    expect(inertia.props[:register_sites].map { _1[:site_code] }).to eq(%w[11])
    expect(inertia.props[:events].map { _1[:oid] }).to eq(%w[SCR RAND W4 EOT FU EOS LOG])
    expect(inertia.props[:nav].first[:links].find { _1[:key] == "subjects" }).to include(href: subjects_path(study.id))
    expect(inertia.props[:messages]).to be_present

    post subjects_path(study.id), params: { study_site_id: site_a.id }
    created = find_subject("11-001")
    expect(response).to redirect_to(subject_path(study.id, created.id))
    follow_redirect!
    expect(inertia.component).to eq("Subjects/Show")
    expect(inertia.props[:subject]).to include(subject_no: "11-001", status: "screening", transitions: %w[enrolled screen_failed])
    expect(inertia.props[:can]).to eq("entry" => true, "transfer" => false)

    get subject_path(study.id, find_subject("12-001").id)
    expect(response).to have_http_status(:not_found)
  end

  it "症例の詳細から Visit を開き、状態を変える。誤りと終了後の確認は errors で返す", urs: %w[URS-DAT-002 URS-DAT-007] do
    s = register!(web_ctx(crc), study, site_a)
    sign_in(crc)
    post subject_events_path(study.id, s.id), params: { event_oid: "SCR" }
    expect(response).to redirect_to(subject_path(study.id, s.id))
    follow_redirect!
    scr = inertia.props[:events].find { _1[:oid] == "SCR" }
    expect(scr[:instances].first[:forms].map { [ _1[:oid], _1[:status] ] }).to eq(%w[IC DM IE VS ECOG].map { [ _1, "missing" ] })

    post subject_status_path(study.id, s.id), params: { lock_version: s.lock_version, to: "screen_failed", reason: "" }
    follow_redirect!
    expect(inertia.props[:errors][:base]).to be_present

    day = Time.current.in_time_zone(site_a.timezone).to_date.iso8601
    post subject_status_path(study.id, s.id), params: { lock_version: s.lock_version, to: "screen_failed", date: day, reason: "不適格" }
    follow_redirect!
    expect(inertia.props[:subject]).to include(status: "screen_failed", ended_on: day)

    post subject_events_path(study.id, s.id), params: { event_oid: "W4" }
    follow_redirect!
    expect(inertia.props[:errors]).to include(confirm_after_end: "true")
    post subject_events_path(study.id, s.id), params: { event_oid: "W4", confirm_after_end: true }
    follow_redirect!
    expect(inertia.props[:events].find { _1[:oid] == "W4" }[:instances].first).to include(after_end_confirmed: true)
  end

  it "症例の詳細に同意取得日（CRF の値。入力中と分かる）と、治療終了・完了と中止を変えるフォームを出し、完了・中止は状態の選択肢に出さない",
     urs: %w[URS-DAT-007] do
    s = register!(web_ctx(crc), study, site_a)
    sign_in(crc)
    get subject_path(study.id, s.id)
    expect(inertia.props[:dates]).to eq("consent" => { "ref" => "IC.DSSTDAT", "form" => "同意取得（IC）", "value" => nil, "complete" => false },
                                        "treatment_form" => "治療終了（DSEOT）", "observation_form" => "観察終了（DSEOS）")
    expect(inertia.props[:subject]).to include(treatment_ended_on: nil, transitions: %w[enrolled screen_failed])

    day = Time.current.in_time_zone(site_a.timezone).to_date.iso8601
    scr = open_event!(web_ctx(crc), study, s, "SCR")
    save_form!(web_ctx(crc), study, scr, "IC", { "IC_MAIN" => [ { "row_no" => 1, "values" => { "DSSTDAT" => v(day) } } ] })
    get subject_path(study.id, s.id)
    expect(inertia.props[:dates]["consent"]).to include("value" => day, "complete" => false)
    save_form!(web_ctx(crc), study, scr, "IC", { "IC_MAIN" => [ { "row_no" => 1, "values" => { "DSSTDAT" => v(day) } } ] }, complete: true)
    s = find_subject(s.subject_no)
    call!(Subjects::ChangeStatus, web_ctx(crc), study:, subject: s, lock_version: s.lock_version, to: "enrolled", date: day, reason: "適格")
    get subject_path(study.id, s.id)
    expect(inertia.props[:dates]["consent"]).to include("value" => day, "complete" => true)
    expect(inertia.props[:subject][:transitions]).to eq([])

    # 入力完了のフォームの修正は「入力完了」で送り、入力完了のまま保存したと知らせる（2026-12-15 のユーザーの決定）
    path = form_entry_path(study.id, s.id, scr.id, "IC")
    get path
    earlier = (Date.parse(day) - 1).iso8601
    post path, params: { lock_version: inertia.props[:form_instance][:lock_version], complete: true,
                         rows: { "IC_MAIN" => [ { row_no: 1, values: { "DSSTDAT" => { value: earlier, reason: "原資料の確認" } } } ] } }, as: :json
    expect(flash[:notice]).to eq("修正を保存しました（入力完了のまま）。")
    follow_redirect!
    expect(inertia.props[:form_instance][:entry_status]).to eq("complete")
  end

  it "フォームのない Visit に「閉じて戻す」を出し、DELETE で開く前に戻す（理由なし）。断られたら errors で返す", urs: %w[URS-DAT-002] do
    s = register!(web_ctx(crc), study, site_a)
    scr = open_event!(web_ctx(crc), study, s, "SCR")
    fu1 = open_event!(web_ctx(crc), study, s, "FU")
    fu2 = open_event!(web_ctx(crc), study, s, "FU")
    save_form!(web_ctx(crc), study, scr, "IC", one_row("IC_MAIN", "DSSTDAT" => v(Time.current.in_time_zone(site_a.timezone).to_date.iso8601)))
    sign_in(crc)
    get subject_path(study.id, s.id)
    closable = ->(oid) { inertia.props[:events].find { _1[:oid] == oid }[:instances].map { [ _1[:repeat_no], _1[:can_close] ] } }
    expect(closable.("SCR")).to eq([ [ 1, false ] ])               # フォームがある
    expect(closable.("LOG")).to eq([ [ 1, false ] ])               # 登録で自動で開く
    expect(closable.("FU")).to eq([ [ 1, false ], [ 2, true ] ])   # 最後の回だけ

    delete subject_event_path(study.id, s.id, fu1.id)
    expect(response).to redirect_to(subject_path(study.id, s.id))
    follow_redirect!
    expect(inertia.props[:errors][:base]).to eq(I18n.t("subjects.errors.close_not_last", n: 2))

    delete subject_event_path(study.id, s.id, fu2.id)
    expect(flash[:notice]).to eq("「追跡調査（第 2 回）」を閉じて、開く前に戻しました。")
    follow_redirect!
    expect(closable.("FU")).to eq([ [ 1, true ] ])
    delete subject_event_path(study.id, s.id, 0)
    expect(response).to have_http_status(:not_found)

    sign_in(staff!(study, "MONITOR", site_a.site_id))
    get subject_path(study.id, s.id)
    expect(inertia.props[:can][:entry]).to be(false)
    delete subject_event_path(study.id, s.id, fu1.id)
    follow_redirect!
    expect(inertia.props[:errors][:base]).to be_present
    expect(closable.("FU")).to eq([ [ 1, true ] ])
  end

  it "フォーム入力: 定義の版で描画し、入力中の表示条件はサーバで評価し、保存・誤り・値の履歴を返す", urs: %w[URS-DAT-002 URS-DAT-003 URS-AUD-001] do
    s = register!(web_ctx(crc), study, site_a)
    scr = open_event!(web_ctx(crc), study, s, "SCR")
    path = form_entry_path(study.id, s.id, scr.id, "IE")
    sign_in(crc)
    get path
    expect(inertia.component).to eq("Forms/Entry")
    # 同じ Visit の次のフォーム（spec の順。SCR は IC・DM・IE・VS・ECOG）。最後のフォームでは出さない（2026-12-13 のユーザーの選択）
    expect(inertia.props[:next_form]).to eq("oid" => "VS", "name" => "バイタルサイン", "href" => form_entry_path(study.id, s.id, scr.id, "VS"))
    get form_entry_path(study.id, s.id, scr.id, "ECOG")
    expect(inertia.props[:next_form]).to be_nil
    get path
    expect(inertia.props[:form][:groups].map { [ _1[:oid], _1[:repeating] ] }).to eq([ [ "IE_MAIN", false ], [ "IE_UNMET", true ] ])
    expect(inertia.props[:form][:groups].first[:items].first).to include(oid: "IEYN", data_type: "single_choice", control: "radio", required: true)
    expect(inertia.props).to include(form_instance: nil, can_edit: true)

    post evaluate_form_entry_path(study.id, s.id, scr.id, "IE"),
         params: { rows: { "IE_MAIN" => [ { row_no: 1, values: { "IEYN" => { value: "Y" } } } ], "IE_UNMET" => [ { key: "n1", values: {} } ] } },
         as: :json
    expect(response.parsed_body["hidden"]).to eq(%w[IE_UNMET.n1.IETESTCD])

    post path, params: { lock_version: nil, rows: { "IE_MAIN" => [ { row_no: 1, values: { "IEYN" => { value: "N" } } } ],
                                                    "IE_UNMET" => [ { key: "n1", values: { "IETESTCD" => { value: "IN02" } } } ] } }, as: :json
    expect(response).to redirect_to(path)
    follow_redirect!
    expect(inertia.props[:rows]["IE_UNMET"].first[:values]["IETESTCD"]).to include(value: "IN02", state: "value")
    # 一度も入力完了にしていないフォームの行は、保存済みの値を変えても理由が要らない（DS-05 決定 13）
    expect(inertia.props[:rows]["IE_MAIN"].first).to include(reason_required: false)
    lock = inertia.props[:form_instance][:lock_version]

    post path, params: { lock_version: lock, rows: { "IE_MAIN" => [ { row_no: 1, values: { "IEYN" => { value: "Y" } } } ] } }, as: :json
    follow_redirect!
    expect(inertia.props[:errors].keys).to contain_exactly("IE_UNMET.1.IETESTCD", "form")

    post path, params: { lock_version: lock - 1, rows: { "IE_MAIN" => [ { row_no: 1, values: { "IEYN" => { value: "Y", reason: "再確認" } } } ] } },
               as: :json
    follow_redirect!
    expect(inertia.props[:errors]).to include(stale: "true")

    get form_entry_history_path(study.id, s.id, scr.id, "IE"), params: { group: "IE_MAIN", row: 1, item: "IEYN" }
    expect(response.parsed_body["events"].map { [ _1["action"], _1["new_value"]["value"] ] }).to eq([ [ "item_data.create", "N" ] ])

    sign_in(staff!(study, "CRC", site_b.site_id))
    get path
    expect(response).to have_http_status(:not_found)
    sign_in(staff!(study, "MONITOR"))
    get path
    expect(inertia.props[:can_edit]).to be(false)
  end

  it "log の Visit のフォームは行ごとに保存・入力完了・取り消し（DS-05 決定 12）。症例の詳細に行の数を出す", urs: %w[URS-DAT-002] do
    s = register!(web_ctx(crc), study, site_a)
    log = log_event(study, s)
    path = form_entry_path(study.id, s.id, log.id, "AE")
    sign_in(crc)
    get path
    expect(inertia.props[:row_level]).to be(true)
    ae = { "AETERM" => { value: "頭痛" }, "AESTDAT" => { value: "2026-11-20" }, "AEONGO" => { value: "Y" }, "AETOXGR" => { value: "1" },
           "AESER" => { value: "N" }, "AEREL" => { value: "RELATED" } }
    post path, params: { lock_version: nil, rows: { "AE_MAIN" => [ { key: "n1", values: ae } ] }, row: { group: "AE_MAIN", key: "n1" } }, as: :json
    expect(response).to redirect_to(path)
    expect(flash[:notice]).to eq("行 1 を一時保存しました。")
    follow_redirect!
    expect(inertia.props[:rows]["AE_MAIN"].first).to include(row_no: 1, entry_status: "in_progress", completed_at: nil)
    lock = inertia.props[:form_instance][:lock_version]

    post path, params: { lock_version: lock, rows: {}, complete: true, row: { group: "AE_MAIN", row_no: 1 } }, as: :json
    expect(flash[:notice]).to eq("行 1 を入力完了にしました。")
    follow_redirect!
    expect(inertia.props[:rows]["AE_MAIN"].first).to include(entry_status: "complete", completed_by: crc.name_ja, reason_required: true)
    expect(inertia.props[:form_instance][:entry_status]).to eq("complete")
    # 入力完了の行の修正は「入力完了」で送り、入力完了のまま保存したと知らせる（2026-12-15 のユーザーの決定）
    post path, params: { lock_version: lock + 1, rows: { "AE_MAIN" => [ { row_no: 1, values: { "AETERM" => { value: "片頭痛", reason: "転記の誤り" } } } ] },
                         complete: true, row: { group: "AE_MAIN", row_no: 1 } }, as: :json
    expect(flash[:notice]).to eq("行 1 の修正を保存しました（入力完了のまま）。")
    follow_redirect!
    expect(inertia.props[:rows]["AE_MAIN"].first).to include(entry_status: "complete")

    get subject_path(study.id, s.id)
    forms = inertia.props[:events].find { _1[:oid] == "LOG" }[:instances].first[:forms]
    expect(forms.to_h { [ _1[:oid], _1[:row_counts] ] }).to eq("AE" => { "complete" => 1, "in_progress" => 0 }, "CM" => { "complete" => 0, "in_progress" => 0 })

    post reopen_form_entry_path(study.id, s.id, log.id, "AE"),
         params: { lock_version: lock + 2, reason: "SDV で誤りを確認", row: { group: "AE_MAIN", row_no: 1 } }, as: :json
    expect(flash[:notice]).to eq("行 1 の入力完了を取り消し、入力中に戻しました。")
    post reopen_form_entry_path(study.id, s.id, log.id, "AE"), params: { lock_version: lock + 3, reason: "SDV で誤りを確認" }, as: :json
    follow_redirect!
    expect(inertia.props[:errors]).to include(form: I18n.t("data_capture.errors.row_mode"))
    get form_entry_path(study.id, s.id, open_event!(web_ctx(crc), study, s, "SCR").id, "VS")
    expect(inertia.props[:row_level]).to be(false)
  end

  it "施設の移動は症例の詳細で確かめて、DM が 1 人ですぐに行う（申請・承認なし）", urs: %w[URS-DAT-001 URS-DAT-009] do
    s = register!(web_ctx(crc), study, site_a)
    sign_in(dm)
    get subject_path(study.id, s.id)
    expect(inertia.props[:can][:transfer]).to be(true)
    expect(inertia.props[:transfer][:from]).to include(id: site_a.id, site_code: "11")
    expect(inertia.props[:transfer][:targets].map { _1[:site_code] }).to eq(%w[12])
    post subject_transfer_path(study.id, s.id), params: { from_study_site_id: site_a.id, to_study_site_id: site_b.id, reason: "転居のため施設を移る" }
    expect(response).to redirect_to(subject_path(study.id, s.id))
    expect(flash[:notice]).to eq("症例 11-001 の施設を 12 に移しました。")
    expect(find_subject("11-001")).to have_attributes(study_site_id: site_b.id, registered_study_site_id: site_a.id)
    follow_redirect!
    expect(inertia.props[:transfer][:from]).to include(site_code: "12")

    post subject_transfer_path(study.id, s.id), params: { from_study_site_id: site_a.id, to_study_site_id: site_b.id, reason: "もう一度移す" }
    expect(flash[:notice]).to be_nil # 確かめた後に施設が変わっていれば移さない
  end

  it "下書きの版の画面から UAT に展開する（release.request）", urs: %w[URS-REL-003] do
    sign_in(dm)
    get study_version_path(study.id, world[2].label)
    expect(inertia.props[:deploy]).to include(url: deploy_uat_study_version_path(study.id, world[2].label))
    post deploy_uat_study_version_path(study.id, world[2].label), params: { note: "短い" }
    follow_redirect!
    expect(inertia.flash[:alert]).to eq(I18n.t("release.errors.note", min: 5, max: 1000))
    post deploy_uat_study_version_path(study.id, world[2].label), params: { note: "画面から再展開する" }
    uat = read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").order(:seq).last }
    expect(uat.seq).to eq(2)
    expect(response).to redirect_to(study_version_path(study.id, uat.label))
  end

  it "無操作の時間切れの延長は 204、未ログインの Inertia の要求は 409 とログインの画面の場所", urs: %w[URS-DAT-005] do
    get subjects_path(study.id), headers: { "X-Inertia" => "true" }
    expect(response).to have_http_status(:conflict)
    expect(response.headers["X-Inertia-Location"]).to include(login_path)

    sign_in(crc)
    post session_extend_path
    expect(response).to have_http_status(:no_content)
  end
end
