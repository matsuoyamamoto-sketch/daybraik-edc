# frozen_string_literal: true

require "rails_helper"
require "zip"
require "csv"

# キーオープン（DS-09 決定 21・8.1。2026-12-14・15 のユーザーの決定）: 試験単位のロックの間に DM（rand.key_open_request）が理由を付けて
# 電子署名で申請し、LEAD_DM（rand.key_open_approve）が電子署名で承認する（取り消せない）。却下・取り下げ、申請の後のロックの解除、
# メール（ロックの解除と同じ。症例・群・理由は書かない）、キーオープンの画面（サイドバーの独立した画面。2026-12-15 のユーザーの選択）、
# ホームの件数、承認の後のデータの出力の群の列
RSpec.describe "キーオープン（DS-09 8.1）", type: :request do
  include_context "repeatable read" # 出力のワーカー（DS-12 5 章）
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }
  let(:stat) { staff!(study, "STAT") }
  let!(:s1) { ready_subject!(study, site, crc).first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))
  def rows(sql, *binds) = read_scope(study) { ApplicationRecord.lease_connection.select_all(sql, "spec", [ study.id, *binds ]).to_a }
  def key_opens = rows("SELECT * FROM key_opens WHERE study_id = $1 ORDER BY id")
  # 再認証の記録の数（本人の行だけが見える）。条件を先に確かめ、満たさなければ再認証を使わない
  def reauth_count(user) = Db::Scope.read(web_ctx(user), studies: []) { SignatureReauth.where(user_id: user.id).count }
  def card(user) = read_scope(study) { Randomization::KeyOpenView.new(ctx: web_ctx(user), study:).props(first_reauth: false) }
  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }
  def lock_study!(user = dm) = call!(Locks::Apply, web_ctx(user), study:, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定")

  def ko_request(user, reason: "最終解析を始めるため", password: EdcFactory::PASSWORD, session: session_of(user))
    login = Identity::Reauthenticate.first_in_session?(session) ? user.login : nil
    Randomization::KeyOpen.request(web_ctx(user), session:, study:, reason:, password:, login:)
  end

  def ko_approve(user, id, comment: "内容を確かめた", password: EdcFactory::PASSWORD, session: session_of(user))
    login = Identity::Reauthenticate.first_in_session?(session) ? user.login : nil
    Randomization::KeyOpen.approve(web_ctx(user), session:, study:, key_open: id, comment:, password:, login:)
  end

  def clear_mails!
    perform_enqueued_jobs
    ActionMailer::Base.deliveries.clear
  end

  def release_study_lock!
    lock_id = rows("SELECT id FROM data_locks WHERE study_id = $1 AND scope = 'study' AND released_at IS NULL").first["id"]
    request_id = call!(Locks::Release, web_ctx(dm), study:, lock: lock_id, reason: "データを直すため", kind: :request)
    call!(Locks::Decide, web_ctx(lead), study:, request: request_id, approve: true, comment: "確認した")
  end

  it "試験単位のロックの間に DM が署名して申請し、LEAD_DM が署名して承認する。却下・取り下げ・ロックの解除の後は申請し直す",
     urs: %w[URS-RND-013 URS-ESG-001] do
    lead
    # 割付がない・ロックがない・理由が短い・権限がない
    lock_study!
    expect(card(dm)).to include(state: "ready", allocations: 0, can_request: false) # 割付がなければ申請できない
    expect(ko_request(dm).details[:reason_code]).to eq("KEY_OPEN_NO_ALLOCATIONS")
    release_study_lock!
    allocate!(study, s1, pi)
    expect(ko_request(dm).details[:reason_code]).to eq("KEY_OPEN_NOT_LOCKED")
    expect(reauth_count(dm)).to eq(0) # 条件を満たさないときは再認証の前に断る
    expect(card(dm)).to include(state: "not_locked", can_request: false, allocations: 1)
    lock_study!
    expect(ko_request(dm, reason: "x").code).to eq(:REASON_REQUIRED)
    expect(ko_request(lead).code).to eq(:PERMISSION_DENIED) # LEAD_DM は申請しない（承認だけ）
    expect(ko_request(crc).code).to eq(:PERMISSION_DENIED)
    expect(card(crc)).to be_nil
    expect(card(dm)).to include(state: "ready", can_request: true, can_decide: false)

    # 再認証の誤りでは申請しない
    wrong = ko_request(dm, password: "Wrong-Pass-123")
    expect(wrong.code).to eq(:REAUTH_REQUIRED)
    expect(key_opens).to eq([])

    unlock_only = create_user!
    grant!(unlock_only, create_role!(study, code: "UNLOCK_ONLY", permissions: %w[study.read form.unlock_approve]))
    clear_mails!
    first = ko_request(dm, reason: "データベースを固定し最終解析を始めるため")
    expect(first).to be_success
    mails = sent_mails
    expect(mails.map { _1[:to] }).to eq([ lead.email ]) # 承認できる人だけ（申請した本人には送らない）
    expect(mails.first[:subject]).to include("キーオープン", study.oid)
    expect(mails.first[:body]).to include(study.oid, dm.display_name, "/studies/#{study.id}/key_open")
    expect(mails.first[:body]).to include("キーオープンの画面で内容を確かめ") # 文の画面の名前はリンク先（キーオープンの画面）と同じ
    expect(mails.first[:body]).not_to include("フリーズとロック")
    expect(mails.first[:body]).not_to include(s1.subject_no, "最終解析", "XY-123", "プラセボ")
    used = reauth_count(dm)
    expect(ko_request(dm).details[:reason_code]).to eq("KEY_OPEN_PENDING")
    expect(reauth_count(dm)).to eq(used) # 承認待ちの間は再認証の前に断る
    expect(card(dm)).to include(state: "pending", can_withdraw: true, can_decide: false, can_reject: false, can_request: false)
    expect(card(dm)[:current]).to include(status: "pending", own: true, reason: "データベースを固定し最終解析を始めるため")
    expect(card(dm)[:current][:signatures].map { _1[:meaning] }).to eq([ "試験の全症例の割付群を開くことを申請します" ])
    expect(card(lead)).to include(can_decide: true, can_reject: true, can_withdraw: false)
    home = read_scope(study) { Signatures::HomeCounts.for(web_ctx(lead), Study.find(study.id)) }
    expect(home.find { _1[:key] == "key_open" }).to include(count: 1)

    # 却下（コメントが要る。申請した人にメール）
    expect(Randomization::KeyOpen.reject(web_ctx(lead), study:, key_open: first.value, comment: "x").code).to eq(:REASON_REQUIRED)
    expect(Randomization::KeyOpen.reject(web_ctx(dm), study:, key_open: first.value, comment: "自分で却下").code).to eq(:PERMISSION_DENIED)
    clear_mails!
    expect(Randomization::KeyOpen.reject(web_ctx(lead), study:, key_open: first.value, comment: "未解決のクエリを確かめる")).to be_success
    decided = sent_mails
    expect(decided.map { _1[:to] }).to eq([ dm.email ])
    expect(decided.first[:subject]).to include("却下")
    expect(decided.first[:body]).not_to include("未解決のクエリ", s1.subject_no)
    expect(decided.first[:body]).to include("/studies/#{study.id}/key_open", "キーオープンの画面で確かめてください")
    expect(decided.first[:body]).not_to include("フリーズとロック")
    expect(card(dm)).to include(state: "ready", current: nil)
    expect(card(dm)[:history].first).to include(status: "rejected", comment: "未解決のクエリを確かめる")

    # 取り下げは申請した本人だけ
    second = ko_request(dm)
    other = staff!(study, "DM")
    expect(card(other)).to include(state: "pending", can_withdraw: false, can_decide: false, can_reject: false)
    not_own = Randomization::KeyOpen.withdraw(web_ctx(other), study:, key_open: second.value)
    expect(not_own.code).to eq(:SOD_VIOLATION)
    expect(not_own.message).to eq(I18n.t("randomization.key_open.errors.not_own", locale: :ja))
    expect(Randomization::KeyOpen.withdraw(web_ctx(dm), study:, key_open: second.value)).to be_success
    used = reauth_count(lead)
    expect(ko_approve(lead, second.value).details[:reason_code]).to eq("KEY_OPEN_STATE") # 取り下げた申請は承認できない
    expect(reauth_count(lead)).to eq(used) # 承認待ちでなければ再認証の前に断る
    expect(Randomization::KeyOpen.withdraw(web_ctx(dm), study:, key_open: second.value).details[:reason_code]).to eq("KEY_OPEN_STATE")

    # 申請の後にロックを解除すると、かけ直しても承認できない（取り下げて申請し直す）
    third = ko_request(dm)
    release_study_lock!
    lock_study!
    expect(card(lead)).to include(lock_released: true, can_decide: false, can_reject: true)
    blocked = ko_approve(lead, third.value)
    expect(blocked.details[:reason_code]).to eq("KEY_OPEN_NOT_LOCKED")
    expect(reauth_count(lead)).to eq(0)
    expect(Randomization::KeyOpen.withdraw(web_ctx(dm), study:, key_open: third.value)).to be_success

    # 申請した本人は承認できない（承認の権限を持っていても）
    both = staff!(study, "DM")
    grant!(both, spec_role(study, "LEAD_DM"))
    clear_mails!
    own = ko_request(both)
    expect(sent_mails.map { _1[:to] }).to eq([ lead.email ]) # 申請した本人には承認の依頼を送らない
    used = reauth_count(both)
    self_approve = ko_approve(both, own.value)
    expect(self_approve.code).to eq(:SOD_VIOLATION)
    expect(self_approve.message).to eq(I18n.t("randomization.key_open.errors.own_request", locale: :ja))
    expect(reauth_count(both)).to eq(used) # 本人の申請は再認証の前に断る
    self_reject = Randomization::KeyOpen.reject(web_ctx(both), study:, key_open: own.value, comment: "自分で却下する")
    expect(self_reject.message).to eq(I18n.t("randomization.key_open.errors.own_request", locale: :ja))
    expect(card(both)).to include(can_decide: false, can_reject: false, can_withdraw: true)
    expect(read_scope(study) { Signatures::HomeCounts.for(web_ctx(both), Study.find(study.id)) }.map { _1[:key] }).not_to include("key_open")
    expect(Randomization::KeyOpen.withdraw(web_ctx(both), study:, key_open: own.value)).to be_success

    # 承認（再認証の誤りでは承認しない。取り消せない）
    fourth = ko_request(dm)
    expect(card(dm)[:history].map { _1[:status] }).to include("rejected", "withdrawn")
    expect(card(dm)[:history].map { _1[:status] }).not_to include("pending")
    expect(ko_approve(lead, fourth.value, password: "Wrong-Pass-123").code).to eq(:REAUTH_REQUIRED)
    expect(key_opens.last["status"]).to eq("pending")
    clear_mails!
    expect(ko_approve(lead, fourth.value, comment: "ロックと割付の数を確かめた")).to be_success
    approved = sent_mails
    expect(approved.map { _1[:to] }).to eq([ dm.email ])
    expect(approved.first[:subject]).to include("承認")
    expect(card(dm)).to include(state: "done", can_request: false, can_withdraw: false)
    expect(card(dm)[:history].map { _1[:status] }).not_to include("approved")
    expect(card(dm)[:current][:signatures].map { _1[:meaning] })
      .to eq([ "試験の全症例の割付群を開くことを申請します", "試験の全症例の割付群を開くことを承認します。取り消せません" ])
    used = reauth_count(dm)
    expect(ko_request(dm).details[:reason_code]).to eq("KEY_OPEN_DONE")
    expect(reauth_count(dm)).to eq(used) # キーオープン済みは再認証の前に断る
    expect(read_scope(study) { Signatures::HomeCounts.for(web_ctx(lead), Study.find(study.id)) }.map { _1[:key] }).not_to include("key_open")
    expect(audit_events(study.id).map(&:action))
      .to include("study.key_open_request", "study.key_open_reject", "study.key_open_withdraw", "study.key_open_approve")
    expect(read_scope(study) { Locks::View.new(ctx: web_ctx(dm), study:).menu(target: Locks::Target.resolve(study.id, "study", nil)) })
      .to include(key_open_done: true)
  end

  it "画面: サイドバーの「キーオープン」の画面。申請と承認は JSON（no-store・再認証）、却下と取り下げは画面の POST", urs: %w[URS-RND-013] do
    # 割付の前でも、割付のある試験なら権限のある人に出す
    sign_in(dm)
    get study_path(study.id)
    expect(nav_keys).to include("locks", "key_open")
    expect(nav_keys.index("key_open")).to eq(nav_keys.index("locks") + 1) # フリーズとロックのすぐ下
    get key_open_path(study.id)
    expect(inertia.component).to eq("KeyOpen/Index")
    expect(inertia.props[:key_open]).to include(state: "not_locked", allocations: 0, can_request: false)
    expect(inertia.props[:key_open][:urls][:locks]).to eq("/studies/#{study.id}/locks")

    allocate!(study, s1, pi)
    lock_study!
    lead
    sign_in(stat)
    get study_path(study.id)
    expect(nav_keys).not_to include("locks", "key_open")
    get key_open_path(study.id)
    expect(response).to have_http_status(:forbidden)

    # キーオープンの権限だけの人: サイドバーにキーオープンだけ出し、フリーズとロックの画面へのリンクは渡さない
    only = create_user!
    grant!(only, create_role!(study, code: "KO_ONLY", permissions: %w[study.read rand.key_open_request]))
    sign_in(only)
    get study_path(study.id)
    expect(nav_keys).to include("key_open")
    expect(nav_keys).not_to include("locks")
    get key_open_path(study.id)
    expect(inertia.props[:key_open]).to include(state: "ready", can_request: true)
    expect(inertia.props[:key_open][:urls][:locks]).to be_nil
    get locks_path(study.id)
    expect(response).to have_http_status(:forbidden)

    sign_in(dm)
    get key_open_path(study.id)
    expect(inertia.props[:nav_active]).to eq("key_open")
    k = inertia.props[:key_open]
    expect(k).to include(state: "ready", can_request: true, allocations: 1)
    expect(k[:sign]).to include(first_reauth: true, signer_name: "#{dm.display_name}（#{dm.login}）")
    expect(k[:urls][:request]).to eq("/studies/#{study.id}/key_open")
    get locks_path(study.id)
    expect(inertia.props).not_to have_key(:key_open) # フリーズとロックの画面にはカードを出さない
    get key_open_path(study.id)
    expect(inertia.props.to_json).not_to include("XY-123", "プラセボ")

    post k[:urls][:request], params: { reason: "最終解析のため", login: dm.login, password: "Wrong-Pass-123" }, as: :json
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.parsed_body).to include("ok" => false, "code" => "REAUTH_REQUIRED", "first_reauth" => true)
    post k[:urls][:request], params: { reason: "最終解析のため", login: dm.login, password: EdcFactory::PASSWORD }, as: :json
    expect(response.parsed_body).to include("ok" => true, "message" => I18n.t("randomization.key_open.requested", locale: :ja))
    post k[:urls][:request], params: { reason: "最終解析のため", password: EdcFactory::PASSWORD }, as: :json
    expect(response.parsed_body).to include("ok" => false, "message" => I18n.t("randomization.key_open.errors.KEY_OPEN_PENDING", locale: :ja))
    id = key_opens.last["id"]

    sign_in(crc)
    post "/studies/#{study.id}/key_open/#{id}/approve", params: { comment: "承認", password: EdcFactory::PASSWORD }, as: :json
    expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)

    sign_in(lead)
    get root_path
    home = inertia.props.to_json
    expect(home).to include("/studies/#{study.id}/key_open") # ホームの「キーオープンの承認待ち」は新しい画面へ
    get key_open_path(study.id)
    expect(nav_keys).to include("locks", "key_open")
    k = inertia.props[:key_open]
    expect(k).to include(state: "pending", can_decide: true)
    post k[:urls][:reject], params: { comment: "x" }
    expect(response).to redirect_to(key_open_path(study.id))
    follow_redirect!
    expect(inertia.props[:errors]).to include(key_open: I18n.t("randomization.key_open.errors.comment", locale: :ja))
    post k[:urls][:approve], params: { comment: "確かめた", login: lead.login, password: EdcFactory::PASSWORD }, as: :json
    expect(response.parsed_body).to include("ok" => true)
    get key_open_path(study.id)
    expect(inertia.props[:key_open]).to include(state: "done")
    get locks_path(study.id)
    expect(inertia.props[:key_open_done]).to be(true)

    # キーオープンの後の取り下げ・却下は状態の誤り
    sign_in(dm)
    post "/studies/#{study.id}/key_open/#{id}/withdraw"
    expect(response).to redirect_to(key_open_path(study.id))
    follow_redirect!
    expect(inertia.props[:errors]).to include(key_open: I18n.t("randomization.key_open.errors.KEY_OPEN_STATE", locale: :ja))

    # DB が誤りの印を付けて断ったとき（同時の操作など）は、DB の文ではなく画面の言葉にする
    db_error = Result.failure(:STATE_CONFLICT, "申請の後に試験単位のロックが解除されています（DB の文）", { reason_code: "KEY_OPEN_NOT_LOCKED" })
    allow(Randomization::KeyOpen).to receive(:withdraw).and_return(db_error)
    post "/studies/#{study.id}/key_open/#{id}/withdraw"
    follow_redirect!
    expect(inertia.props[:errors]).to include(key_open: I18n.t("randomization.key_open.errors.KEY_OPEN_NOT_LOCKED", locale: :ja))
  end

  it "割付のない試験にはキーオープンの画面とサイドバーを出さない", urs: %w[URS-RND-013] do
    allow(Randomization::Design).to receive(:any?).and_return(false)
    expect(card(dm)).to be_nil
    sign_in(dm)
    get study_path(study.id)
    expect(nav_keys).to include("locks")
    expect(nav_keys).not_to include("key_open")
    get key_open_path(study.id)
    expect(response).to have_http_status(:forbidden)
  end

  def csv(bytes) = CSV.parse(bytes.dup.force_encoding(Encoding::UTF_8).delete_prefix("\u{FEFF}"), headers: true, row_sep: "\r\n").map(&:to_h)

  def export!(user, options = {})
    sign_in(user)
    post exports_path(study.id), params: { kind: "data", formats: [ "csv" ], options: { label_lang: "ja", encoding: "utf8" }.merge(options) }
    number = flash[:notice][/exp_[0-9A-Z]{26}/]
    perform_enqueued_jobs
    get exports_path(study.id)
    job = inertia.props[:jobs].find { _1[:number] == number }
    raise "出力 #{number} が失敗: #{job[:error]}" unless job[:status] == "done"
    [ number, download_zip(job) ]
  end

  it "承認の後のデータの出力だけ、症例の CSV に群・割付番号・因子の水準を足し、manifest・README・出力の記録に載せる",
     urs: %w[URS-RND-013 URS-RND-008 URS-EXP-006] do
    allocate!(study, s1, pi)
    s2 = ready_subject!(study, site, crc).first # 割付していない症例
    lock_study!
    _, before = export!(stat)
    get exports_path(study.id)
    expect(inertia.props[:key_open]).to be(false)
    expect(csv(before["csv/wide/SUBJECTS.csv"]).first.keys).not_to include("ARMCD", "RANDNO")
    expect(JSON.parse(before["manifest.json"])).not_to have_key("key_open")

    id = ko_request(dm).value
    ko_approve(lead, id)
    sign_in(stat)
    get exports_path(study.id)
    expect(inertia.props[:key_open]).to be(true)
    number, files = export!(stat)
    subjects = csv(files["csv/wide/SUBJECTS.csv"]).index_by { _1["SUBJID"] }
    expect(subjects.values.first.keys.last(6)).to eq(%w[ARMCD ARM RANDNO STRAT1 STRAT2 STRAT3])
    arm = arm_of(study, s1)
    alloc = allocation_of(study, s1)
    expect(subjects[s1.subject_no]).to include("ARMCD" => arm, "ARM" => { "A" => "XY-123 群", "B" => "プラセボ群" }.fetch(arm),
                                               "RANDNO" => alloc["allocation_no"], "STRAT1" => "0", "STRAT2" => "M", "STRAT3" => ">=65")
    expect(subjects[s2.subject_no].values_at("ARMCD", "ARM", "RANDNO", "STRAT1")).to all(be_nil)
    cols = csv(files["csv/meta/COLUMNS.csv"]).select { _1["DATASET"] == "SUBJECTS" }.index_by { _1["NAME"] }
    expect(cols["ARMCD"]).to include("LABEL" => "群のコード（キーオープン）", "CODELIST" => "CL.ARM", "SASFMT" => "$CLARM")
    expect(csv(files["csv/meta/CODELISTS.csv"]).select { _1["CODELIST"] == "CL.ARM" }.map { _1.values_at("CODE", "DECODE") })
      .to eq([ %w[A XY-123\ 群], %w[B プラセボ群] ]) # 割付の群のコードリスト（2026-12-17）
    expect(csv(before["csv/meta/CODELISTS.csv"]).map { _1["CODELIST"] }).not_to include("CL.ARM")
    expect(cols["STRAT2"]["LABEL"]).to eq("割付因子の水準: 性別")
    manifest = JSON.parse(files["manifest.json"])
    expect(manifest["key_open"]).to include("id" => id)
    expect(manifest["key_open"]["requested"]).to include("login" => dm.login)
    expect(manifest["key_open"]["approved"]).to include("login" => lead.login)
    readme = files["README_ja.txt"].force_encoding("UTF-8")
    expect(readme).to include("■ キーオープン", "割付群も含みます（キーオープンの後）", "STRAT1〜STRAT3", "CODELISTS.csv の CL.ARM（割付群")
    expect(job_key_open(number)).to eq(id)
    expect(access_logs(study_id: study.id).select { _1.event == "export_download" }.last.returned).to include("key_open_id" => id)
  end

  def job_key_open(number) = rows("SELECT key_open_id FROM export_jobs WHERE study_id = $1 AND number = $2", number).first["key_open_id"]
end
