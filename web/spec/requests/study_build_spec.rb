# frozen_string_literal: true

require "rails_helper"

# 試験定義の構築の画面（DS-03 11 章）: 試験の作成、spec の取り込み（plan → 適用）、版の一覧・詳細・書き出し、
# レビュー、プロトコル原本、CRF ライブラリ
RSpec.describe "試験定義の構築の画面", type: :request do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:lead) { reviewer!(study) }
  let(:yaml) { sample_yaml(study.oid) }

  before { https! }

  def sign_in(user)
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  # plan の画面が適用のときに送り返す値
  def plan_form = inertia.props[:form]

  # 画面で plan を確かめて適用する（ブラウザと同じく改行は CRLF で送る）
  def import!(spec_yaml, reason: "プロトコル 1.0 からの作成", base: nil)
    post plan_spec_import_path(study.id), params: { spec_yaml:, change_reason: reason.gsub("\n", "\r\n"),
                                                    source_documents: "プロトコル 1.0\r\nSoA 表", base_revision: base }
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("SpecImports/Plan")
    post spec_import_path(study.id), params: plan_form.slice(*%w[spec_yaml_b64 base_revision change_reason source_documents plan_digest])
  end

  describe "試験の作成" do
    let(:creator) { create_user! }

    it "全体の study.create があれば作れる。なければ 403", urs: "URS-USR-003" do
      sign_in(creator)
      get new_study_path
      expect(response).to have_http_status(:forbidden)

      grant!(creator, create_global_role!(code: "STUDY_ADMIN", permissions: %w[study.create]), study: nil)
      get new_study_path
      expect(response).to have_http_status(:ok)
      expect(inertia.props[:uat_sites]).to include("T01〜T03") # 本番環境のほかでは UAT 用の施設も作ると示す（DS-04 3.1）
      expect(inertia.props[:production]).to be_nil
      lead_user = create_user!
      post studies_path, params: { oid: "WEB-#{SecureRandom.alphanumeric(5).upcase}", name_ja: "画面から作る試験", regulatory_category: "gcp",
                                   blinding: "open", retention_years: "10", dm_login: dm.login, lead_login: lead_user.login,
                                   reason: "新規の受託" }
      expect(response).to redirect_to(root_path)
      post studies_path, params: { oid: "WEB-X1", name_ja: "同じ人", regulatory_category: "gcp", blinding: "open",
                                   retention_years: "10", dm_login: dm.login, lead_login: dm.login }
      expect(response).to redirect_to(new_study_path) # 失敗は元の画面へ（入力は画面に残る）
      expect(flash[:alert]).to be_present
    end

    it "本番環境の作成の画面には UAT 用の施設の説明を出さない（2026-12-16）" do
      sign_in(creator)
      grant!(creator, create_global_role!(code: "STUDY_ADMIN", permissions: %w[study.create]), study: nil)
      with_edc_env("production") { get new_study_path }
      expect(response).to have_http_status(:ok)
      expect(inertia.props[:uat_sites]).to be_nil
      expect(inertia.props[:production]).to eq(I18n.t("studies.new.production"))
    end

    # 段階 18（2026-12-19 のユーザーの決定「本番でも試験の作成の画面」）: 本番環境の管理者権限 STUDY_CREATOR で、同じ画面から作る
    it "本番環境では、試験の作成（本番環境）STUDY_CREATOR を持つ人が試験の枠と最初の DM・LEAD_DM を作る（UAT 用の施設なし）",
       urs: "URS-USR-003" do
      lead_user = create_user!
      oid = "PRD-#{SecureRandom.alphanumeric(5).upcase}"
      sign_in(creator)
      with_edc_env("production") do
        roles = sync_global_roles!
        expect(roles).not_to include("STUDY_ADMIN", "LIBRARY_MGR")
        grant!(creator, roles.fetch("STUDY_CREATOR"), study: nil)
        get root_path
        expect(inertia.props[:urls][:new_study]).to eq(new_study_path)
        post studies_path, params: { oid:, name_ja: "本番環境の試験", regulatory_category: "gcp", blinding: "double", retention_years: "15",
                                     dm_login: dm.login, lead_login: lead_user.login, reason: "UAT の試験の本番環境" }
      end
      expect(response).to redirect_to(root_path)
      study_id = Release::ImportPackage.study_id_for(oid)
      setup_scope([ study_id ]) do
        expect(StudySite.where(study_id:).count).to eq(0)
        expect(RoleAssignment.where(study_id:, revoked_at: nil).map { [ _1.user_id, Role.find(_1.role_id).code ] })
          .to contain_exactly([ dm.id, "DM" ], [ lead_user.id, "LEAD_DM" ])
      end
    end
  end

  describe "試験の画面" do
    it "ロールの表は、権限を区分ごとに日本語の説明で並べ、試験の権限をすべて行にする（全体の権限は出さない）", urs: "URS-USR-003" do
      create_role!(study, code: "CRC", permissions: %w[study.read data.view data.entry], site_scoped: true)
      create_role!(study, code: "RAND_MGR", permissions: %w[study.read rand.unblinded_view])
      create_role!(study, code: "OLD", permissions: %w[study.read], active: false)
      sign_in(dm)
      get study_path(study.id)
      expect(inertia.component).to eq("Studies/Show")
      # 状態は文字と、色のバッジのためのコード（段階 24-4）
      expect(inertia.props[:study]).to include("status" => I18n.t("studies.statuses.#{study.status}", locale: :ja), "status_code" => study.status)
      groups = inertia.props[:permission_groups]
      expect(groups.map { _1["key"] }).to eq(%w[data query sign export rand build manage])
      expect(groups.first).to include("label" => "データ")
      expect(groups.first["permissions"].first).to eq("code" => "study.read", "label" => "試験の情報・定義を見る")
      rows = groups.flat_map { |g| g["permissions"].map { _1["code"] } }
      expect(rows).to match_array(Access::Rules.permissions.reject { |_, scope| scope == "global" }.keys)
      roles = inertia.props[:roles]
      expect(roles.flat_map { _1["permissions"] } - rows).to eq([]) # 持つ権限はすべて表に出る
      expect(roles.map { _1["code"] }).to eq(%w[CRC RAND_MGR OLD DM]) # 作った順
      expect(roles.find { _1["code"] == "CRC" }).to include("permissions" => %w[study.read data.view data.entry], "flags" => [ "施設単位" ])
      expect(roles.find { _1["code"] == "RAND_MGR" }["flags"]).to eq([ "非盲検" ])
      expect(roles.find { _1["code"] == "OLD" }).to include("active" => false, "flags" => [ "使用終了" ])
    end
  end

  describe "spec の取り込み" do
    it "plan（差分・検査）を確かめてから適用し、版の画面に移る", urs: %w[URS-REL-002 URS-CRF-008] do
      sign_in(dm)
      get new_spec_import_path(study.id)
      expect(response).to have_http_status(:ok)

      import!(yaml)
      expect(response).to redirect_to(study_version_path(study.id, "r1"))
      version = read_scope(study) { StudyVersion.latest_draft(study.id) }
      expect(version).to have_attributes(seq: 1, change_reason: "プロトコル 1.0 からの作成", source_documents: [ "プロトコル 1.0", "SoA 表" ])
      expect(version.spec_yaml).to eq(yaml)

      follow_redirect!
      expect(inertia.component).to eq("StudyVersions/Show")
      expect(inertia.props[:elements][:rows].map { _1["key"] }).to eq([ "item:AE.AEIRR" ])
    end

    it "改行を含む変更理由でも、確かめた plan と適用の計算がずれない" do
      sign_in(dm)
      import!(yaml, reason: "プロトコル 1.0 からの作成\n（第 2 回の打合せの結果）")
      expect(response).to redirect_to(study_version_path(study.id, "r1"))
    end

    it "警告は今回の取り込みで増えたものと前の改訂からあるものに分けて示す（情報は出さない）" do
      sign_in(dm)
      import!(yaml)
      no_source = mutate_yaml(yaml) { |s| s["forms"].find { _1["oid"] == "VS" }.delete("source") }
      post plan_spec_import_path(study.id), params: { spec_yaml: no_source, change_reason: "VS の出典を外す", base_revision: 1 }
      warnings = inertia.props[:plan][:warnings]
      expect(warnings).to include("base" => true, "new" => [ { "path" => "forms/VS", "message" => "出典（source）がありません（URS-PRT-003）" } ])
      expect(warnings["existing"]).not_to be_empty
      expect(warnings["existing"].map { _1["message"] }).not_to include(a_string_starting_with("OK"))
    end

    it "エラーのある spec は plan にエラーを示し、適用しない" do
      sign_in(dm)
      post plan_spec_import_path(study.id), params: { spec_yaml: yaml.sub("blinding: double_blind", "blinding: open"),
                                                      change_reason: "プロトコル 1.0 からの作成" }
      expect(response).to have_http_status(:ok)
      expect(inertia.props[:plan]).to include(applicable: false)
      expect(inertia.props[:plan][:errors].map { "#{_1['path']} #{_1['message']}" }.join("
")).to include("study.blinding")
      post spec_import_path(study.id), params: plan_form.slice(*%w[spec_yaml_b64 change_reason plan_digest])
      expect(response).to have_http_status(:unprocessable_content)
      expect(inertia.component).to eq("SpecImports/Plan") # 計算し直した plan を示す
      expect(inertia.flash[:alert]).to be_present
      expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(0)
    end

    it "YAML がなければ入力の画面に戻る。spec.define がなければ 403、試験に付与がなければ 404" do
      sign_in(dm)
      post plan_spec_import_path(study.id), params: { change_reason: "プロトコル 1.0 からの作成" }
      expect(response).to redirect_to(new_spec_import_path(study.id)) # 入力は画面に残る
      expect(flash[:alert]).to eq(I18n.t("study_build.import.no_yaml"))
      get "/studies/#{study.id}/import/plan" # plan の画面の再読み込みは入力の画面へ
      expect(response).to redirect_to(new_spec_import_path(study.id))

      sign_in(lead)
      get new_spec_import_path(study.id)
      expect(response).to have_http_status(:forbidden)
      sign_in(create_user!)
      get new_spec_import_path(study.id)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "版の一覧・詳細・書き出し・レビュー" do
    before { apply_spec!(web_ctx(dm), study, yaml, sources: [ "=HYPERLINK(\"x\")" ]) }

    it "適用時の警告は情報を出さず、AI 生成要素のレビューの警告は未レビューの AI 支援要素が残る下書きだけに出す（DS-03 決定 14）" do
      lead # 展開の準備のレビューが作るロールより先に作る
      sign_in(lead)
      get study_version_path(study.id, "r1")
      draft = inertia.props[:version][:warnings]
      expect(draft).to include({ "path" => "origin", "message" => a_string_ending_with("EDC で人のレビューが済むまで UAT に展開できません（URS-PRT-005）") })
      expect(draft.map { _1["message"] }).not_to include(a_string_starting_with("OK"))

      # レビューが済んで UAT に展開すると、下書きにも UAT 版にも出さない（写しでなく今のレビューの状態で決める）
      requester = builder!(study, permissions: %w[study.read release.request], code: "STAT")
      uat = deploy_uat!(requester, study, read_scope(study) { StudyVersion.latest_draft(study.id) })
      get study_version_path(study.id, "r1")
      reviewed = inertia.props[:version][:warnings]
      expect(reviewed).not_to be_empty
      expect(reviewed).to eq(draft.reject { _1["path"] == "origin" })
      get study_version_path(study.id, uat.label)
      expect(inertia.props[:version][:warnings]).to eq(reviewed)
    end

    it "一覧は HTML と CSV（BOM 付き、式の注入の対策）。spec YAML は受け取った原文のまま書き出す", urs: %w[URS-REL-006 URS-CRF-008] do
      sign_in(lead)
      get study_versions_path(study.id)
      expect(response).to have_http_status(:ok)
      expect(inertia.props[:versions].map { [ _1["label"], _1["unreviewed"] ] }).to eq([ [ "r1", 1 ] ])

      get study_versions_path(study.id, format: :csv)
      expect(response.media_type).to eq("text/csv")
      body = response.body.force_encoding(Encoding::UTF_8)
      expect(body).to start_with("\u{FEFF}version,kind,created_at_utc")
      expect(body.lines[1]).to include("r1,draft,").and include(%(,"'=HYPERLINK(""x"")",)) # 式の前に ' を付け、" を含むので引用符で囲む
      expect(body.lines[1].chomp.split(",").last).to eq("1") # 未レビューの要素の数

      get export_study_version_path(study.id, "r1")
      expect(response.body.force_encoding(Encoding::UTF_8)).to eq(yaml)
      expect(response.headers["Content-Disposition"]).to include("#{study.oid}_spec_r1.yaml")

      get study_version_path(study.id, "r9")
      expect(response).to have_http_status(:not_found)
    end

    it "版の詳細はビューアーの表と、前の改訂との読める差分を出す（DS-03 決定 7）", urs: %w[URS-CRF-008 URS-REL-002] do
      revised = yaml.sub('derivation: "age(DM.BRTHDAT, IC.DSSTDAT)"', 'derivation: "age(DM.BRTHDAT, IC.DSSTDAT) + 1"')
      apply_spec!(web_ctx(dm), study, revised, base: 1, reason: "年齢の計算の変更")
      sign_in(lead)
      get study_version_path(study.id, "r1")
      expect(inertia.props[:has_base]).to be(false)
      expect(inertia.props[:viewer][:changes]).to eq([])

      get study_version_path(study.id, "r2")
      viewer = inertia.props[:viewer]
      expect(inertia.props[:has_base]).to be(true)
      expect(viewer[:forms].map { _1["oid"] }).to include("IC", "DM", "AE")
      expect(viewer[:events].find { _1["oid"] == "SCR" }["forms"].map { _1["oid"] }).to eq(%w[IC DM IE VS ECOG])
      expect(viewer[:checks].find { _1["oid"] == "EC.DM.001" }.dig("assert", "text")).to eq("「年齢（同意取得時）」 ≥ 18")
      change = viewer[:changes].sole
      expect(change).to include("key" => "item:DM.AGE", "op" => "change", "migration" => "再チェック")
      expect(change["details"].sole).to include("attr" => "自動計算", "expression" => true)
      expect(change["details"].sole.dig("after", "raw")).to eq("age(DM.BRTHDAT, IC.DSSTDAT) + 1")
    end

    it "版の詳細のタブから要素ごとに承認する。失敗も成功もタブへ戻り、その要素を開く", urs: "URS-PRT-005" do
      sign_in(lead)
      get study_version_path(study.id, "r1")
      expect(inertia.props[:review]).to include(can_review: true, latest: true, latest_label: "r1")
      row = inertia.props[:elements][:rows].sole
      # 前にレビューした内容も AI が変える前の内容もない（追加）ので、今の内容のすべての属性を出す
      expect(row).to include("key" => "item:AE.AEIRR", "name" => "AEIRR インフュージョンリアクション", "kind" => "項目", "shape" => "add",
                             "state" => "unreviewed", "state_label" => "未レビュー", "own" => false, "all" => [])
      expect(row["rows"]).to include({ "attr" => "コードリスト", "expression" => false, "before" => "-", "after" => "CL.NY" })

      post spec_review_path(study.id, "r1"), params: { keys: [ "item:AE.AEIRR" ], comment: "出典と照合済み" }
      expect(response).to redirect_to(study_version_path(study.id, "r1", tab: "elements", element: "item:AE.AEIRR"))
      expect(flash[:notice]).to eq(I18n.t("study_build.review.approved"))
      get study_version_path(study.id, "r1", tab: "elements", element: "item:AE.AEIRR")
      expect(inertia.props[:open_element]).to eq("item:AE.AEIRR")
      expect(inertia.props[:elements][:rows].sole).to include("state" => "approved", "comment" => "出典と照合済み")
      expect(inertia.props[:elements][:rows].sole["decided"]).to start_with("#{lead.login}・")

      post spec_review_path(study.id, "r1"), params: { keys: [ "item:AE.AEIRR" ] }
      expect(response).to redirect_to(study_version_path(study.id, "r1", tab: "elements", element: "item:AE.AEIRR"))
      expect(flash[:alert]).to be_present
    end

    it "まとめて承認する。spec.review がなければ 403" do
      sign_in(dm)
      post spec_review_path(study.id, "r1"), params: { all: "1" }
      expect(response).to have_http_status(:forbidden)
      get study_version_path(study.id, "r1")
      expect(inertia.props[:review]).to include(can_review: false)

      sign_in(lead)
      post spec_review_path(study.id, "r1"), params: { all: "1", comment: "まとめて確認" }
      expect(response).to redirect_to(study_version_path(study.id, "r1", tab: "elements"))
      expect(flash[:notice]).to eq(I18n.t("study_build.review.approved_all"))
      expect(read_scope(study) { SpecReview.where(study_id: study.id).sole.comment }).to eq("まとめて確認")
    end
  end

  describe "AI の変更とレビュー（DS-03 8.3。2026-12-12 にクエリの AI 下書きの画面と同じ形に作り直した）" do
    before { apply_spec!(web_ctx(dm), study, yaml) }

    def rows = inertia.props[:elements][:rows]
    def row(key, history: false) = rows.find { _1["key"] == key && _1["history"] == history }

    let(:weight_check) do
      { "oid" => "EC.VS.004", "name" => { "ja" => "体重のソフトレンジ", "en" => "Weight soft range" }, "category" => "range",
        "target" => "VS.WEIGHT", "assert" => "VS.WEIGHT >= 30 and VS.WEIGHT <= 150",
        "message" => { "ja" => "体重が想定範囲外です。", "en" => "Weight is out of range." },
        "tests" => [ { "data" => { "VS.WEIGHT" => 60.0 }, "expect" => "pass" } ] }
    end

    it "AI の要素を読める名前で並べ、変えた改訂・人・経路と状態を出す。人の要素は一覧だけ", urs: "URS-PRT-005" do
      sign_in(lead)
      get study_version_path(study.id, "r1")
      list = inertia.props[:elements]
      expect(rows.sole).to include("key" => "item:AE.AEIRR", "group" => "AE 有害事象", "name" => "AEIRR インフュージョンリアクション",
                                   "op" => "create", "changed" => "r1 で #{dm.login} が画面で作成", "state" => "unreviewed",
                                   "history" => false, "authors" => dm.login)
      expect(list[:counts]).to eq("unreviewed" => 1, "approved" => 0, "rejected" => 0)
      expect(list[:human].find { _1["key"] == "item:DM.AGE" }).to include("group" => "DM 患者背景", "name" => "AGE 年齢（同意取得時）")
      expect(list[:human].find { _1["key"] == "form:DM" }["name"]).to eq("フォーム全体（名前・項目グループなど）")
      expect(list[:human].find { _1["key"] == "codelist:CL.NY" }["group"]).to eq("コードリスト")
    end

    it "MCP で人の要素を変えると AI の変更になり、「前」は人が作った内容になる" do
      revised = yaml.sub('derivation: "age(DM.BRTHDAT, IC.DSSTDAT)"', 'derivation: "age(DM.BRTHDAT, IC.DSSTDAT) + 1"')
      mcp_apply_spec!(dm, study, revised, base: 1, reason: "年齢の計算の変更")
      sign_in(lead)
      get study_version_path(study.id, "r2")
      age = row("item:DM.AGE")
      expect(age).to include("op" => "change", "op_label" => "変更", "shape" => "change", "changed" => "r2 で #{dm.login} が MCP で変更")
      expect(age["rows"].sole).to include("attr" => "自動計算", "expression" => true)
      expect(age["rows"].sole.dig("before", "raw")).to eq("age(DM.BRTHDAT, IC.DSSTDAT)")
      expect(age["rows"].sole.dig("after", "raw")).to eq("age(DM.BRTHDAT, IC.DSSTDAT) + 1")
      expect(age["all"].map { _1["attr"] }).to include("ラベル", "自動計算")
      expect(inertia.props[:elements][:human].map { _1["key"] }).not_to include("item:DM.AGE")
    end

    it "前にレビューで承認した要素を AI が変えると、「前」は承認した内容になる" do
      reviewed = yaml.sub("label: {ja: インフュージョンリアクション, en: Infusion-related Reaction}", "label: {ja: 輸注反応, en: Infusion-related Reaction}")
      sign_in(lead)
      post spec_review_path(study.id, "r1"), params: { all: "1" }
      mcp_apply_spec!(dm, study, reviewed, base: 1, reason: "ラベルの変更")
      get study_version_path(study.id, "r2")
      irr = row("item:AE.AEIRR")
      expect(irr).to include("name" => "AEIRR 輸注反応", "op" => "change", "state" => "unreviewed")
      expect(irr["rows"].sole).to include("attr" => "ラベル", "before" => "インフュージョンリアクション / Infusion-related Reaction",
                                          "after" => "輸注反応 / Infusion-related Reaction")
    end

    it "差し戻すと前の内容に戻した改訂を作り、その改訂のタブで差し戻しの記録を開く。古い改訂では操作できない", urs: "URS-PRT-005" do
      sign_in(lead)
      post spec_review_path(study.id, "r1"), params: { all: "1" }
      mcp_apply_spec!(dm, study, mutate_yaml(yaml) { _1["edit_checks"] << weight_check }, base: 1, reason: "体重のチェックを足す")
      get study_version_path(study.id, "r2")
      expect(row("check:EC.VS.004")).to include("state" => "unreviewed", "shape" => "add", "group" => "VS バイタルサイン")

      post reject_spec_review_path(study.id, "r2"), params: { key: "check:EC.VS.004", reason: "短い" }
      expect(response).to redirect_to(study_version_path(study.id, "r2", tab: "elements", element: "check:EC.VS.004"))
      expect(flash[:alert]).to be_present

      post reject_spec_review_path(study.id, "r2"), params: { key: "check:EC.VS.004", reason: "プロトコルにない範囲" }
      expect(response).to redirect_to(study_version_path(study.id, "r3", tab: "elements", element: "check:EC.VS.004"))
      expect(flash[:notice]).to eq(I18n.t("study_build.reject.done", label: "r3"))

      get study_version_path(study.id, "r3", tab: "elements", element: "check:EC.VS.004")
      history = row("check:EC.VS.004", history: true)
      expect(history).to include("state" => "rejected", "comment" => "プロトコルにない範囲", "rejected_in" => "r2", "reverted" => "r3",
                                 "link" => study_version_path(study.id, "r2", anchor: "elements"), "changed" => "r2 で差し戻し")
      expect(inertia.props[:elements][:counts]).to include("unreviewed" => 0, "rejected" => 1)
      expect(inertia.props[:viewer][:checks].map { _1["oid"] }).not_to include("EC.VS.004")

      # 差し戻した改訂では「差し戻し」。最新でないので操作はなく、最新の改訂へのリンク
      get study_version_path(study.id, "r2")
      expect(row("check:EC.VS.004")).to include("state" => "rejected", "reverted" => "r3")
      expect(inertia.props[:review]).to include(latest: false, latest_label: "r3",
                                                latest_url: study_version_path(study.id, "r3", anchor: "elements"))
      post spec_review_path(study.id, "r2"), params: { all: "1" }
      expect(flash[:alert]).to eq(I18n.t("study_build.review.not_latest", latest: "r3"))
    end

    it "未レビューの要素がある下書きは UAT に展開できない（DS-03 決定 14）" do
      requester = builder!(study, permissions: %w[study.read release.request], code: "STAT")
      sign_in(requester)
      get study_version_path(study.id, "r1")
      expect(inertia.props[:deploy][:blocked]).to eq(I18n.t("release.deploy_uat.unreviewed", count: 1))
      post deploy_uat_study_version_path(study.id, "r1"), params: { note: "UAT の確かめ" }
      expect(response).to redirect_to(study_version_path(study.id, "r1"))
      expect(flash[:alert]).to eq(I18n.t("release.deploy_uat.unreviewed", count: 1))
      expect(read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").count }).to eq(0)
    end
  end

  describe "フォームのプレビュー（DS-03 11 章。2026-12-13 のユーザーの選択）", urs: "URS-REL-003" do
    before { apply_spec!(web_ctx(dm), study, yaml) }

    it "版の詳細がプレビューの場所を渡し、入力画面と同じ形の定義・値での評価・チェックの判定を JSON で返す（保存しない）" do
      sign_in(lead) # 試験の study.read で足りる（spec.define は要らない）
      get study_version_path(study.id, "r1")
      expect(inertia.props[:urls][:preview]).to eq("#{study_version_path(study.id, 'r1')}/preview")

      get form_preview_path(study.id, "r1", "VS")
      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["form"]).to include("oid" => "VS", "version" => "r1")
      expect(body["form"]["groups"].first["items"].map { _1["oid"] }).to include("SYSBP", "DIABP")
      expect(body["checks"]).to eq(3)
      expect(body["logic"]).to include("hidden" => [], "input_errors" => {})

      rows = { "VS_MAIN" => [ { "key" => "1", "values" => { "SYSBP" => { "value" => "250" }, "DIABP" => { "value" => "500" } } } ] }
      post evaluate_form_preview_path(study.id, "r1", "VS"), params: { rows:, checks: false }, as: :json
      expect(response.parsed_body).not_to have_key("checks")
      expect(response.parsed_body["input_errors"].keys).to eq([ "VS_MAIN.1.DIABP" ])

      post evaluate_form_preview_path(study.id, "r1", "VS"), params: { rows:, checks: true }, as: :json
      results = response.parsed_body["checks"]
      expect(results.find { _1["oid"] == "EC.VS.001" }).to include("cell" => "VS_MAIN.1.SYSBP", "outcome" => "fail")
      expect(results.find { _1["oid"] == "EC.VS.003" }).to include("external" => [ "VS.WEIGHT@SCR" ])
      expect(read_scope(study) { [ StudyVersion.where(study_id: study.id).count, FormInstance.where(study_id: study.id).count ] }).to eq([ 1, 0 ])

      sign_in(builder!(study, permissions: %w[data.view], code: "CRC")) # 試験の利用者でも、試験を見る権限がなければ 403
      get form_preview_path(study.id, "r1", "VS")
      expect(response).to have_http_status(:forbidden)
      post evaluate_form_preview_path(study.id, "r1", "VS"), params: { rows: {} }, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "UAT 版でも出せる。知らない版・フォームは 404、試験の利用者でない人も 404（試験があることを見せない）" do
      requester = builder!(study, permissions: %w[study.read release.request], code: "STAT")
      uat = deploy_uat!(requester, study, read_scope(study) { StudyVersion.latest_draft(study.id) })
      sign_in(requester)
      get form_preview_path(study.id, uat.label, "AE")
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["form"]).to include("oid" => "AE", "version" => uat.label)

      get form_preview_path(study.id, "r9", "VS")
      expect(response).to have_http_status(:not_found)
      get form_preview_path(study.id, "r1", "NOPE")
      expect(response).to have_http_status(:not_found)

      sign_in(create_user!)
      get form_preview_path(study.id, "r1", "VS")
      expect(response).to have_http_status(:not_found)
      post evaluate_form_preview_path(study.id, "r1", "VS"), params: { rows: {} }, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "版の出力（DS-03 決定 11。2026-12-13 のユーザーの選択）", urs: %w[URS-PRT-004 URS-CRF-011 URS-CRF-012 URS-CRF-013] do
    before { apply_spec!(web_ctx(dm), study, yaml) }

    def sheet_rows(name)
      Tempfile.create([ "crf", ".xlsx" ]) do |f|
        f.binmode
        f.write(response.body)
        f.flush
        s = Roo::Excelx.new(f.path).sheet(name)
        (1..s.last_row).map { s.row(_1) }
      end
    end

    def disposition_name(name) = "filename*=UTF-8''#{ERB::Util.url_encode(name)}"

    it "CRF 仕様書（Excel）: Python 版と同じシートから SDTM の 2 列を外し、EDC の AI の変更のレビューの結果をレビュー結果の列に入れる", urs: "URS-PRT-004" do
      sign_in(lead) # 試験の study.read で足りる
      get study_version_path(study.id, "r1")
      expect(inertia.props[:urls]).to include(crf_spec: crf_spec_study_version_path(study.id, "r1"),
                                              crf_sample: crf_sample_study_version_path(study.id, "r1"))
      expect(inertia.props[:crf_forms]["blank"].map { _1["oid"] }).to eq(%w[IC DM IE VS ECOG DSEOT DSEOS SURV AE CM]) # 窓で選べるフォーム（spec の順）
      expect(inertia.props[:crf_forms]["blank"].first).to eq("oid" => "IC", "name" => "同意取得")

      get crf_spec_study_version_path(study.id, "r1")
      expect(response).to have_http_status(:ok)
      expect(sheet_rows("項目定義").then { |r| r.find { _1[3] == "AEIRR" }[r[0].index("レビュー結果")] }).to be_blank # 未レビューは空欄
      post spec_review_path(study.id, "r1"), params: { keys: [ "item:AE.AEIRR" ], comment: "出典と照合済み" }
      get crf_spec_study_version_path(study.id, "r1")
      expect(response.media_type).to eq("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      expect(response.headers["Content-Disposition"]).to include(disposition_name("#{study.oid}_CRF仕様書_r1.xlsx"))
      items = sheet_rows("項目定義")
      expect(items[0]).not_to include("SDTM 注釈")
      expect(items[0]).not_to include("EDC のレビュー") # 列は足さない（2026-12-13 のユーザーの選択）
      col = items[0].index("レビュー結果")
      expect(items.find { _1[3] == "AEIRR" }[col]).to eq("OK") # EDC でレビュー済みの AI 支援要素
      expect(items.find { _1[3] == "AGE" }[col]).to be_blank
      expect(sheet_rows("コードリスト")[0]).not_to include("提出値")
      cover = sheet_rows("表紙")
      expect(cover.find { _1[0] == "EDC の版" }[1]).to eq("r1（下書き）")
      expect(cover.find { _1[0] == "EDC のレビュー" }[1]).to start_with("AI が変えた要素 1 件（未レビュー 0 件・差し戻し 0 件）")
      expect(cover.find { _1[0] == "検証結果" }[1]).to match(/\Aエラー 0 件 \/ 警告 \d+ 件/)
    end

    it "CRF 仕様書: 表紙の次に改訂履歴（出す版までのすべての版。古い順）。PDF（提出用）は仕様だけを LibreOffice で PDF にする。" \
       "LibreOffice がなければ 503、変えられなければ 500 と理由の文", urs: "URS-PRT-004" do
      mcp_apply_spec!(dm, study, mutate_yaml(yaml) { _1["forms"].find { |f| f["oid"] == "DM" }["name"] = "患者背景" }, base: 1, reason: "フォーム名の変更")
      apply_spec!(web_ctx(dm), study, mutate_yaml(yaml) { _1["forms"].find { |f| f["oid"] == "VS" }["name"] = "バイタル" }, base: 2, reason: "VS の名前")
      sign_in(lead)
      get crf_spec_study_version_path(study.id, "r2")
      rows = sheet_rows("改訂履歴")
      expect(rows.map(&:first)).to eq(%w[版 r1 r2]) # 出す版（r2）まで。r3 は入れない
      expect(rows[2]).to include("下書き", "MCP", "r1", "フォーム名の変更", 1)
      expect(rows[2][3]).to eq("#{dm.display_name}（#{dm.login}）")
      expect(rows[1][6]).to start_with("EX-001 v")

      get crf_spec_study_version_path(study.id, "r2", out: "pdf")
      expect(response).to have_http_status(:ok), response.body
      expect(response.media_type).to eq("application/pdf")
      expect(response.body).to start_with("%PDF-")
      expect(response.headers["Content-Disposition"]).to start_with("attachment").and include(disposition_name("#{study.oid}_CRF仕様書_r2.pdf"))
      text = response.body.b
      # 表紙・改訂履歴・SoA・イベント・フォーム一覧・項目定義（横 2 ページ）・コードリスト・エディットチェック（横 2 ページ）・割付設計。
      # 検証結果のシートとレビュー欄は出さない（出すとページが増える）。2026-12-14 に観察終了のフォームとコードリストを足して 11 から 13 ページ、
      # 2026-12-17 にコードリストのシートの最後に割付の群のコードリスト（CL.ARM の 2 行）を足して 14 ページ
      expect(text.scan(%r{/Type\s*/Page\b}).size).to eq(14)
      expect(text).to include("NotoSansCJKjp")

      allow(Documents::OfficePdf).to receive(:convert).and_raise(Documents::OfficePdf::Unavailable, "no soffice")
      get crf_spec_study_version_path(study.id, "r2", out: "pdf")
      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).to include("Excel を PDF にする LibreOffice がサーバにありません")
      allow(Documents::OfficePdf).to receive(:convert).and_raise(Documents::OfficePdf::Failed, "exit 1")
      get crf_spec_study_version_path(study.id, "r2", out: "pdf")
      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to eq("PDF を作れませんでした。もう一度試し、続くときは管理者に連絡してください。")
    end

    it "CRF 見本・aCRF（CDASH）: 入力画面と同じ部品で描く画面（新しいタブ）に、選んだ種類・フォーム・言語の値を渡す。SDTM の aCRF は出さない",
       urs: %w[URS-CRF-011 URS-CRF-012 URS-CRF-013] do
      sign_in(lead)
      get crf_sample_study_version_path(study.id, "r1", kind: "blank", lang: "ja", out: "html")
      expect(response).to have_http_status(:ok)
      expect(inertia.component).to eq("StudyVersions/CrfSample")
      expect(inertia.props[:title]).to eq("CRF 見本")
      expect(inertia.props[:cover]).to include({ "label" => "EDC の版", "value" => "r1" })
      expect(inertia.props[:forms].map { _1.dig("definition", "oid") }).to eq(%w[IC DM IE VS ECOG DSEOT DSEOS SURV AE CM])
      expect(inertia.props[:forms].first.dig("definition", "groups", 0, "items", 0)).to include("oid" => "DSSTDAT", "label" => "同意取得日")

      get crf_sample_study_version_path(study.id, "r1", kind: "cdash", lang: "en", out: "html", forms: %w[IC DM])
      expect(inertia.props[:title]).to eq("Annotated CRF (CDASH)")
      expect(inertia.props[:app][:locale]).to eq("en") # 画面の文言も選んだ言語
      expect(inertia.props[:forms].map { _1.dig("definition", "oid") }).to eq(%w[IC DM])
      expect(inertia.props[:forms].last["notes"]).to include("BRTHDAT" => { "cdash" => "BRTHDAT" })
      expect(inertia.props[:forms].last["notes"]["AGE"]).to include("cdash" => "AGE")

      [ { kind: "acrf" }, { kind: "blank", lang: "fr" }, { kind: "blank", forms: [ "NOPE" ] }, { kind: "blank", forms: [ "" ] } ].each do |bad|
        get crf_sample_study_version_path(study.id, "r1", lang: "ja", out: "html", **bad)
        expect(response).to have_http_status(:unprocessable_content), bad.inspect
        expect(response.body).to eq("出力の指定が正しくありません。")
      end
    end

    it "PDF は同じ画面をサーバのヘッドレス Chromium が描いて作り、ダウンロードにする（npm run build の画面を使う）。" \
       "ブラウザがなければ 503、描けなければ 500 と理由の文", urs: "URS-CRF-011" do
      sign_in(lead)
      get crf_sample_study_version_path(study.id, "r1", kind: "cdash", lang: "ja", out: "pdf", forms: [ "IC" ])
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/pdf")
      expect(response.body).to start_with("%PDF-")
      expect(response.body.b.scan(%r{/Type\s*/Page\b}).size).to eq(3) # 表紙・Visit × フォーム表・同意取得（フォームごとに改ページ）
      expect(response.headers["Content-Disposition"]).to start_with("attachment").and include(disposition_name("#{study.oid}_aCRF-CDASH_r1.pdf"))

      allow(Documents::Pdf).to receive(:render).and_raise(Documents::Pdf::Unavailable, "no browser")
      get crf_sample_study_version_path(study.id, "r1", kind: "blank", lang: "ja", out: "pdf")
      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).to include("PDF を作るブラウザがサーバにありません")

      allow(Documents::Pdf).to receive(:render).and_raise(Documents::Pdf::Failed, "not ready")
      get crf_sample_study_version_path(study.id, "r1", kind: "blank", lang: "ja", out: "pdf")
      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to eq("PDF を作れませんでした。もう一度試し、続くときは管理者に連絡してください。")
    end

    it "試験を見る権限がなければ 403、試験の利用者でなければ 404、知らない版も 404" do
      sign_in(builder!(study, permissions: %w[data.view], code: "CRC"))
      get crf_spec_study_version_path(study.id, "r1")
      expect(response).to have_http_status(:forbidden)
      get crf_sample_study_version_path(study.id, "r1", kind: "blank", lang: "ja", out: "html")
      expect(response).to have_http_status(:forbidden)

      sign_in(create_user!)
      get crf_spec_study_version_path(study.id, "r1")
      expect(response).to have_http_status(:not_found)
      get crf_sample_study_version_path(study.id, "r1", kind: "blank", lang: "ja", out: "html")
      expect(response).to have_http_status(:not_found)

      sign_in(lead)
      get crf_spec_study_version_path(study.id, "r9")
      expect(response).to have_http_status(:not_found)
      get crf_sample_study_version_path(study.id, "r9", kind: "blank", lang: "ja", out: "html")
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "画面編集（DS-03 決定 3・10。2026-12-12 のユーザーの選択）" do
    before { apply_spec!(web_ctx(dm), study, yaml) }

    let(:edits) do
      { "item:VS.WEIGHT" => { "label" => { "ja" => "体重（kg）", "en" => "Body weight" }, "range" => { "min" => 25, "max" => 200.5 } },
        "codelist:CL.SEX" => { "order" => %w[F M] },
        "check:EC.VS.001" => { "active" => false } }
    end

    def plan_edits(label, body) = post(plan_spec_edit_path(study.id, label), params: { edits: body }, as: :json)

    it "最新の下書きの改訂で spec.define を持つ人だけに編集の値を渡し、確かめ（JSON）→ 適用で次の改訂を作る", urs: "URS-CRF-008" do
      sign_in(lead)
      get study_version_path(study.id, "r1")
      expect(inertia.props[:edit]).to be_nil

      sign_in(dm)
      get study_version_path(study.id, "r1")
      edit = inertia.props[:edit]
      expect(edit).to include("revision" => 1, "applied_from" => nil,
                              "urls" => { "plan" => plan_spec_edit_path(study.id, "r1"), "apply" => spec_edit_path(study.id, "r1") })
      expect(edit[:storage_key]).to eq("edc.spec_edits.#{dm.id}.#{study.id}")
      expect(edit.dig(:values, :items, "VS.WEIGHT")).to include("label" => { "ja" => "体重", "en" => "Weight" }, "numeric" => true)

      plan_edits("r1", edits)
      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body).to include("ok" => true, "applicable" => true, "from" => "r1", "to" => "r2", "no_change" => false, "errors" => [])
      # 警告は増えたものと前からあるものに分ける（情報は出さない。画面編集の範囲の直しでは、ふつう増えない）
      expect(body["warnings"]).to include("new" => [], "base" => true)
      expect(body["warnings"]["existing"]).not_to be_empty
      expect(body["warnings"]["existing"].map { _1["message"] }).not_to include(a_string_starting_with("OK"))
      expect(body["changes"].map { _1["key"] }).to contain_exactly("item:VS.WEIGHT", "codelist:CL.SEX", "check:EC.VS.001")
      weight = body["changes"].find { _1["key"] == "item:VS.WEIGHT" }
      expect(weight["details"].map { _1["attr"] }).to include("ラベル")
      sex = body["changes"].find { _1["key"] == "codelist:CL.SEX" } # 選択肢の並べ替えは付け替え（既存のデータに影響しない）
      expect(sex).to include("migration" => "付け替え", "breaking" => false)
      expect(sex["details"]).to eq([ { "attr" => "選択肢の並び", "expression" => false, "before" => "M 男性, F 女性", "after" => "F 女性, M 男性" } ])
      expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(1)

      post spec_edit_path(study.id, "r1"), params: { edits: edits.to_json, change_reason: "画面で体重などを直す", digest: body["digest"], tab: "forms" }
      expect(response).to redirect_to(study_version_path(study.id, "r2", tab: "changes"))
      expect(flash[:notice]).to eq(I18n.t("study_build.edit.applied", label: "r2"))

      get study_version_path(study.id, "r2", tab: "changes")
      expect(inertia.props[:edit]).to include("revision" => 2, "applied_from" => 1) # 画面がブラウザの「編集中」（r1 の分）を消す
      expect(inertia.props[:version]).to include("channel" => I18n.t("study_build.channels.web"), "change_reason" => "画面で体重などを直す")
      expect(inertia.props[:viewer][:changes].map { _1["key"] }).to contain_exactly("item:VS.WEIGHT", "codelist:CL.SEX", "check:EC.VS.001")

      # 古い改訂では編集の値を渡さず、確かめも適用も断る
      get study_version_path(study.id, "r1")
      expect(inertia.props[:edit]).to be_nil
      plan_edits("r1", edits)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["message"]).to eq(I18n.t("study_build.edit.not_latest", latest: "r2"))
    end

    it "失敗は元の改訂の同じタブへ戻す（digest の違い・読めない編集・範囲の外の属性）。権限がなければ 403" do
      sign_in(dm)
      post spec_edit_path(study.id, "r1"), params: { edits: edits.to_json, change_reason: "画面で体重などを直す", digest: "sha256:0", tab: "forms" }
      expect(response).to redirect_to(study_version_path(study.id, "r1", tab: "forms"))
      expect(flash[:alert]).to eq(I18n.t("study_build.edit.digest_mismatch"))

      post spec_edit_path(study.id, "r1"), params: { edits: "[1]", change_reason: "画面で体重などを直す", digest: "x", tab: "checks" }
      expect(response).to redirect_to(study_version_path(study.id, "r1", tab: "checks"))
      expect(flash[:alert]).to eq(I18n.t("study_build.edit.errors.not_hash"))

      plan_edits("r1", { "check:EC.VS.001" => { "assert" => "true" } })
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["message"]).to eq(I18n.t("study_build.edit.errors.unknown_attr", key: "check:EC.VS.001", attr: "assert"))
      expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(1)

      sign_in(lead)
      plan_edits("r1", edits)
      expect(response).to have_http_status(:forbidden)
      post spec_edit_path(study.id, "r1"), params: { edits: edits.to_json, change_reason: "画面で体重などを直す", digest: "x" }
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "プロトコル原本" do
    # 本物の PDF と同じように、文字として読めないバイト（0〜255 のすべてと CRLF）を含める
    let(:pdf) { "%PDF-1.7\r\n架空のプロトコル\n".b + (0..255).to_a.pack("C*") + "\r\n%%EOF\n".b }

    def upload_file(bytes, name) = Rack::Test::UploadedFile.new(StringIO.new(bytes), "application/octet-stream", true, original_filename: name)

    it "登録・取り出し・取り下げ", urs: "URS-PRT-001" do
      sign_in(dm)
      get protocol_documents_path(study.id)
      expect(response).to have_http_status(:ok)
      post protocol_documents_path(study.id), params: { doc_kind: "protocol", protocol_version: "1.0", document_date: "2026-11-01",
                                                        file: upload_file(pdf, "protocol.pdf") }
      expect(response).to redirect_to(protocol_documents_path(study.id))
      doc = read_scope(study) { ProtocolDocument.find_by!(study_id: study.id) }

      get download_protocol_document_path(study.id, doc.id)
      expect(response.body.b).to eq(pdf)
      expect(response.media_type).to eq("application/pdf")

      post protocol_documents_path(study.id), params: { doc_kind: "protocol", protocol_version: "2.0",
                                                        file: upload_file(pdf, "protocol.docx") }
      expect(response).to redirect_to(protocol_documents_path(study.id))
      expect(flash[:alert]).to eq(I18n.t("protocol_documents.upload.content_mismatch"))
      follow_redirect!
      expect(inertia.props[:documents].map { [ _1["version"], _1["download_url"] ] })
        .to eq([ [ "1.0", download_protocol_document_path(study.id, doc.id) ] ])

      post withdraw_protocol_document_path(study.id, doc.id), params: { reason: "誤った版を登録した" }
      expect(response).to redirect_to(protocol_documents_path(study.id))
      expect(read_scope(study) { ProtocolDocument.find(doc.id) }).to be_withdrawn
    end
  end

  describe "CRF ライブラリ" do
    let(:manager_role) { create_global_role!(code: "LIB_MGR", permissions: %w[library.manage]) }
    let(:registrant) { create_user!.tap { grant!(_1, manager_role, study: nil) } }
    let(:approver) { create_user!.tap { grant!(_1, manager_role, study: nil) } }
    let(:fragment) do
      <<~YAML
        forms:
          - oid: VSX
            name: {ja: バイタル（ライブラリ）, en: Vital Signs}
            item_groups:
              - oid: VSX_MAIN
                items:
                  - oid: SYSBP
                    label: {ja: 収縮期血圧, en: Systolic BP}
                    data_type: integer
                    unit: mmHg
                    range: {min: 50, max: 250}
      YAML
    end

    it "登録して、別の人が承認する。構築の担当は閲覧だけ、それ以外は 403", urs: "URS-CRF-010" do
      sign_in(registrant)
      get new_library_form_path
      expect(response).to have_http_status(:ok)
      post library_forms_path, params: { fragment_yaml: fragment, description: "標準のバイタル" }
      form = LibraryForm.find_by!(form_oid: "VSX")
      expect(response).to redirect_to(library_form_path(form.id))
      post decide_library_form_path(form.id), params: { decision: "approve" }
      expect(LibraryForm.find(form.id).status).to eq("draft") # 登録者は承認できない
      expect(flash[:alert]).to be_present

      sign_in(approver)
      post decide_library_form_path(form.id), params: { decision: "approve" }
      expect(LibraryForm.find(form.id).status).to eq("approved")

      sign_in(dm)
      get library_forms_path
      expect(response).to have_http_status(:ok)
      get library_form_path(form.id)
      expect(response).to have_http_status(:ok)
      get new_library_form_path
      expect(response).to have_http_status(:forbidden)

      sign_in(create_user!)
      get library_forms_path
      expect(response).to have_http_status(:forbidden)
    end

    it "検査エラーのある YAML はエラーの一覧を示す" do
      sign_in(registrant)
      post library_forms_path, params: { fragment_yaml: fragment.sub("data_type: integer", "data_type: number") }
      expect(response).to have_http_status(:unprocessable_content)
      expect(inertia.component).to eq("LibraryForms/New")
      expect(inertia.props[:spec_errors]).to be_present
      expect(LibraryForm.where(form_oid: "VSX")).to be_empty
    end
  end
end
