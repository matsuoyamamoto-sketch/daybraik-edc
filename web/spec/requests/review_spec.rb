# frozen_string_literal: true

require "rails_helper"

# 電子署名・SDV・フリーズとロックの画面（DS-10。ユーザーの決定 2026-12-09）: 症例の詳細の署名のカードと署名（JSON・no-store）、
# 署名の一覧（まとめての署名）、フォームの画面の SDV の印と記録、フリーズ・ロックのメニューと一覧・承認、サイドバー、ホームの件数
RSpec.describe "電子署名・SDV・フリーズとロックの画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:mon) { staff!(study, "MONITOR", site.site_id) }
  let(:dm_staff) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }
  let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  def scr(subject) = read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: subject.id, event_oid: "SCR") }

  it "責任医師は症例のカードから署名し、一覧からまとめて署名する（JSON・no-store）", urs: %w[URS-ESG-001 URS-ESG-003] do
    s2 = ready_subject!(study, site, crc, rand_event: false).first
    s3 = ready_subject!(study, site, crc, rand_event: false).first
    sign_in(pi)
    get subject_path(study.id, s1.id)
    card = inertia.props[:review][:signature]
    expect(card).to include(status: "unsigned", can_sign: true, signer_name: pi.display_name, target_type: "subject")
    expect(nav_keys).to include("signatures")
    expect(nav_keys).not_to include("sdv", "locks")
    expect(inertia.props[:nav].first[:links].first[:key]).to eq("study") # サイドバーの試験の画面は一番上（ユーザーの指示 2026-12-09）

    post signatures_path(study.id), params: { target_type: "subject", target_ids: [ s1.id ], login: pi.login, password: "Wrong-Pass-123" }, as: :json
    expect(response.parsed_body).to include("ok" => false, "code" => "REAUTH_REQUIRED", "locked" => false, "first_reauth" => true)
    post signatures_path(study.id), params: { target_type: "subject", target_ids: [ s1.id ], login: pi.login, password: EdcFactory::PASSWORD }, as: :json
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.parsed_body).to include("ok" => true, "count" => 1)

    get signatures_path(study.id)
    expect(inertia.component).to eq("Signatures/Index")
    expect(inertia.props[:reauth]).to eq("first" => false)
    expect(inertia.props[:list][:rows].map { _1[:subject_no] }).to eq([ s2, s3 ].map(&:subject_no))
    post signatures_path(study.id), params: { target_type: "subject", target_ids: [ s2.id, s3.id ], password: EdcFactory::PASSWORD }, as: :json
    expect(response.parsed_body).to include("ok" => true, "count" => 2)
    post signatures_path(study.id), params: { target_type: "subject", target_ids: [ s2.id ], password: EdcFactory::PASSWORD }, as: :json
    expect(response.parsed_body).to include("ok" => false, "message" => I18n.t("signatures.errors.ALREADY_SIGNED", locale: :ja))

    get signatures_path(study.id, status: "signed")
    expect(inertia.props[:list][:total]).to eq(3)
    get subjects_path(study.id)
    expect(inertia.props[:grid][:subjects].map { _1[:signature] }.uniq).to eq([ "signed" ])
  end

  it "署名の権限がなければ一覧は 403、署名の JSON も 403", urs: %w[URS-ESG-004] do
    sign_in(crc)
    get signatures_path(study.id)
    expect(response).to have_http_status(:forbidden)
    post signatures_path(study.id), params: { target_type: "subject", target_ids: [ s1.id ], password: EdcFactory::PASSWORD }, as: :json
    expect(response).to have_http_status(:forbidden)
    get subject_path(study.id, s1.id)
    expect(inertia.props[:review][:signature]).to include(permitted: false, can_sign: false)
  end

  it "モニターはフォームの画面で項目の印を見て SDV を記録し、SDV の一覧で修正を追う", urs: %w[URS-DAT-004] do
    sign_in(mon)
    path = form_entry_path(study.id, s1.id, scr(s1).id, "IE")
    get path
    sdv = inertia.props[:review][:sdv]
    expect(sdv[:marks].keys).to eq([ "IE_MAIN.1.IEYN" ])
    expect(sdv).to include(required: 1, done: 0, can_record: true)
    expect(nav_keys).to include("sdv")

    post sdv_records_path(study.id), params: { form_instance_id: sdv[:form_instance_id], scope: "form", back: path }
    expect(response).to redirect_to(path)
    follow_redirect!
    expect(flash[:notice]).to eq(I18n.t("sdv.done", n: 1, locale: :ja))
    expect(inertia.props[:review][:sdv]).to include(done: 1)

    get sdv_records_path(study.id)
    expect(inertia.component).to eq("Sdv/Index")
    expect(inertia.props[:list][:rows].map { _1[:form_label] }).not_to include(a_string_including("適格性確認"))

    post sdv_records_path(study.id), params: { form_instance_id: sdv[:form_instance_id], scope: "form", back: "https://evil.example/x" }
    expect(response).to redirect_to(sdv_records_path(study.id)) # 外への戻り先は使わない
  end

  it "SDV の一覧から開いたフォームでは、記録に成功したら同じ絞り込みの一覧へ戻り、失敗したらフォームに留まる（ユーザーの決定 2026-12-09）",
     urs: %w[URS-DAT-004] do
    sign_in(mon)
    list = sdv_records_path(study.id, status: "todo")
    form = form_entry_path(study.id, s1.id, scr(s1).id, "IE")
    get list
    row = inertia.props[:list][:rows].find { _1[:subject_no] == s1.subject_no && _1[:form_label].include?("適格性確認") }
    expect(row[:href]).to eq("#{form}?#{{ return_to: list }.to_query}")

    get row[:href]
    sdv = inertia.props[:review][:sdv]
    expect(sdv[:return_to]).to eq(list)
    post sdv_records_path(study.id), params: { form_instance_id: sdv[:form_instance_id], scope: "form", back: row[:href], return_to: list }
    expect(response).to redirect_to(list)
    follow_redirect!
    expect(inertia.component).to eq("Sdv/Index")
    expect(flash[:notice]).to eq(I18n.t("sdv.done", n: 1, locale: :ja))
    expect(inertia.props[:filters]).to eq("status" => "todo")
    expect(inertia.props[:list][:rows].map { [ _1[:subject_no], _1[:form_label] ] }).not_to include([ s1.subject_no, a_string_including("適格性確認") ])

    call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "form", target_id: sdv[:form_instance_id], level: "lock", reason: "固定する")
    post sdv_records_path(study.id), params: { form_instance_id: sdv[:form_instance_id], scope: "form", back: row[:href], return_to: list }
    expect(response).to redirect_to(row[:href]) # 失敗は誤りを見せるためフォームへ
    follow_redirect!
    expect(inertia.props[:errors][:sdv]).to eq(I18n.t("sdv.errors.FORM_LOCKED", locale: :ja))

    # 戻り先は同じ試験の SDV の一覧だけ。問い合わせは絞り込みとページだけを組み立て直す
    [ "https://evil.example#{list}", "//evil.example#{list}", "/studies/#{study.id}/queries", "/studies/#{study.id + 1}/sdv",
      "/studies/#{study.id}/sdv/../queries", "javascript:alert(1)" ].each do |bad|
      get "#{form}?#{{ return_to: bad }.to_query}"
      expect(inertia.props[:review][:sdv][:return_to]).to be_nil, bad
    end
    get "#{form}?#{{ return_to: "/studies/#{study.id}/sdv?status=modified&page=2&evil=1" }.to_query}"
    expect(inertia.props[:review][:sdv][:return_to]).to eq("/studies/#{study.id}/sdv?page=2&status=modified")
    post sdv_records_path(study.id), params: { form_instance_id: sdv[:form_instance_id], scope: "form", back: form, return_to: "https://evil.example/" }
    expect(response).to redirect_to(form)
  end

  it "DM がフォームをフリーズすると入力できず、フリーズとロックの画面に出る。LEAD_DM が解除の申請を承認する",
     urs: %w[URS-LCK-001 URS-LCK-002 URS-LCK-004] do
    fi = form_instance(study, scr(s1), "ECOG")
    path = form_entry_path(study.id, s1.id, scr(s1).id, "ECOG")
    sign_in(dm_staff)
    get path
    expect(inertia.props[:review][:locks]).to include(level: nil, can_apply: %w[freeze lock])
    expect(nav_keys).to include("locks")

    post locks_path(study.id), params: { scope: "form", target_id: fi.id, level: "freeze", reason: "中間解析", back: path }
    expect(response).to redirect_to(path)
    follow_redirect!
    expect(inertia.props[:review][:lock_level]).to eq("freeze")

    sign_in(crc)
    get path
    expect(inertia.props[:can_edit]).to be(false)
    get subject_path(study.id, s1.id)
    expect(inertia.props[:review][:locks][:level]).to be_nil # 症例はフリーズしていない（フォームの単位）
    expect(inertia.props[:review][:locks][:form_locks]).to eq("freeze" => 1, "lock" => 0)

    sign_in(dm_staff)
    lock_id = read_scope(study) { sql_value("SELECT id FROM data_locks WHERE study_id = $1", study.id) }
    post release_locks_path(study.id), params: { lock_id:, reason: "終わった", back: locks_path(study.id) }
    post locks_path(study.id), params: { scope: "form", target_id: fi.id, level: "lock", reason: "固定", back: path }
    follow_redirect!
    lock = inertia.props[:review][:locks][:locks].first
    post request_release_locks_path(study.id), params: { lock_id: lock[:id], reason: "転記の誤りを直す", back: path }
    follow_redirect!
    expect(flash[:notice]).to eq(I18n.t("locks.requested", locale: :ja))

    sign_in(lead)
    get root_path
    unlock = inertia.props[:studies].find { _1[:id] == study.id }[:review].find { _1[:key] == "unlock" }
    expect(unlock).to include(count: 1)
    get locks_path(study.id)
    expect(inertia.component).to eq("Locks/Index")
    row = inertia.props[:locks].first
    expect(row).to include(can_decide: true, level: "lock")
    post decide_locks_path(study.id), params: { request_id: row[:request][:id], approve: "true", comment: "確認した", back: locks_path(study.id) }
    follow_redirect!
    expect(flash[:notice]).to eq(I18n.t("locks.approved", locale: :ja))
    expect(inertia.props[:locks]).to be_empty
    expect(inertia.props[:decided].first).to include(decision: "approve")
  end

  it "フリーズとロックの画面は form.lock か form.unlock_approve を持つ人だけ。ロックのエラーは元の画面に出す", urs: %w[URS-LCK-002] do
    sign_in(crc)
    get locks_path(study.id)
    expect(response).to have_http_status(:forbidden)

    ie = form_instance(study, scr(s1), "IE")
    call!(Queries::Raise, web_ctx(mon), study:, form_instance: ie.id, group: "IE_MAIN", row: 1, item: "IEYN", text: "原資料をご確認ください。")
    sign_in(dm_staff)
    path = form_entry_path(study.id, s1.id, scr(s1).id, "IE")
    post locks_path(study.id), params: { scope: "form", target_id: ie.id, level: "lock", reason: "固定", back: path }
    expect(response).to redirect_to(path)
    follow_redirect!
    expect(inertia.props[:errors][:locks]).to eq(I18n.t("locks.errors.OPEN_QUERIES", locale: :ja))

    get study_path(study.id)
    expect(inertia.props[:locks]).to include(scope: "study", can_apply: %w[freeze lock])
  end
end
