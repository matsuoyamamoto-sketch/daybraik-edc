# frozen_string_literal: true

require "rails_helper"

# 監査証跡の画面（DS-12 8 章。段階 15 の 15-1）: 試験の監査証跡・アクセスログの検索（Audit::Search → audit_search・access_log_search。
# 新しい順が既定、続きは JSON、検索のたびに audit_view）、identifiable の伏せ（8.2）、署名の検証の記録と「今すぐ検証する」（8.5）、
# MCP の plan の一覧（8.4）、全体（試験 0）の監査証跡（audit.read_global）
RSpec.describe "監査証跡の画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }
  def rows = inertia.props[:page][:rows]
  def views(tool) = access_logs(study_id: study.id).select { _1.event == "audit_view" && _1.tool == tool }

  it "監査証跡を新しい順に読み、症例・フォーム・項目で絞り、続きを JSON で読む。検索のたびに条件がアクセスログに残る",
     urs: %w[URS-AUD-005 URS-AUD-006] do
    sign_in(dm)
    get audit_trails_path(study.id)
    expect(inertia.component).to eq("Audit/Trail")
    expect(nav_keys).to include("audit")
    expect(inertia.props[:tabs][:items].map { _1[:key] }).to eq(%w[trail access verifications plans])
    seqs = rows.map { _1[:seq] }
    expect(seqs).to eq(seqs.sort.reverse)
    expect(inertia.props[:filters]).to eq("order" => "desc")
    expect(inertia.props[:options][:forms].map { _1[:value] }).to include("DM", "IC")
    expect(inertia.props[:options][:items]["DM"].map { _1[:value] }).to include("BRTHDAT")

    get audit_trails_path(study.id, subject: s1.subject_no, form: "DM", item: "BRTHDAT")
    row = rows.sole
    expect(row).to include(action: "item_data.create", subject_no: s1.subject_no, form: "患者背景", item: "生年月日", masked: false,
                           new_value: include("value" => "1960-04-01"), actor: crc.login, channel: "web", origin: "human")
    expect(row[:action_label]).to eq("値の入力")
    log = views("audit_search").last
    expect(log.filters).to include("subject" => s1.subject_no, "form" => "DM", "item" => "BRTHDAT", "order" => "desc", "limit" => 100)

    # 古い順。続きの位置（cursor）を付けて JSON で読むと、その後の行
    get audit_trails_path(study.id, order: "asc")
    asc = rows.map { _1[:seq] }
    expect(asc).to eq(asc.sort)
    get audit_trails_path(study.id, order: "asc", cursor: asc.first), as: :json
    expect(response.parsed_body["rows"].map { _1["seq"] }).to eq(asc.drop(1).first(100))
    expect(views("audit_search").last.filters).to include("after_seq" => asc.first, "order" => "asc")

    # 新しい順の続きは、その前の行
    get audit_trails_path(study.id, cursor: seqs.first), as: :json
    expect(response.parsed_body["rows"].map { _1["seq"] }).to eq(seqs.drop(1).first(100))

    # 誤った日付は検索せず（アクセスログも残らない）、誤りを出す
    before = views("audit_search").size
    get audit_trails_path(study.id, from: "2026-13-01")
    expect(inertia.props[:error]).to eq(I18n.t("audit.errors.date", locale: :ja))
    expect(rows).to eq([])
    expect(views("audit_search").size).to eq(before)
  end

  it "症例の施設の data.view がない人には identifiable の変更前後の値を伏せる（監査証跡だけを読むロール）", urs: %w[URS-AUD-005] do
    auditor = create_user!.tap { |u| grant!(u, create_role!(study, code: "AUDITOR", permissions: %w[study.read audit.read])) }
    sign_in(auditor)
    get audit_trails_path(study.id, subject: s1.subject_no, form: "DM", item: "BRTHDAT")
    expect(rows.sole).to include(masked: true, new_value: nil, old_value: nil)
    get audit_trails_path(study.id, subject: s1.subject_no, form: "DM", item: "SEX")
    expect(rows.sole).to include(masked: false, new_value: include("value" => "M"))
  end

  it "audit.read がない人は開けず、サイドバーにも出ない" do
    sign_in(crc)
    get subjects_path(study.id)
    expect(nav_keys).not_to include("audit")
    get audit_trails_path(study.id)
    expect(response).to have_http_status(:forbidden)
    get audit_plans_path(study.id)
    expect(response).to have_http_status(:forbidden)
    post audit_verifications_path(study.id)
    expect(response).to have_http_status(:forbidden)
  end

  it "アクセスログを出来事で絞って読む（検索自体も audit_view に残る）", urs: %w[URS-AUD-007] do
    sign_in(dm)
    get audit_trails_path(study.id)
    get audit_access_logs_path(study.id, event: "audit_view")
    expect(inertia.component).to eq("Audit/AccessLog")
    expect(rows.first).to include(event: "audit_view", tool: "access_log_search", actor: dm.login,
                                  event_label: I18n.t("audit.events.audit_view", locale: :ja))
    expect(rows.map { _1[:event] }.uniq).to eq([ "audit_view" ])
    expect(rows.map { _1[:tool] }).to include("audit_search")
    expect(inertia.props[:options][:events].map { _1[:value] }).to include("login_failure", "export_download")
  end

  it "アーカイブのダウンロードを出来事で選んで絞り、表示名で出す", urs: %w[URS-AUD-007] do
    sign_in(dm)
    Db::Scope.write(web_ctx(dm), studies: [ study.id ]) do
      AccessLog.write(web_ctx(dm), event: "archive_download", study_id: study.id, filters: { archive: "arc_1" }, returned: { file: "manifest.json" })
    end
    get audit_access_logs_path(study.id, event: "archive_download")
    expect(rows.sole).to include(event: "archive_download", event_label: "アーカイブのダウンロード")
    expect(inertia.props[:options][:events]).to include(value: "archive_download", label: "アーカイブのダウンロード")
  end

  it "署名の検証の記録を一覧し、画面から今すぐ検証できる（種類 manual）", urs: %w[URS-ESG-001] do
    Signatures::Verify.run(study.id)
    sign_in(dm)
    post audit_verifications_path(study.id)
    expect(response).to redirect_to(audit_verifications_path(study.id))
    expect(flash[:notice]).to eq(I18n.t("audit.verifications.done_match", checked: 0, locale: :ja))
    get audit_verifications_path(study.id)
    expect(inertia.component).to eq("Audit/Verifications")
    expect(inertia.props[:rows].map { [ _1[:kind], _1[:by], _1[:result] ] }).to eq([ [ "manual", dm.login, "match" ], [ "nightly", "system", "match" ] ])
    expect(inertia.props[:list]).to include(total: 2, page: 1)
  end

  it "MCP の plan を一覧する。既定は適用済み・有効期限内、状態・番号で絞り、詳しい内容を JSON で読む", urs: %w[URS-MCP-003] do
    draft = read_scope(study) { StudyVersion.where(study_id: study.id, kind: "draft").order(:seq).last }
    revised = sample_yaml(study.oid).sub('derivation: "age(DM.BRTHDAT, IC.DSSTDAT)"', 'derivation: "age(DM.BRTHDAT, IC.DSSTDAT) + 1"')
    applied = mcp_apply_spec!(builder, study, revised, base: draft.seq)
    expect(applied).to be_present
    ctx = mcp_ctx(builder)
    bad = Db::Scope.write(ctx, studies: [ study.id ]) do
      Mcp::PlanStore.create!(study_id: study.id, tool: "spec_plan", input: { "spec_yaml" => "x" }, base: {}, changes: [],
                             validation: { "errors" => [ { "severity" => "error", "path" => "study", "message" => "架空の誤り" } ], "warnings" => [] },
                             applicable: false, client: "rspec")
    end
    pending_plan = Db::Scope.write(ctx, studies: [ study.id ]) do
      Mcp::PlanStore.create!(study_id: study.id, tool: "spec_plan", input: { "spec_yaml" => "y" }, base: {}, changes: [ { "op" => "add" } ],
                             validation: { "errors" => [], "warnings" => [] }, applicable: true, client: "rspec")
    end

    sign_in(dm)
    get audit_plans_path(study.id)
    expect(inertia.component).to eq("Audit/Plans")
    expect(inertia.props[:filters]).to include("state" => "active", "from" => be_present)
    list = inertia.props[:rows]
    expect(list.map { _1[:state] }).to contain_exactly("applied", "pending")
    expect(list.find { _1[:state] == "applied" }).to include(tool: "spec_plan", creator: builder.login, effect: "direct")

    get audit_plans_path(study.id, state: "not_applicable")
    expect(inertia.props[:rows].sole).to include(number: bad.number, error_count: 1, warning_count: 0)

    travel 31.minutes do
      sign_in(dm) # 30 分の無操作でセッションが切れるため入り直す
      get audit_plans_path(study.id, state: "expired")
      expect(inertia.component).to eq("Audit/Plans")
      expect(inertia.props[:rows].map { _1[:number] }).to eq([ pending_plan.number ])
    end

    get audit_plans_path(study.id, number: bad.number, state: "all")
    expect(inertia.props[:rows].map { _1[:number] }).to eq([ bad.number ])
    expect(inertia.props[:filters]).not_to have_key("from")

    get audit_plan_path(study.id, bad.id), as: :json
    plan = response.parsed_body["plan"]
    expect(plan).to include("number" => bad.number, "state" => "not_applicable", "client" => "rspec", "truncated" => nil)
    expect(plan["errors"].sole).to include("message" => "架空の誤り")
    expect(JSON.parse(plan["changes"])).to eq([])
  end

  context "全体（試験 0）の監査証跡" do
    let(:auditor) do
      user = create_user!
      grant!(user, create_global_role!(code: "AUDIT_GLOBAL_#{next_seq(:ag)}", permissions: %w[audit.read_global]), study: nil)
      user
    end

    it "全体の audit.read_global を持つ人は、試験に属さない記録の監査証跡・アクセスログを読める", urs: %w[URS-AUD-005 URS-AUD-007] do
      sync_global_roles! # 全体の区画の記録（標準の管理者権限の role.create。2026-12-16 に施設マスタの site.create はなくなった）
      sign_in(auditor)
      get root_path
      expect(nav_keys).to include("global_audit")
      get admin_audit_trails_path
      expect(inertia.component).to eq("Audit/Trail")
      expect(inertia.props).to include(scope: "global", study: nil)
      expect(inertia.props[:tabs][:items].map { _1[:key] }).to eq(%w[trail access exports]) # 出力のタブは 15-6
      expect(rows).not_to be_empty
      expect(rows.map { _1[:action] }).to include("role.create")
      expect(rows.map { _1[:subject_no] }.uniq).to eq([ nil ])
      get admin_audit_access_logs_path(event: "login_success")
      expect(inertia.component).to eq("Audit/AccessLog")
      expect(access_logs.select { _1.event == "audit_view" && _1.actor_id == auditor.id }.map(&:tool)).to eq(%w[audit_search access_log_search])
    end

    it "持たない人（利用者の管理者を含む）は開けない" do
      sign_in(create_admin!)
      get root_path
      expect(nav_keys).not_to include("global_audit")
      get admin_audit_trails_path
      expect(response).to have_http_status(:forbidden)
    end
  end
end
