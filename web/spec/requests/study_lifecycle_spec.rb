# frozen_string_literal: true

require "rails_helper"

# 試験の終了・再開の申請と承認（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの決定）: 試験全体の study.lifecycle（DM）が理由を
# 付けて申請し、試験全体の study.lifecycle_approve（LEAD_DM）が電子署名で承認する。終了の条件（9 つ）、却下・取り下げ、メールと
# ホームの数（2026-12-18 のユーザーの選択）、「終了とアーカイブ」の画面（サイドバーの独立した画面）、終了した試験の帯と
# 「試験は終了しています」の文（2026-12-18 のユーザーの選択）、再開
RSpec.describe "試験の終了・再開（DS-13 6 章）", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))
  def rows(sql, *binds) = read_scope(study) { ApplicationRecord.lease_connection.select_all(sql, "spec", [ study.id, *binds ]).to_a }
  def requests = rows("SELECT * FROM study_lifecycle_requests WHERE study_id = $1 ORDER BY id")
  def study_row = rows("SELECT status, closed_at, retain_until, retention_years FROM studies WHERE id = $1").first
  def archives = rows("SELECT number, status, close_request_id, retain_until, object_prefix FROM study_archives WHERE study_id = $1 ORDER BY id")
  def reauth_count(user) = Db::Scope.read(web_ctx(user), studies: []) { SignatureReauth.where(user_id: user.id).count }
  def card(user) = read_scope(study) { StudyLifecycle::View.new(ctx: web_ctx(user), study:).props(first_reauth: false) }
  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }
  def lock_study! = call!(Locks::Apply, web_ctx(dm), study:, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定")
  def home(user) = read_scope(study) { Signatures::HomeCounts.for(web_ctx(user), Study.find(study.id)) }

  def lc_request(user, kind: "close", reason: "最終解析のデータを固定したため")
    StudyLifecycle::Requests.request(web_ctx(user), study:, kind:, reason:)
  end

  def lc_approve(user, id, comment: nil, password: EdcFactory::PASSWORD, session: session_of(user))
    login = Identity::Reauthenticate.first_in_session?(session) ? user.login : nil
    StudyLifecycle::Requests.approve(web_ctx(user), session:, study:, request: id, comment:, password:, login:)
  end

  # 積んだメールを送って消す（終了の承認で積むアーカイブのワーカー（16-2）は動かさない。spec/requests/archive_build_spec.rb で確かめる）
  def clear_mails!
    perform_enqueued_jobs(except: Archives::BuildJob)
    ActionMailer::Base.deliveries.clear
  end

  it "条件を満たすと DM が申請し、LEAD_DM が署名して承認すると終了してアーカイブを依頼する。却下・取り下げ・再開も",
     urs: %w[URS-EXP-007 URS-REC-002 URS-ESG-001] do
    lead
    crc
    both = create_user!
    grant!(both, create_role!(study, code: "LC_BOTH", permissions: %w[study.read study.lifecycle study.lifecycle_approve]))
    # 試験全体の権限が要る（施設に限った付与は申請・承認できず、画面も出さない）
    site_lead = create_user!
    grant!(site_lead, create_role!(study, code: "LC_SITE", permissions: %w[study.read study.lifecycle study.lifecycle_approve], site_scoped: true),
           site_id: site.site_id)
    expect(card(site_lead)).to be_nil
    expect(StudyLifecycle::Requests.request(web_ctx(site_lead), study:, kind: "close", reason: "施設に限った付与の申請").code).to eq(:PERMISSION_DENIED)
    # 条件: 試験全体のロックがない
    expect(card(dm)).to include(status: "active", can_request: [])
    expect(card(dm)[:preconditions].find { _1[:name] == "study_locked" }).to include(ok: false)
    expect(card(dm)[:preconditions].size).to eq(9)
    expect(lc_request(dm)).to have_attributes(message: I18n.t("lifecycle.errors.LIFECYCLE_PRECONDITION"),
                                              details: { reason_code: "LIFECYCLE_PRECONDITION" })
    expect(card(crc)).to be_nil # 施設の担当者は画面を見ない
    lock_study!
    expect(card(dm)[:preconditions]).to all(include(ok: true))
    expect(card(dm)).to include(can_request: %w[close])
    expect(card(lead)).to include(can_request: []) # LEAD_DM は申請しない（承認だけ）

    # 入力・権限・種類
    expect(lc_request(dm, reason: "短い").code).to eq(:REASON_REQUIRED)
    expect(lc_request(dm, kind: "dispose").code).to eq(:INVALID_INPUT) # 廃棄・延長は 16-5
    expect(lc_request(dm, kind: "finalize")).to have_attributes(code: :STATE_CONFLICT, message: I18n.t("lifecycle.errors.FINALIZE_STATE"))
    expect(lc_request(lead).code).to eq(:PERMISSION_DENIED)
    expect(lc_request(crc).code).to eq(:PERMISSION_DENIED)
    expect(lc_request(dm, kind: "reopen")).to have_attributes(message: I18n.t("lifecycle.errors.LIFECYCLE_STATE")) # 実施中は再開できない
    expect(home(lead).find { _1[:key] == "lifecycle" }).to be_nil # 承認待ちがなければ出さない

    # 申請（承認できる人にメール。理由は書かない）
    clear_mails!
    first = lc_request(dm, reason: "最終解析のデータを固定したため")
    expect(first).to be_success
    mails = sent_mails
    expect(mails.map { _1[:to] }).to contain_exactly(lead.email, both.email) # 承認できる人（申請した本人は除く）
    expect(mails.first[:subject]).to include("終了", study.oid)
    expect(mails.first[:body]).to include(study.oid, dm.display_name, "/studies/#{study.id}/lifecycle", "終了とアーカイブの画面")
    expect(mails.first[:body]).not_to include("最終解析")
    expect(requests.last).to include("kind" => "close", "status" => "pending", "number" => a_string_matching(/\Alcr_[0-9A-Z]{26}\z/))
    expect(lc_request(dm)).to have_attributes(message: I18n.t("lifecycle.errors.LIFECYCLE_PENDING"), details: { reason_code: "LIFECYCLE_PENDING" })
    expect(card(dm)[:history].map { _1[:status] }).not_to include("pending") # 決定を待つ申請は履歴に入れない
    expect(card(dm)).to include(can_request: [], can_withdraw: true, can_decide: false, can_reject: false)
    expect(card(dm)[:current]).to include(kind: "close", own: true, reason: "最終解析のデータを固定したため")
    expect(card(lead)).to include(can_decide: true, can_reject: true, can_withdraw: false)
    expect(home(lead).find { _1[:key] == "lifecycle" }).to include(count: 1, url: "/studies/#{study.id}/lifecycle")
    expect(home(dm).find { _1[:key] == "lifecycle" }).to be_nil # 承認の権限がない
    expect(home(site_lead).find { _1[:key] == "lifecycle" }).to be_nil # 施設に限った付与は数えない

    # 承認の権限がない（DM）。再認証の前に断る
    used = reauth_count(dm)
    expect(lc_approve(dm, first.value).code).to eq(:PERMISSION_DENIED)
    expect(reauth_count(dm)).to eq(used)

    # 却下（理由 5 文字以上。申請した人にメール）
    expect(StudyLifecycle::Requests.reject(web_ctx(lead), study:, request: first.value, comment: "短い").code).to eq(:REASON_REQUIRED)
    expect(StudyLifecycle::Requests.reject(web_ctx(dm), study:, request: first.value, comment: "自分で却下する").code).to eq(:PERMISSION_DENIED)
    clear_mails!
    expect(StudyLifecycle::Requests.reject(web_ctx(lead), study:, request: first.value, comment: "監査の結果を待つため")).to be_success
    decided = sent_mails
    expect(decided.map { _1[:to] }).to eq([ dm.email ])
    expect(decided.first[:subject]).to include("却下", "終了")
    expect(decided.first[:body]).not_to include("監査の結果")
    expect(card(dm)).to include(current: nil, can_request: %w[close])
    expect(card(dm)[:history].first).to include(status: "rejected", kind: "close", comment: "監査の結果を待つため")

    # 申請と承認の両方の権限を持つ人も、自分の申請は承認・却下できない（再認証の前に断る。取り下げはできる）
    clear_mails!
    mine = lc_request(both)
    expect(sent_mails.map { _1[:to] }).to eq([ lead.email ]) # 申請した本人には送らない
    expect(card(both)).to include(can_decide: false, can_reject: false, can_withdraw: true)
    expect(home(both).find { _1[:key] == "lifecycle" }).to be_nil # 自分の申請は数えない
    expect(home(lead).find { _1[:key] == "lifecycle" }).to include(count: 1)
    used = reauth_count(both)
    expect(lc_approve(both, mine.value).code).to eq(:SOD_VIOLATION)
    expect(StudyLifecycle::Requests.reject(web_ctx(both), study:, request: mine.value, comment: "自分で却下する"))
      .to have_attributes(code: :SOD_VIOLATION, message: I18n.t("lifecycle.errors.own_request"))
    expect(reauth_count(both)).to eq(used)
    expect(StudyLifecycle::Requests.withdraw(web_ctx(both), study:, request: mine.value)).to be_success

    # 取り下げは本人だけ
    second = lc_request(dm)
    expect(StudyLifecycle::Requests.withdraw(web_ctx(lead), study:, request: second.value))
      .to have_attributes(code: :PERMISSION_DENIED, message: I18n.t("lifecycle.errors.not_own"))
    clear_mails!
    expect(StudyLifecycle::Requests.withdraw(web_ctx(dm), study:, request: second.value)).to be_success
    expect(sent_mails).to eq([]) # 取り下げは知らせない
    expect(requests.last["status"]).to eq("withdrawn")
    expect(StudyLifecycle::Requests.withdraw(web_ctx(dm), study:, request: second.value))
      .to have_attributes(code: :STATE_CONFLICT, message: I18n.t("lifecycle.errors.not_pending"))
    expect(StudyLifecycle::Requests.reject(web_ctx(lead), study:, request: second.value, comment: "取り下げた申請"))
      .to have_attributes(code: :STATE_CONFLICT, message: I18n.t("lifecycle.errors.not_pending"))

    # 承認（再認証の誤りでは変わらない）→ 終了。満了日 = 承認日（日本時間）+ 保存期間、アーカイブを申請と同じ ULID で依頼
    third = lc_request(dm)
    used = reauth_count(lead)
    expect(lc_approve(lead, third.value, comment: "あ" * 1001).code).to eq(:INVALID_INPUT) # コメントは 1000 文字まで（再認証の前に断る）
    expect(lc_approve(site_lead, third.value).code).to eq(:PERMISSION_DENIED) # 施設に限った付与では承認できない（再認証の前に断る）
    expect(reauth_count(lead)).to eq(used)
    expect(reauth_count(site_lead)).to eq(0)
    wrong = lc_approve(lead, third.value, password: "Wrong-Pass-123")
    expect(wrong.code).to eq(:REAUTH_REQUIRED)
    expect(study_row["status"]).to eq("active")
    clear_mails!
    expect(lc_approve(lead, third.value, comment: "内容を確かめた")).to be_success.and(have_attributes(value: "close"))
    years = study_row["retention_years"].to_i
    expect(study_row).to include("status" => "closed", "retain_until" => (Time.current.in_time_zone("Asia/Tokyo").to_date + years.years))
    number = requests.last["number"]
    expect(archives).to eq([ { "number" => "arc_#{number.delete_prefix('lcr_')}", "status" => "requested", "close_request_id" => third.value,
                               "retain_until" => study_row["retain_until"], "object_prefix" => "archive/#{study.oid}/arc_#{number.delete_prefix('lcr_')}" } ])
    expect(sent_mails.map { [ _1[:to], _1[:subject] ] }).to eq([ [ dm.email, "[EDC] 試験の終了の申請が承認されました（#{study.oid}）" ] ])
    archive_jobs = enqueued_jobs.select { _1["job_class"] == "Archives::BuildJob" }.map { _1["arguments"] }
    expect(archive_jobs).to eq([ [ study.id, rows("SELECT id FROM study_archives WHERE study_id = $1").first["id"].to_i ] ]) # 16-2 のワーカー
    expect(lc_request(dm)).to have_attributes(message: I18n.t("lifecycle.errors.LIFECYCLE_STATE")) # 終了した試験は終了を申請できない
    closed = card(dm)
    # 確定（16-4）は検証済みのアーカイブが要る。作成待ちの間は再開だけを出し、確定の申請は断る（DB も断る）
    expect(closed).to include(status: "closed", can_request: %w[reopen], retain_until: study_row["retain_until"].to_s)
    expect(closed[:archive]).to include(status: "requested", number: archives.first["number"], purge_readiness: nil, purge: nil)
    expect(lc_request(dm, kind: "finalize", reason: "アーカイブを確かめたため")).to have_attributes(
      code: :STATE_CONFLICT, message: I18n.t("lifecycle.errors.FINALIZE_STATE"))
    expect(lc_request(lead, kind: "finalize", reason: "アーカイブを確かめたため").code).to eq(:PERMISSION_DENIED) # 申請は study.lifecycle
    expect(closed[:history].first).to include(status: "approved", comment: "内容を確かめた")
    expect(closed[:history].first[:signature][:signer]).to include(lead.login)
    acts = audit_events(study.id).map(&:action)
    expect(acts).to include("study.lifecycle_request", "study.lifecycle_reject", "study.lifecycle_withdraw", "study.close")

    # 終了の後の書き込みは「試験は終了しています」の文で断る（表の名前を出さない）
    added = Sites::AddStudySite.call(web_ctx(dm), study:, row: { "name" => { "ja" => "架空病院 12" } })
    expect(added.code).to eq(:STATE_CONFLICT)
    expect(added.message).to eq(I18n.t("lifecycle.errors.STUDY_CLOSED"))
    expect(added.message).not_to include("study_sites")
    expect(added.details[:reason_code]).to eq("STUDY_CLOSED") # 13 の前からある施設の表の拒否も同じ文にする
    released = Locks::Release.call(web_ctx(dm), study:, lock: rows("SELECT id FROM data_locks WHERE study_id = $1 AND released_at IS NULL").first["id"],
                                                reason: "データを直すため", kind: :request)
    expect(released.message).to eq(I18n.t("lifecycle.errors.STUDY_CLOSED")) # 13 の終了の後の書き込みの拒否（data_lock_releases）
    # 付与の取り消しは終了の後もできるが、アーカイブの作成待ち（requested）の間は断る（DS-13 決定 21）
    crc_grant = rows("SELECT id FROM role_assignments WHERE study_id = $1 AND user_id = $2 AND revoked_at IS NULL", crc.id).first["id"]
    revoked = Access::Revoke.call(web_ctx(dm), study:, assignment: crc_grant, reason: "異動のため")
    expect(revoked.code).to eq(:STATE_CONFLICT)
    expect(revoked.message).to eq(I18n.t("lifecycle.errors.revoke_busy"))

    # 再開: 申請と承認で実施中に戻り、作成待ちのアーカイブは無効
    reopen = lc_request(dm, kind: "reopen", reason: "監査の指摘でデータを直すため")
    expect(reopen).to be_success
    expect(card(lead)).to include(can_decide: true, preconditions_changed: false) # 再開は終了の条件を見ない
    expect(lc_approve(lead, reopen.value)).to be_success.and(have_attributes(value: "reopen"))
    expect(study_row).to include("status" => "active", "closed_at" => nil, "retain_until" => nil)
    expect(archives.map { _1["status"] }).to eq([ "void" ])
    expect(card(dm)).to include(status: "active", archive: include(status: "void"))
  end

  it "承認の前に終了の条件を満たさなくなったら承認できない（却下・取り下げはできる）", urs: %w[URS-EXP-007] do
    lead
    lock_study!
    req = lc_request(dm).value
    lock_id = rows("SELECT id FROM data_locks WHERE study_id = $1 AND scope = 'study' AND released_at IS NULL").first["id"]
    release = call!(Locks::Release, web_ctx(dm), study:, lock: lock_id, reason: "データを直すため", kind: :request)
    expect(card(lead)).to include(preconditions_changed: true, can_decide: false, can_reject: true)
    used = reauth_count(lead)
    expect(lc_approve(lead, req).details[:reason_code]).to eq("LIFECYCLE_PRECONDITION")
    expect(reauth_count(lead)).to eq(used) # 再認証の前に断る
    expect(release).to be_present
    expect(StudyLifecycle::Requests.withdraw(web_ctx(dm), study:, request: req)).to be_success
  end

  it "申請できる種類: 実施中は条件を満たすと終了、終了した試験は再開と、アーカイブが検証済みのときだけ確定（16-4）", urs: %w[URS-EXP-007] do
    ctx = web_ctx(dm)
    view = read_scope(study) { StudyLifecycle::View.new(ctx:, study:) }
    ok = [ { ok: true } ]
    expect(view.send(:requestable, "active", ok, nil)).to eq(%w[close])
    expect(view.send(:requestable, "active", ok + [ { ok: false } ], nil)).to eq([])
    expect(view.send(:requestable, "closed", [], { status: "verified" })).to eq(%w[finalize reopen])
    %w[requested built failed].each { expect(view.send(:requestable, "closed", [], { status: _1 })).to eq(%w[reopen]) }
    expect(view.send(:requestable, "closed", [], nil)).to eq(%w[reopen])
    expect(view.send(:requestable, "archived", [], { status: "finalized" })).to eq([])
  end

  describe "画面" do
    it "DM と LEAD_DM のサイドバーに「終了とアーカイブ」（キーオープンの下の位置）、施設の担当者には出さず 403", urs: %w[URS-EXP-007] do
      sign_in(dm)
      get study_lifecycle_path(study.id)
      expect(response).to have_http_status(:ok)
      expect(inertia).to render_component("Lifecycle/Index")
      expect(inertia.props[:lifecycle]).to include(status: "active", can_request: [])
      keys = nav_keys
      expect(keys).to include("lifecycle")
      expect(keys.index("lifecycle")).to be > keys.index("locks")
      expect(inertia.props[:nav_active]).to eq("lifecycle")
      expect(inertia.props[:study_closed]).to be_nil

      sign_in(crc)
      get study_path(study.id)
      expect(nav_keys).not_to include("lifecycle")
      get study_lifecycle_path(study.id)
      expect(response).to have_http_status(:forbidden)
    end

    it "申請・却下・取り下げは画面に戻り、承認は JSON。終了した試験は試験の画面に帯（「終了とアーカイブ」へのリンクは権限のある人だけ）",
       urs: %w[URS-EXP-007 URS-ESG-003] do
      lead
      crc # 終了の後は付与できない（DS-13 4.3）ので先に作る
      lock_study!
      sign_in(dm)
      post request_study_lifecycle_path(study.id), params: { kind: "close", reason: "短い" }
      expect(response).to redirect_to(study_lifecycle_path(study.id))
      follow_redirect!
      expect(inertia.props[:errors]).to include(lifecycle: I18n.t("lifecycle.errors.reason"))
      post request_study_lifecycle_path(study.id), params: { kind: "close", reason: "最終解析のデータを固定したため" }
      expect(response).to redirect_to(study_lifecycle_path(study.id))
      expect(flash[:notice]).to eq(I18n.t("lifecycle.requested"))
      id = requests.last["id"]

      sign_in(lead)
      post approve_study_lifecycle_path(study.id, id), params: { comment: "確認した", login: lead.login, password: "Wrong-Pass-123" }, as: :json
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body).to include("ok" => false, "code" => "REAUTH_REQUIRED")
      post approve_study_lifecycle_path(study.id, id), params: { comment: "確認した", login: lead.login, password: EdcFactory::PASSWORD }, as: :json
      expect(response.parsed_body).to include("ok" => true, "message" => I18n.t("lifecycle.approved_close"))

      get study_path(study.id)
      expect(inertia.props[:study_closed]).to include(status: "closed", url: study_lifecycle_path(study.id))
      expect(inertia.props[:study_closed][:at]).to be_present
      sign_in(crc)
      get study_path(study.id)
      expect(inertia.props[:study_closed]).to include(status: "closed", url: nil)
      sign_in(dm)
      get "/"
      expect(inertia.props[:study_closed]).to be_nil # 試験の画面だけ
    end
  end
end
