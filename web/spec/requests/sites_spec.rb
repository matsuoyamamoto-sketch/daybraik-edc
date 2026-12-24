# frozen_string_literal: true

require "rails_helper"

# 施設の画面（DS-04 8 章）: 試験の施設一覧（施設を限った付与はその施設だけ）と書き出し、一括取り込み（plan → 適用）、
# 個別の追加（施設番号は自動の連番）・変更（施設名・医療機関コードを含む）・状態の変更、申請の一覧と決定
RSpec.describe "施設の画面", type: :request do
  let!(:study) { create_study! }
  let(:manager) { site_manager!(study) }

  before { https! }

  def sign_in(user)
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def plan_value(name) = inertia.props[name]
  def upload(name, body, type = "text/csv") = Rack::Test::UploadedFile.new(StringIO.new(body), type, original_filename: name)

  def setup_sites!
    apply_bulk!(web_ctx(manager), study, [ { "site" => "01", "institution_code" => "1510000001", "name" => { "ja" => "架空第一病院" },
                                             "irb_approved" => true, "head_approved" => true },
                                           { "site" => "02", "name" => { "ja" => "=架空第二病院" } } ])
  end

  describe "試験の施設一覧" do
    it "study.read で一覧と CSV・Excel の書き出し。書き出しは = で始まる値に ' を付ける", urs: %w[URS-SITE-001 URS-SITE-004] do
      setup_sites!
      sign_in(manager)
      get study_sites_path(study.id)
      expect(response).to have_http_status(:ok)
      expect(inertia.props[:sites].map { [ _1["site_code"], _1["name"], _1["status"] ] })
        .to eq([ [ "01", "架空第一病院", "準備中" ], [ "02", "=架空第二病院", "準備中" ] ])
      expect(inertia.props[:sites].first).to include("irb_approved" => true, "head_approved" => true, "contract_signed" => false,
                                                     "institution_code" => "1510000001")

      get study_sites_path(study.id, format: :csv)
      expect(response.media_type).to eq("text/csv")
      csv = response.body.force_encoding(Encoding::UTF_8)
      expect(csv).to start_with("\u{FEFF}#{Sites::ImportFile::COLUMNS.join(',')}\r\n")
      expect(csv).to include("01,1510000001,", "'=架空第二病院")

      get study_sites_path(study.id, format: :xlsx)
      expect(response.media_type).to eq(Mime[:xlsx].to_s)
      rows = Sites::ImportFile.read(file_name: "x.xlsx", bytes: response.body).rows
      expect(rows.map { _1["site"] }).to eq(%w[01 02])
      expect(rows.last["name"]).to eq({ "ja" => "=架空第二病院" })
      # 確認の印は TRUE・FALSE で書き出す（2026-12-16 に日付から変えた）
      expect(rows.first).to include("irb_approved" => true, "head_approved" => true, "contract_signed" => false)
      expect(csv).to include(",pending,TRUE,TRUE,FALSE,Asia/Tokyo\r\n")
    end

    it "施設を限った付与では、その施設の行だけ。ほかの施設の詳細は 404、申請の一覧は 403", urs: "URS-USR-002" do
      setup_sites!
      s1 = study_site(study, "01")
      s2 = study_site(study, "02")
      local = site_user!(study, s1.site_id, permissions: %w[study.read])
      sign_in(local)
      get study_sites_path(study.id)
      expect(inertia.props[:sites].map { _1["name"] }).to eq([ "架空第一病院" ])
      expect(inertia.props[:limited]).to be(true)
      get study_site_path(study.id, s1.id)
      expect(response).to have_http_status(:ok)
      get study_site_path(study.id, s2.id)
      expect(response).to have_http_status(:not_found)
      get change_requests_path(study.id)
      expect(response).to have_http_status(:forbidden)
      get new_site_import_path(study.id)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "一括取り込み" do
    let(:csv) { "site,institution_code,name_ja,status\r\n01,1520000001,架空取り込み病院,準備中\r\n02,,架空取り込み医院,\r\n" }

    it "テンプレート → アップロードと差分 → 適用（追加だけなら理由は求めない）。監査証跡にファイル名と SHA-256", urs: "URS-SITE-003" do
      sign_in(manager)
      get site_import_template_path(study.id, format: :csv)
      expect(response.body.force_encoding(Encoding::UTF_8)).to eq("\u{FEFF}#{Sites::ImportFile::COLUMNS.join(',')}\r\n")
      get site_import_template_path(study.id, format: :xlsx)
      expect(response).to have_http_status(:ok)

      post plan_site_import_path(study.id), params: { site_file: upload("施設.csv", csv) }
      expect(response).to have_http_status(:ok)
      expect(inertia.component).to eq("SiteImports/Plan")
      expect(inertia.props[:plan][:changes].map { _1["summary"] }.join("\n")).to include("施設 01 を追加（架空取り込み病院")
      expect(study_site(study, "01")).to be_nil # plan は何も書かない

      expect(plan_value(:reason_required)).to be(false)
      post site_import_path(study.id), params: { token: plan_value(:token), plan_digest: plan_value(:plan_digest) }
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(study_site(study, "01").institution_code).to eq("1520000001")
      expect(study_site(study, "02").institution_code).to start_with("S") # 医療機関コードのない施設
      bulk = audit_events(study.id).find { _1.action == "site_bulk.apply" }
      expect(bulk.new_value).to include("kind" => "csv", "file_name" => "施設.csv", "file_sha256" => Digest::SHA256.hexdigest(csv.b))
    end

    it "読めないファイルは取り込みの画面にエラーを出す。改ざん・期限切れの値では適用できない", urs: "URS-SITE-003" do
      sign_in(manager)
      post plan_site_import_path(study.id), params: { site_file: upload("a.csv", "site,colour\n01,red\n") }
      expect(response).to have_http_status(:unprocessable_content)
      expect(inertia.component).to eq("SiteImports/New")
      expect(inertia.props[:file_errors].map { _1["message"] }.join).to include("colour")
      post plan_site_import_path(study.id)
      expect(response).to redirect_to(new_site_import_path(study.id)) # ファイルがない
      get "/studies/#{study.id}/site_import/plan" # plan の画面の再読み込みは入力の画面へ
      expect(response).to redirect_to(new_site_import_path(study.id))

      post plan_site_import_path(study.id), params: { site_file: upload("a.csv", csv) }
      token = plan_value(:token)
      digest = plan_value(:plan_digest)
      post site_import_path(study.id), params: { token: "#{token}x", plan_digest: digest, change_reason: "施設の一覧の登録" }
      expect(response).to redirect_to(new_site_import_path(study.id))
      # 30 分の期限切れ（時刻を進めるとログインの無操作の期限が先に切れるため、期限切れの値を作る）
      verifier = Rails.application.message_verifier(:site_import)
      expired = verifier.generate(verifier.verified(token, purpose: :site_import), purpose: :site_import, expires_at: 1.minute.ago)
      post site_import_path(study.id), params: { token: expired, plan_digest: digest, change_reason: "施設の一覧の登録" }
      expect(response).to redirect_to(new_site_import_path(study.id))
      other = create_study!
      forged = verifier.generate(verifier.verified(token, purpose: :site_import).merge("study" => other.id), purpose: :site_import)
      post site_import_path(study.id), params: { token: forged, plan_digest: digest, change_reason: "施設の一覧の登録" }
      expect(response).to redirect_to(new_site_import_path(study.id)) # 別の試験の値は使えない
      expect(study_site(study, "01")).to be_nil

      post site_import_path(study.id), params: { token:, plan_digest: digest }
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(study_site(study, "01")).to be_present
    end

    it "登録再開・終了・中止の行があるときだけ理由を求める（2026-12-16 の決定）", urs: %w[URS-SITE-002 URS-SITE-003] do
      setup_sites!
      sign_in(manager)
      post plan_site_import_path(study.id), params: { site_file: upload("中止.csv", "site,status\r\n02,中止\r\n") }
      expect(plan_value(:reason_required)).to be(true)
      params = { token: plan_value(:token), plan_digest: plan_value(:plan_digest) }
      post site_import_path(study.id), params: params.merge(change_reason: "短い")
      expect(response).to have_http_status(:unprocessable_content)
      expect(inertia.component).to eq("SiteImports/Plan") # 計算し直した plan を示す
      expect(inertia.props[:reason_required]).to be(true)
      expect(inertia.flash[:alert]).to include("変更の理由")
      expect(study_site(study, "02").status).to eq("pending")

      post site_import_path(study.id), params: params.merge(change_reason: "参加の取りやめの連絡")
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(study_site(study, "02").status).to eq("cancelled")
    end
  end

  describe "個別の追加・変更・状態の変更" do
    it "追加は準備中で施設番号は自動の連番。追加・確認の印・登録開始は理由なしで、条件が足りなければ足りないものを示す",
       urs: %w[URS-SITE-001 URS-SITE-002 URS-SITE-004] do
      sign_in(manager)
      post study_sites_path(study.id), params: { site_code: "05", name_ja: "架空個別病院", institution_code: "1530000001",
                                                 irb_approved: "true", head_approved: "false", timezone: "Asia/Tokyo" }
      expect(study_site(study, "05")).to be_nil # 施設番号は受け取らない
      ss = study_site(study, "001")
      expect(response).to redirect_to(study_sites_path(study.id)) # 追加したら施設一覧へ（2026-12-18）
      expect(flash[:notice]).to eq("施設 001 を追加しました。")
      expect(ss).to have_attributes(status: "pending", irb_approved: true, head_approved: false, contract_signed: false)

      patch study_site_path(study.id, ss.id), params: { lock_version: ss.lock_version, site_code: "06", irb_approved: "true",
                                                        head_approved: "true", contract_signed: "true", timezone: "Asia/Tokyo" }
      expect(response).to redirect_to(study_site_path(study.id, ss.id))
      expect(flash[:notice]).to be_present
      ss = study_site(study, "06")
      expect(ss).to have_attributes(irb_approved: true, head_approved: true, contract_signed: true)

      get study_site_path(study.id, ss.id)
      expect(inertia.props[:site]).to include("irb_approved" => true, "head_approved" => true, "contract_signed" => true)
      expect(inertia.props[:manage]["values"]).to include("site_code" => "06", "head_approved" => true)
      enrolling = inertia.props[:manage][:transitions].find { _1["to"] == "enrolling" }
      expect(enrolling).to include("ready" => false, "reason_required" => false) # 足りないもの（責任医師）を示す
      expect(enrolling["message"]).to include("責任医師")
      expect(inertia.props[:manage][:transitions].find { _1["to"] == "cancelled" }).to include("reason_required" => true) # 中止
      post study_site_status_path(study.id, ss.id), params: { lock_version: ss.lock_version, to: "enrolling" }
      expect(response).to redirect_to(study_site_path(study.id, ss.id)) # 失敗は元の画面へ
      expect(flash[:alert]).to include("責任医師")

      pi!(study, ss.site_id)
      post study_site_status_path(study.id, ss.id), params: { lock_version: ss.lock_version, to: "enrolling" }
      expect(response).to redirect_to(study_site_path(study.id, ss.id))
      ss = study_site(study, "06")
      expect(ss.status).to eq("enrolling")

      patch study_site_path(study.id, ss.id), params: { lock_version: ss.lock_version, site_code: "07", timezone: "Asia/Tokyo" }
      expect(response).to redirect_to(study_site_path(study.id, ss.id))
      expect(flash[:alert]).to include("準備中のときだけ")
      patch study_site_path(study.id, ss.id), params: { lock_version: ss.lock_version, site_code: "06", head_approved: "false",
                                                        timezone: "Asia/Tokyo" }
      expect(flash[:alert]).to include("実施医療機関の長の許可の確認を外せません")
      patch study_site_path(study.id, ss.id), params: { lock_version: ss.lock_version - 1, site_code: "06", timezone: "Asia/Seoul" }
      expect(response).to redirect_to(study_site_path(study.id, ss.id))
      expect(flash[:alert]).to be_present
      expect(study_site(study, "06")).to have_attributes(head_approved: true, timezone: "Asia/Tokyo")
      expect(audit_events(study.id).map(&:action)).to include("study_site.add", "study_site.update", "study_site.status_change")

      get study_sites_path(study.id)
      expect(inertia.props[:sites].find { _1["site_code"] == "06" }).to include("irb_approved" => true, "head_approved" => true)
    end

    it "詳細の画面の状態の変更も、登録再開・終了だけ理由が要る", urs: %w[URS-SITE-002 URS-AUD-002] do
      setup_sites!
      ss = study_site(study, "01")
      apply_bulk!(web_ctx(manager), study, [ { "site" => "01", "contract_signed" => true } ])
      pi!(study, ss.site_id)
      sign_in(manager)
      post study_site_status_path(study.id, ss.id), params: { lock_version: study_site(study, "01").lock_version, to: "enrolling" }
      post study_site_status_path(study.id, ss.id), params: { lock_version: study_site(study, "01").lock_version, to: "enrollment_closed" }
      expect(study_site(study, "01").status).to eq("enrollment_closed")

      get study_site_path(study.id, ss.id)
      expect(inertia.props[:manage][:transitions].map { [ _1["to"], _1["reason_required"] ] })
        .to contain_exactly([ "enrolling", true ], [ "closed", true ])
      post study_site_status_path(study.id, ss.id), params: { lock_version: study_site(study, "01").lock_version, to: "enrolling" }
      expect(flash[:alert]).to include("変更の理由")
      expect(study_site(study, "01").status).to eq("enrollment_closed")
      post study_site_status_path(study.id, ss.id), params: { lock_version: study_site(study, "01").lock_version, to: "enrolling",
                                                              reason: "登録の再開の依頼" }
      expect(study_site(study, "01").status).to eq("enrolling")
    end

    it "study.read だけでは追加・変更できない（403）", urs: "URS-USR-002" do
      setup_sites!
      reader = site_manager!(study, permissions: %w[study.read])
      sign_in(reader)
      get new_study_site_path(study.id)
      expect(response).to have_http_status(:forbidden)
      ss = study_site(study, "01")
      post study_site_status_path(study.id, ss.id), params: { lock_version: ss.lock_version, to: "closed", reason: "中止のため" }
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "一覧の入力の形（確認の印と状態。2026-12-16）" do
    it "変えた行を一括取り込みと同じ確かめの画面に出し（何も書かない）、理由の要る行があれば理由を入れて反映する。経路は list",
       urs: %w[URS-SITE-003 URS-SITE-004] do
      setup_sites!
      sign_in(manager)
      get study_sites_path(study.id)
      expect(inertia.props[:urls][:list_edit]).to eq(plan_site_list_edit_path(study.id))
      expect(inertia.props[:sites].first["edit"]).to eq(
        "checks" => true, "statuses" => [ { "value" => "pending", "label" => "準備中" }, { "value" => "enrolling", "label" => "登録中" },
                                          { "value" => "cancelled", "label" => "中止" } ]
      )
      s1 = study_site(study, "01")
      s2 = study_site(study, "02")
      rows = [ { id: s1.id, contract_signed: true, name_ja: "変えない", site_code: "09" }, { id: s2.id, status: "cancelled" } ]
      post plan_site_list_edit_path(study.id), params: { rows: }, as: :json
      expect(response).to have_http_status(:ok)
      expect(inertia.component).to eq("SiteImports/Plan")
      expect(plan_value(:info)).to be_nil
      expect(plan_value(:reason_required)).to be(true)
      expect(plan_value(:urls)).to eq("apply" => site_list_edit_path(study.id), "back" => study_sites_path(study.id))
      expect(plan_value(:plan)[:changes].map { _1["path"] }).to eq([ "sites/01", "sites/02/status" ])
      expect(study_site(study, "01").contract_signed).to be(false) # plan は何も書かない

      params = { token: plan_value(:token), plan_digest: plan_value(:plan_digest) }
      post site_list_edit_path(study.id), params: params # 理由がなければ反映しない
      expect(response).to have_http_status(:unprocessable_content)
      expect(inertia.component).to eq("SiteImports/Plan")
      expect(study_site(study, "02").status).to eq("pending")

      post site_list_edit_path(study.id), params: params.merge(change_reason: "参加の取りやめの連絡")
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(flash[:notice]).to include("施設一覧の入力を反映しました")
      expect(study_site(study, "01")).to have_attributes(contract_signed: true, name_ja: "架空第一病院", site_code: "01")
      expect(study_site(study, "02").status).to eq("cancelled")
      bulk = audit_events(study.id).find { _1.action == "site_bulk.apply" && _1.new_value["kind"] == "list" }
      expect(bulk.reason).to eq("参加の取りやめの連絡")

      get study_sites_path(study.id) # 中止の施設は確認の印を変えられず、準備中に戻すだけ
      expect(inertia.props[:sites].last["edit"]).to eq("checks" => false, "statuses" => [ { "value" => "cancelled", "label" => "中止" },
                                                                                       { "value" => "pending", "label" => "準備中" } ])
    end

    it "エラーは施設番号で示す。一覧にない施設・ほかの試験の施設・同じ施設の 2 行・空の入力・ほかの試験の値は受け取らない",
       urs: %w[URS-SITE-003 URS-USR-002] do
      setup_sites!
      s1 = study_site(study, "01")
      s2 = study_site(study, "02")
      sign_in(manager)
      post plan_site_list_edit_path(study.id), params: { rows: [ { id: s2.id, status: "closed" }, { id: s1.id, irb_approved: "TRUE" } ] },
                                               as: :json
      expect(plan_value(:applicable)).to be(false)
      expect(plan_value(:plan)[:errors].map { _1["path"] }).to contain_exactly("施設 02 status", "施設 01 irb_approved")

      other = create_study!
      apply_bulk!(web_ctx(site_manager!(other)), other, [ { "site" => "01", "name" => { "ja" => "架空別試験病院" } } ])
      [ [ { id: study_site(other, "01").id, irb_approved: true } ], [ { id: s1.id, irb_approved: false }, { id: s1.id, head_approved: false } ],
        [], [ { id: 0, irb_approved: true } ] ].each do |bad|
        post plan_site_list_edit_path(study.id), params: { rows: bad }, as: :json
        expect(response).to redirect_to(study_sites_path(study.id))
        expect(flash[:alert]).to eq(I18n.t("sites.list_edit.invalid"))
      end
      expect(study_site(other, "01").irb_approved).to be(false)

      local = site_user!(study, s1.site_id, permissions: %w[study.read site.manage]) # 施設を限った付与では見える施設だけ
      sign_in(local)
      post plan_site_list_edit_path(study.id), params: { rows: [ { id: s2.id, irb_approved: true } ] }, as: :json
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(flash[:alert]).to eq(I18n.t("sites.list_edit.invalid"))

      cookies[Identity::Settings.session_cookie] = start_session!(manager) # 2 回目のログイン（認証アプリは登録済み）
      post plan_site_list_edit_path(study.id), params: { rows: [ { id: s1.id, contract_signed: true } ] }, as: :json
      verifier = Rails.application.message_verifier(:site_list_edit)
      forged = verifier.generate(verifier.verified(plan_value(:token), purpose: :site_list_edit).merge("study" => other.id),
                                 purpose: :site_list_edit)
      post site_list_edit_path(study.id), params: { token: forged, plan_digest: plan_value(:plan_digest) }
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(flash[:alert]).to eq(I18n.t("sites.list_edit.expired"))
      import_token = Rails.application.message_verifier(:site_import).generate({ "study" => study.id, "rows" => [] }, purpose: :site_import)
      post site_list_edit_path(study.id), params: { token: import_token, plan_digest: plan_value(:plan_digest) } # 取り込みの値は使えない
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(flash[:alert]).to eq(I18n.t("sites.list_edit.expired"))
      get "/studies/#{study.id}/sites/list_edit/plan" # 確かめの画面の再読み込みは一覧へ
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(study_site(study, "01").contract_signed).to be(false)
    end

    it "study.read だけでは入力の形を出さず、確かめも反映もできない（403）", urs: "URS-USR-002" do
      setup_sites!
      reader = site_manager!(study, permissions: %w[study.read])
      sign_in(reader)
      get study_sites_path(study.id)
      expect(inertia.props[:urls][:list_edit]).to be_nil
      expect(inertia.props[:sites].map { _1["edit"] }).to eq([ nil, nil ])
      post plan_site_list_edit_path(study.id), params: { rows: [ { id: study_site(study, "01").id, contract_signed: true } ] }, as: :json
      expect(response).to have_http_status(:forbidden)
      post site_list_edit_path(study.id), params: { token: "x", plan_digest: "y" }
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "中止した施設（2026-12-16）" do
    it "詳細は準備中に戻す（理由が要る）だけを出し、属性の欄を出さない。施設の選択肢（招待・出力・症例・クエリ）には出さない",
       urs: %w[URS-SITE-002] do
      setup_sites!
      user = site_manager!(study, permissions: %w[study.read site.manage user.manage export.blinded data.view query.read])
      ss = study_site(study, "02")
      grant!(create_user!, create_role!(study, code: "CRC_X", permissions: %w[data.entry], site_scoped: true), site_id: ss.site_id)
      sign_in(user)
      post study_site_status_path(study.id, ss.id), params: { lock_version: ss.lock_version, to: "cancelled", reason: "参加の取りやめの連絡" }
      expect(study_site(study, "02").status).to eq("cancelled")

      get study_site_path(study.id, ss.id)
      expect(inertia.props).to include(cancelled: true, closed: false)
      expect(inertia.props[:manage]).to include("editable" => false)
      expect(inertia.props[:manage][:transitions].map { [ _1["to"], _1["reason_required"] ] }).to eq([ [ "pending", true ] ])
      get study_sites_path(study.id)
      expect(inertia.props[:sites].map { [ _1["site_code"], _1["status_code"] ] }).to eq([ %w[01 pending], %w[02 cancelled] ])

      get study_members_path(study.id)
      expect(inertia.props[:sites].map { _1[:label] }).to eq([ "01 架空第一病院" ])
      expect(inertia.props[:members].map { _1["site"] }).to include("02 =架空第二病院") # 付与は残り、表示にも出す
      get exports_path(study.id)
      expect(inertia.props[:kinds].find { _1[:value] == "data" }[:sites].map { _1[:value] }).to eq([ "01" ])
      get subjects_path(study.id)
      expect(inertia.props[:sites].map { _1[:site_code] }).to eq([ "01" ])
      get queries_path(study.id)
      expect(inertia.props[:options][:sites].map { _1[:value] }).to eq([ "01" ])

      post study_site_status_path(study.id, ss.id), params: { lock_version: study_site(study, "02").lock_version, to: "pending", reason: "誤って中止にした" }
      expect(study_site(study, "02").status).to eq("pending")
      get exports_path(study.id)
      expect(inertia.props[:kinds].find { _1[:value] == "data" }[:sites].map { _1[:value] }).to eq(%w[01 02])
    end
  end

  describe "施設の削除（2026-12-18。DS-04 決定 11）" do
    def add_sites!
      apply_bulk!(web_ctx(manager), study, [ { "site" => "001", "institution_code" => "1510000001", "name" => { "ja" => "架空第一病院" } },
                                             { "site" => "002", "institution_code" => "1510000002", "name" => { "ja" => "架空取り違え病院" } } ])
    end

    def delete_site(site, reason: "施設を取り違えて追加したため", lock_version: site.lock_version)
      delete study_site_path(study.id, site.id), params: { lock_version:, reason: }
    end

    it "準備中で付与が一度もない施設は、詳細の画面で理由を入れて削除できる。消す前の値と理由は監査証跡に残り、" \
       "施設番号と医療機関コードは次の施設に使える", urs: %w[URS-SITE-001] do
      add_sites!
      sign_in(manager)
      ss = study_site(study, "002")
      # 1 回直して lock_version を 1 にする（詳細の画面が今の lock_version を渡すことを確かめる）
      expect(Sites::UpdateStudySite.call(web_ctx(manager), study: study.id, study_site: ss.id, lock_version: ss.lock_version,
                                                           attrs: { name_en: "Mistaken Hospital" })).to be_success
      ss = study_site(study, "002")
      expect(ss.lock_version).to eq(1)
      get study_site_path(study.id, ss.id)
      expect(inertia.props[:manage][:delete]).to eq("url" => study_site_path(study.id, ss.id), "lock_version" => ss.lock_version, "blocked" => nil)

      delete_site(ss, reason: "取り違え") # 4 文字（5 文字から）
      expect(flash[:alert]).to eq(I18n.t("errors.codes.REASON_REQUIRED"))
      delete_site(ss, lock_version: ss.lock_version + 1)
      expect(flash[:alert]).to eq(I18n.t("errors.codes.STALE_OBJECT"))
      expect(response).to redirect_to(study_site_path(study.id, ss.id))
      expect(study_site(study, "002")).to be_present

      delete_site(ss)
      expect(response).to redirect_to(study_sites_path(study.id))
      expect(flash[:notice]).to eq("施設 002 を削除しました。")
      expect(study_site(study, "002")).to be_nil
      ev = audit_events(study.id).last
      expect(ev).to have_attributes(action: "study_site.delete", target_ref: "002", reason: "施設を取り違えて追加したため")
      expect(ev.old_value).to include("site_code" => "002", "institution_code" => "1510000002", "name_ja" => "架空取り違え病院",
                                      "name_en" => "Mistaken Hospital", "status" => "pending", "irb_approved" => false, "timezone" => "Asia/Tokyo")

      get new_study_site_path(study.id)
      expect(inertia.props[:next_site_code]).to eq("002")
      post study_sites_path(study.id), params: { name_ja: "架空正しい病院", institution_code: "1510000002", irb_approved: "0",
                                                head_approved: "0", contract_signed: "0" }
      expect(study_site(study, "002")).to have_attributes(name_ja: "架空正しい病院", institution_code: "1510000002")
      expect(study_site(study, "002").id).not_to eq(ss.id)
    end

    it "付与の記録（取り消した付与も）がある施設・準備中でない施設は削除できず、詳細の画面に理由を出す。site.manage がなければ 403",
       urs: %w[URS-SITE-001] do
      add_sites!
      sign_in(manager)
      s1 = study_site(study, "001")
      revoke!(grant!(create_user!, create_role!(study, code: "CRC_X", permissions: %w[data.entry], site_scoped: true), site_id: s1.site_id))
      get study_site_path(study.id, s1.id)
      expect(inertia.props[:manage][:delete]["blocked"]).to eq(I18n.t("sites.delete.blocked.assigned"))
      delete_site(s1)
      expect(flash[:alert]).to eq(I18n.t("sites.delete.blocked.assigned"))
      expect(study_site(study, "001")).to be_present

      s2 = study_site(study, "002")
      post study_site_status_path(study.id, s2.id), params: { lock_version: s2.lock_version, to: "cancelled", reason: "参加の取りやめの連絡" }
      s2 = study_site(study, "002")
      get study_site_path(study.id, s2.id)
      expect(inertia.props[:manage]).to include("delete" => nil)
      delete_site(s2)
      expect(flash[:alert]).to eq(I18n.t("sites.delete.blocked.not_pending"))
      expect(study_site(study, "002")).to have_attributes(status: "cancelled")

      sign_in(site_manager!(study, permissions: %w[study.read]))
      delete_site(s2)
      expect(response).to have_http_status(:forbidden)
    end

    it "一括取り込み・MCP の経路では削除できない（DB のトリガが画面の人の操作だけにする）。サービスも site.manage を確かめる" do
      add_sites!
      ss = study_site(study, "002")
      call = ->(ctx) { Sites::DeleteStudySite.call(ctx, study: study.id, study_site: ss.id, lock_version: ss.lock_version, reason: "施設を取り違えて追加したため") }
      result = call.(mcp_ctx(manager))
      expect(result).to have_attributes(code: :PERMISSION_DENIED)
      expect(result.message).to include("画面")
      # DB のトリガ（「施設の削除には … が要ります」）より先に、サービスが権限を確かめる
      expect(call.(web_ctx(site_manager!(study, permissions: %w[study.read])))).to have_attributes(code: :PERMISSION_DENIED,
                                                                                                  message: I18n.t("errors.codes.PERMISSION_DENIED"))
      expect(study_site(study, "002")).to be_present
    end
  end

  describe "施設名・医療機関コード（施設は試験ごとに持つ。2026-12-16）" do
    it "追加の画面は次の施設番号を示す。詳細の画面で施設名・英語名・医療機関コードを変えられ、空にすると S＋6 桁に戻す。" \
       "S で始まる数字・ほかの施設のコード・空の施設名は不可", urs: %w[URS-SITE-001 URS-SITE-003] do
      setup_sites!
      sign_in(manager)
      get new_study_site_path(study.id)
      expect(inertia.props[:next_site_code]).to eq("003")

      ss = study_site(study, "01")
      get study_site_path(study.id, ss.id)
      expect(inertia.props[:site]).to include("name" => "架空第一病院", "institution_code" => "1510000001")
      expect(inertia.props[:manage]["values"]).to include("name_ja" => "架空第一病院", "name_en" => "", "institution_code" => "1510000001")
      edit = ->(site, **attrs) { patch study_site_path(study.id, site.id), params: { lock_version: site.lock_version, timezone: "Asia/Tokyo", **attrs } }
      edit.call(ss, name_ja: "架空第一総合病院", name_en: "First General Hospital", institution_code: "")
      expect(flash[:notice]).to be_present
      ss = study_site(study, "01")
      expect(ss).to have_attributes(name_ja: "架空第一総合病院", name_en: "First General Hospital", institution_code: format("S%06d", ss.id))
      ev = audit_events(study.id).last
      expect(ev).to have_attributes(action: "study_site.update", target_ref: "01")
      expect(ev.old_value).to eq("institution_code" => "1510000001", "name_ja" => "架空第一病院", "name_en" => nil)

      edit.call(ss, institution_code: "S0000000")
      expect(flash[:alert]).to include(I18n.t("sites.plan.institution_auto", value: "S0000000"))
      edit.call(ss, institution_code: "131-0000 1")
      expect(flash[:alert]).to include(I18n.t("sites.plan.format.institution_code", value: "131-0000 1"))
      edit.call(ss, name_ja: " ")
      expect(flash[:alert]).to include("施設名")
      edit.call(ss, institution_code: "1510000009")
      other = study_site(study, "02")
      edit.call(other, institution_code: "1510000009")
      expect(flash[:alert]).to include("1510000009", "01")
      expect(study_site(study, "02").institution_code).to eq(format("S%06d", other.id))
      expect(study_site(study, "01")).to have_attributes(institution_code: "1510000009", name_ja: "架空第一総合病院")
    end
  end

  describe "申請" do
    it "一覧・内容を表示し、site.manage を持つ人（申請した本人も可）が確かめて反映する", urs: "URS-MCP-004" do
      requester = site_manager!(study)
      rows = [ { "site" => "09", "name" => { "ja" => "架空申請病院" } } ]
      ctx = web_ctx(requester)
      cr = Sites::RequestBulk.call(ctx, study: study.id, rows:, change_reason: "施設の追加の申請",
                                        plan_digest: bulk_plan(ctx, study, rows).digest).value

      sign_in(alert_receiver!(study)) # 試験の管理者への知らせ（alert.receive）だけでは施設の一括を決められない
      get change_request_path(study.id, cr.id)
      expect(inertia.props[:actions]).to be_empty
      post decide_change_request_path(study.id, cr.id, "approve")
      expect(flash[:alert]).to be_present

      sign_in(requester)
      get change_requests_path(study.id)
      expect(inertia.props[:requests].map { [ _1["label"], _1["status"] ] }).to eq([ [ cr.label, "承認待ち" ] ])
      get change_request_path(study.id, cr.id)
      expect(inertia.props[:request]["requester"]).to start_with("#{requester.display_name}（画面・人） ")
      expect(inertia.props[:plan][:changes].map { _1["summary"] }.join).to include("架空申請病院")
      expect(inertia.props[:actions].keys).to eq(%w[approve reject withdraw])
      expect(inertia.props[:actions]["approve"]["label"]).to eq("内容を確かめて反映する")
      post decide_change_request_path(study.id, cr.id, "approve"), params: { comment: "" }
      expect(response).to redirect_to(change_request_path(study.id, cr.id))
      expect(study_site(study, "09")).to be_present
      get change_request_path(study.id, cr.id)
      expect(inertia.props[:request]).to include("status_code" => "approved")
      expect(inertia.props[:actions]).to be_empty
    end
  end
end
