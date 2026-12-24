# frozen_string_literal: true

require "rails_helper"

# 全体のアーカイブの画面（DS-13 6.4・10・11 章。段階 16 の 16-5。2026-12-18 のユーザーの選択「2 つに分ける」「共通のサイドバーに一覧と
# 詳細」「承認の後にワーカーが自動で」「ファイルごと」）。管理者権限のアーカイブの管理（ARCHIVE_MGR）・承認（ARCHIVE_APPROVER）を
# 持つ人だけが、試験のロールなしで一覧と詳細を開く（試験スコープはアーカイブの記録から求める。Db::Scope の archives: true）。
# 作成の完了（archive_finish）・確定・DB からの削除は別のトランザクションと別の接続のため、このテスト（1 つのトランザクション）では
# 終了の承認で依頼したアーカイブ（作成待ち）までを作り、画面・権限・入力の確かめと断りを確かめる。延長・廃棄の承認・ダウンロード・
# 保持期限の延ばし直し・満了前の通知・廃棄のワーカーの通しは spec/e2e/lifecycle.spec.ts で確かめる
RSpec.describe "全体のアーカイブの画面（DS-13 6.4・10・11 章）", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }
  let!(:roles) { sync_global_roles! }
  let(:mgr) { create_user!.tap { grant!(_1, roles.fetch("ARCHIVE_MGR"), study: nil) } }
  let(:apr) { create_user!.tap { grant!(_1, roles.fetch("ARCHIVE_APPROVER"), study: nil) } }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))
  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }
  def lock_study! = call!(Locks::Apply, web_ctx(dm), study:, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定")
  def number = read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT number FROM study_archives WHERE study_id = $1", "spec", [ study.id ]) }

  # 申請・却下・取り下げは詳細の画面に戻り、入力の誤りは errors の archive
  def inertia_errors(key)
    expect(response).to redirect_to(admin_archive_path(number))
    follow_redirect!
    inertia.props[:errors][key]
  end

  # 終了を申請・承認する（アーカイブは作成待ち。作成のワーカーは動かさない）
  def close!
    lead
    lock_study!
    req = StudyLifecycle::Requests.request(web_ctx(dm), study:, kind: "close", reason: "最終解析のデータを固定したため")
    session = session_of(lead)
    login = Identity::Reauthenticate.first_in_session?(session) ? lead.login : nil
    expect(StudyLifecycle::Requests.approve(web_ctx(lead), session:, study:, request: req.value, comment: nil, password: EdcFactory::PASSWORD,
                                                           login:)).to be_success
  end

  it "標準の管理者権限は管理と承認の 2 つ（UAT・本番環境）。持つ人だけにサイドバーと画面を出し、試験スコープにアーカイブの試験を入れる",
     urs: %w[URS-REC-003 URS-USR-009] do
    expect(Access::GlobalRoles.for_env("production").select { _1["code"].start_with?("ARCHIVE") }.to_h { [ _1["code"], _1["permissions"] ] })
      .to eq("ARCHIVE_MGR" => %w[archive.manage], "ARCHIVE_APPROVER" => %w[archive.approve])
    close!
    arc = number

    # 試験のロールだけの人・権限のない人には出さない
    [ dm, create_user! ].each do |user|
      sign_in(user)
      get root_path
      expect(nav_keys).not_to include("archives")
      get admin_archives_path
      expect(response).to have_http_status(:forbidden)
      get admin_archive_path(arc)
      expect(response).to have_http_status(:forbidden)
    end

    # 試験スコープ: 全体の権限を持つ人は、archives: true のときだけアーカイブのある試験と全体の読み取りが入る（試験のロールはない）
    expect(Db::Scope.read(web_ctx(mgr), studies: :all, archives: true) { [ _1.study_ids, _1.global_read ] }).to eq([ [ study.id ], true ])
    expect(Db::Scope.read(web_ctx(apr), studies: [ study.id ], archives: true) { [ _1.study_ids, _1.global_read ] }).to eq([ [ study.id ], true ])
    expect(Db::Scope.read(web_ctx(mgr), studies: :all) { [ _1.study_ids, _1.global_read ] }).to eq([ [], false ])
    expect(Db::Scope.read(web_ctx(dm), studies: :all, archives: true) { [ _1.study_ids, _1.global_read ] }).to eq([ [ study.id ], false ])

    # 管理: サイドバーの共通に「アーカイブ」。一覧（試験・番号・状態・満了日・保持期限・通知・決定を待つ申請）と詳細
    sign_in(mgr)
    get root_path
    expect(inertia.props[:nav].last[:links].map { _1[:key] }).to include("archives")
    get admin_archives_path
    expect(inertia.component).to eq("Admin/Archives/Index")
    row = inertia.props[:archives].find { _1[:number] == arc }
    expect(row).to include(status: "requested", current: true, pending: nil, object_lock_until: nil, notices: { d180: nil, d30: nil },
                           url: admin_archive_path(arc))
    expect(row[:study]).to include(oid: study.oid, status: "closed")
    expect(inertia.props).to include(can_manage: true, can_approve: false)
    get admin_archive_path(arc)
    expect(inertia.component).to eq("Admin/Archives/Show")
    d = inertia.props[:detail]
    expect(d).to include(files: [], can_manage: true, downloadable: false, can_request: [], extend_limits: nil, can_decide: false,
                         can_withdraw: false, polling: false, current: nil)
    expect(d[:archive]).to include(number: arc, status: "requested", current: true, location: "archive/#{study.oid}/#{arc}", disposal: nil)
    expect(d[:history].map { _1[:kind] }).to eq(%w[close])
    expect(d[:urls]).to include(list: admin_archives_path, request: admin_archive_requests_path(arc), approve: nil)

    # 承認: 一覧と詳細は見られるが、ダウンロード・申請はできない
    sign_in(apr)
    get admin_archives_path
    expect(inertia.props).to include(can_manage: false, can_approve: true)
    get admin_archive_path(arc)
    expect(inertia.props[:detail]).to include(can_manage: false, downloadable: false, can_request: [])

    # ない番号・形の違う番号は 404
    get admin_archive_path("arc_#{'0' * 26}")
    expect(response).to have_http_status(:not_found)
    get "/admin/archives/arc_x"
    expect(response).to have_http_status(:not_found)
  end

  it "申請の入力・状態・権限の断り。作成待ちのアーカイブはダウンロードできず、終了した試験（確定の前）は延長も廃棄もできない",
     urs: %w[URS-REC-002 URS-REC-003] do
    close!
    arc = number
    sign_in(mgr)
    post admin_archive_requests_path(arc), params: { kind: "close", reason: "全体の画面からの終了" }
    expect(inertia_errors(:archive)).to eq(I18n.t("lifecycle.errors.kind"))
    post admin_archive_requests_path(arc), params: { kind: "extend", reason: "短い", retain_until: "2099-01-01" }
    expect(inertia_errors(:archive)).to eq(I18n.t("lifecycle.errors.reason"))
    post admin_archive_requests_path(arc), params: { kind: "extend", reason: "承認の日から 3 年後まで", retain_until: "2041/13/01" }
    expect(inertia_errors(:archive)).to eq(I18n.t("archives.errors.date"))
    %w[extend dispose].each do |kind|
      post admin_archive_requests_path(arc), params: { kind:, reason: "確定の前の申請", retain_until: kind == "extend" ? "2099-01-01" : nil }
      expect(inertia_errors(:archive)).to eq(I18n.t("archives.errors.LIFECYCLE_STATE"))
    end
    expect(read_scope(study) { ApplicationRecord.lease_connection.select_value("SELECT count(*) FROM study_lifecycle_requests WHERE study_id = $1 AND kind IN ('extend', 'dispose')", "spec", [ study.id ]) }).to eq(0)

    # ダウンロード: 作成待ちは DB が断る（アクセスログは残らない）。ない申請の取り下げは 404、承認の権限のない人の承認は 403
    get admin_archive_file_path(arc, "db/subjects.jsonl")
    expect(response).to redirect_to(admin_archive_path(arc))
    expect(flash[:alert]).to include("ダウンロードできません")
    post admin_withdraw_archive_request_path(arc, 999_999)
    expect(response).to have_http_status(:not_found)
    post admin_approve_archive_request_path(arc, 999_999), params: { password: EdcFactory::PASSWORD }, as: :json
    expect(response).to have_http_status(:forbidden)

    # 承認者: ない申請の承認・却下は 404。試験の終了の申請（全体の画面では決めない）は出さず、ID を指定しても 404
    sign_in(apr)
    post admin_approve_archive_request_path(arc, 999_999), params: { password: EdcFactory::PASSWORD }, as: :json
    expect(response).to have_http_status(:not_found)
    post admin_reject_archive_request_path(arc, 999_999), params: { comment: "却下の理由です" }
    expect(response).to have_http_status(:not_found)
    expect(StudyLifecycle::Requests.request(web_ctx(dm), study:, kind: "reopen", reason: "追加の解析のため")).to be_success
    get admin_archive_path(arc)
    d = inertia.props[:detail]
    expect(d[:current]).to include(kind: "reopen", status: "pending")
    expect(d).to include(can_decide: false, can_reject: false)
    expect(d[:urls][:approve]).to be_nil
    reopen = d[:current][:id]
    post admin_reject_archive_request_path(arc, reopen), params: { comment: "全体の画面からの却下" }
    expect(response).to have_http_status(:not_found)

    # 権限: 管理の権限のない人の申請・ダウンロードは 403、承認の権限のない人の承認は 403
    sign_in(dm)
    post admin_archive_requests_path(arc), params: { kind: "extend", reason: "試験の DM の申請", retain_until: "2099-01-01" }
    expect(response).to have_http_status(:forbidden)
    expect(Archives::Requests.request(web_ctx(dm), archive: arc, kind: "extend", reason: "試験の DM の申請", retain_until: "2099-01-01").code)
      .to eq(:PERMISSION_DENIED)
    expect(Archives::Requests.download_key(web_ctx(apr), archive: arc, file: "manifest.json").code).to eq(:PERMISSION_DENIED)
    expect(Archives::Requests.reject(web_ctx(mgr), archive: arc, request: reopen, comment: "管理の権限だけの却下").code).to eq(:PERMISSION_DENIED)
    expect(Archives::Requests.withdraw(web_ctx(dm), archive: arc, request: reopen).code).to eq(:NOT_FOUND)
  end

  # 試験の「終了とアーカイブ」の画面は、全体の権限の申請（廃棄・延長）を決めない（全体のアーカイブの画面で決める）
  it "試験の画面の承認・却下・取り下げは、試験の種類（終了・再開・確定）の申請だけ", urs: %w[URS-REC-003] do
    view = StudyLifecycle::View.new(ctx: web_ctx(lead), study:)
    allow(view).to receive(:permitted?).and_return(true)
    rows = [ { "id" => 7, "number" => "lcr_X", "kind" => "extend", "status" => "pending", "reason" => "延長の理由", "requested_by" => dm.id } ]
    conn = ApplicationRecord.lease_connection
    allow(conn).to receive(:select_all).and_call_original
    allow(conn).to receive(:select_all).with(StudyLifecycle::View::REQUESTS_SQL, "StudyLifecycle", [ study.id ]).and_return(rows)
    props = read_scope(study) { view.props(first_reauth: false) }
    expect(props[:current]).to include(kind: "extend", status: "pending")
    expect(props).to include(can_decide: false, can_reject: false, can_withdraw: false)
    expect(props[:urls]).to include(approve: nil, reject: nil, withdraw: nil)
  end
end
