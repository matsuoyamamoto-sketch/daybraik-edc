# frozen_string_literal: true

require "rails_helper"

# AI の下書きの承認の画面（DS-07 7.2・11 章）と集計の画面（10 章・7.3）: 承認（文面そのまま・直して）・却下、根拠の値が変わった
# 下書きの期限切れ（承認のとき・毎晩）、権限、ホームとタブの承認待ちの件数、採用率
RSpec.describe "AI の下書きの承認と集計の画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] } # 下書きを作る（MCP）。承認もできる
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:reviewer) { staff!(study, "DM") }
  let(:token) { issue_mcp_token!(dm, scopes: "edc.query") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def vs(values) = { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }

  let!(:visit) do
    ctx = web_ctx(crc)
    subject = register!(ctx, study, site)
    ei = open_event!(ctx, study, subject, "SCR")
    save_form!(ctx, study, ei, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("120"), "DIABP" => v("80")))
    { subject:, ei: }
  end

  def point(item) = { subject: "11-001", event: "SCR", form: "VS", item: }

  # MCP で下書きを作る（plan → apply）。作った下書き
  def make_drafts!(*items)
    drafts = items.map do |item|
      { target: point(item), text: { ja: "#{item} の値を原資料でご確認ください。" }, reason: "拡張期血圧と収縮期血圧の差が小さいため確認したい。",
        evidence: [ { point: point("SYSBP"), value_seen: 120 } ] }
    end
    plan = mcp_call(token, "query_draft_plan", { study: study.oid, drafts: })["structuredContent"]["plan"]
    result = mcp_call(token, "query_draft_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: plan["plan_digest"] })
    expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
    read_scope(study) { QueryDraft.where(study_id: study.id).order(:id).last(items.size) }
  end

  def draft(id) = read_scope(study) { QueryDraft.find_by!(study_id: study.id, id:) }
  def detail(d)
    get query_draft_path(study.id, d.id), headers: { "Accept" => "application/json" }
    response.parsed_body["draft"]
  end

  it "承認待ちの一覧と詳細（根拠と今の値）。そのまま承認すると AI 下書きのクエリが出る。ホームとタブに承認待ちの件数",
     urs: %w[URS-QRY-003 URS-QRY-004 URS-AI-003] do
    d = make_drafts!("DIABP").first
    sign_in(reviewer)
    get root_path
    row = inertia.props[:studies].find { _1["id"] == study.id }
    expect(row["queries"]).to include({ "status" => "drafts", "count" => 1, "label" => "AI 下書き 1", "url" => query_drafts_path(study.id) })

    get query_drafts_path(study.id)
    expect(inertia.component).to eq("QueryDrafts/Index")
    expect(inertia.props[:tabs]["items"].map { _1.slice("key", "count").compact }).to eq([ { "key" => "list" }, { "key" => "drafts", "count" => 1 }, { "key" => "stats" } ])
    expect(inertia.props[:list]["rows"].map { _1.slice("label", "status_label", "subject_no", "item") })
      .to eq([ { "label" => "D-#{d.id}", "status_label" => "承認待ち", "subject_no" => "11-001", "item" => "拡張期血圧" } ])
    # 対象のフォームが一時保存か入力完了か（2026-12-15 のユーザーの要望）。入力完了にすると変わる
    expect(inertia.props[:list]["rows"].first.slice("entry_status", "entry_status_label"))
      .to eq("entry_status" => "in_progress", "entry_status_label" => "入力中（一時保存）")
    save_form!(web_ctx(crc), study, visit[:ei], "VS", {}, complete: true)
    get query_drafts_path(study.id)
    expect(inertia.props[:list]["rows"].first.slice("entry_status", "entry_status_label"))
      .to eq("entry_status" => "complete", "entry_status_label" => "入力完了")
    body = detail(d)
    expect(body.slice("entry_status", "entry_status_label")).to eq("entry_status" => "complete", "entry_status_label" => "入力完了")
    expect(body).to include("reason" => "拡張期血圧と収縮期血圧の差が小さいため確認したい。", "text_ja" => "DIABP の値を原資料でご確認ください。",
                            "actions" => %w[approve reject], "mcp_id" => d.number, "value" => { "state" => "value", "text" => "80 mmHg" })
    expect(body["evidence"]).to eq([ { "point" => "11-001 ・ スクリーニング ・ バイタルサイン ・ 収縮期血圧", "seen" => "120", "now" => "120 mmHg",
                                       "changed" => false } ])

    post approve_query_draft_path(study.id, d.id), params: { text_ja: "DIABP の値を原資料でご確認ください。", return_to: query_drafts_path(study.id) }
    q = read_scope(study) { Query.find_by!(study_id: study.id, approved_draft_id: d.id) }
    expect(flash[:notice]).to eq(I18n.t("queries.drafts.done.approved", label: "D-#{d.id}", query: "Q-#{q.id}", locale: :ja))
    expect(q).to have_attributes(origin: "ai_draft", status: "open", item_oid: "DIABP", text: d.text)
    expect(draft(d.id)).to have_attributes(status: "approved", decided_by: reviewer.id)
    actions = audit_events(study.id).select { _1.target_type.in?(%w[query query_draft]) }.map(&:action)
    expect(actions).to eq(%w[query_draft.create query_draft.approved query.raise])
    post approve_query_draft_path(study.id, d.id), params: { text_ja: "もう一度" }
    expect(flash[:alert]).to eq(I18n.t("queries.drafts.errors.decided", locale: :ja))
  end

  it "行ごとに入力完了にするフォーム（log の Visit）の下書きは、対象の行の入力の状態を「行 n …」で出す（DS-05 決定 12）",
     urs: %w[URS-QRY-003] do
    ctx = web_ctx(crc)
    log = log_event(study, visit[:subject])
    ae = { "AETERM" => v("頭痛"), "AESTDAT" => v("2026-11-20"), "AEONGO" => v("Y"), "AETOXGR" => v("1"), "AESER" => v("N"), "AEREL" => v("RELATED") }
    save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae }, { "key" => "n2", "values" => ae.merge("AETERM" => v("発熱")) } ] })
    save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "row_no" => 1, "values" => {} } ] }, row: { "group" => "AE_MAIN", "row_no" => 1 }, complete: true)
    drafts = [ 1, 2 ].map do |row|
      target = { subject: "11-001", event: "LOG", form: "AE", item: "AETERM", row: }
      { target:, text: { ja: "事象名を原資料でご確認ください。" }, reason: "事象名が原資料と合うかを確かめたい。", evidence: [ { point: target, value_seen: row == 1 ? "頭痛" : "発熱" } ] }
    end
    planned = mcp_call(token, "query_draft_plan", { study: study.oid, drafts: })
    expect(planned["isError"]).to be_falsey, planned.inspect[0, 1500]
    plan = planned["structuredContent"]["plan"]
    result = mcp_call(token, "query_draft_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: plan["plan_digest"] })
    expect(result["isError"]).to be_falsey, result.inspect[0, 1500]

    sign_in(reviewer)
    get query_drafts_path(study.id)
    expect(inertia.props[:list]["rows"].map { _1.slice("entry_status", "entry_status_label") })
      .to contain_exactly({ "entry_status" => "complete", "entry_status_label" => "行 1 入力完了" },
                          { "entry_status" => "in_progress", "entry_status_label" => "行 2 入力中（一時保存）" })
  end

  it "直した文面は相対日・盲検語を確かめてから承認する（直して承認）。却下には理由が要る", urs: %w[URS-QRY-005 URS-QRY-007] do
    edit, rejected = make_drafts!("DIABP", "VSDAT")
    sign_in(reviewer)
    post approve_query_draft_path(study.id, edit.id), params: { text_ja: "Day 1 の拡張期血圧をご確認ください。" }
    expect(flash[:alert]).to eq(I18n.t("queries.errors.confirm_warnings", locale: :ja))
    expect(draft(edit.id).status).to eq("pending")
    post approve_query_draft_path(study.id, edit.id), params: { text_ja: "Day 1 の拡張期血圧をご確認ください。", confirm_warnings: true }
    q = read_scope(study) { Query.find_by!(study_id: study.id, approved_draft_id: edit.id) }
    expect(q.text).to eq("ja" => "Day 1 の拡張期血圧をご確認ください。")
    expect(draft(edit.id).status).to eq("edited_approved")
    expect(audit_events(study.id).find { _1.action == "query.confirm_warnings" }).to have_attributes(target_id: q.id, new_value: { "warnings" => %w[day_in_text] })

    post reject_query_draft_path(study.id, rejected.id), params: { reason: "x" }
    expect(flash[:alert]).to eq(I18n.t("queries.drafts.errors.reject_reason", min: 2, max: 2000, locale: :ja))
    post reject_query_draft_path(study.id, rejected.id), params: { reason: "測定日は原資料と一致している。" }
    expect(flash[:notice]).to eq(I18n.t("queries.drafts.done.rejected", label: "D-#{rejected.id}", locale: :ja))
    expect(draft(rejected.id)).to have_attributes(status: "rejected", reject_reason: "測定日は原資料と一致している。")

    get query_stats_path(study.id)
    expect(inertia.component).to eq("Queries/Stats")
    expect(inertia.props[:drafts]["counts"]).to include("edited_approved" => 1, "rejected" => 1, "adoption_rate" => 0.5)
    expect(inertia.props[:drafts]["reject_reasons"].map { _1["reason"] }).to eq([ "測定日は原資料と一致している。" ])
    expect(inertia.props[:groups]["rows"]).to eq([ { "labels" => { "site" => "11", "status" => "未回答" }, "count" => 1 } ])
    expect(inertia.props[:sites]).to eq([ { "site_code" => "11", "total" => 1, "open" => 1, "answered" => 0, "median_answer_days" => nil,
                                            "avg_reopen" => 0.0 } ])
  end

  it "根拠の値が変わった下書きは承認せずに期限切れにする。毎晩も、根拠の変わった・行を削除した下書きを期限切れにする", urs: %w[URS-QRY-004] do
    approve_later, nightly = make_drafts!("DIABP", "VSDAT")
    save_form!(web_ctx(crc), study, visit[:ei], "VS", vs("SYSBP" => v("125", reason: "転記の誤り")))
    sign_in(reviewer)
    expect(detail(approve_later)["evidence"].first).to include("changed" => true, "now" => "125 mmHg")
    post approve_query_draft_path(study.id, approve_later.id), params: { text_ja: approve_later.text["ja"] }
    expect(flash[:alert]).to eq(I18n.t("queries.drafts.expired_on_approve.evidence_changed", label: "D-#{approve_later.id}", locale: :ja))
    expect(draft(approve_later.id)).to have_attributes(status: "expired", expire_reason: "evidence_changed", decided_by: reviewer.id)
    expect(read_scope(study) { Query.where(study_id: study.id, origin: "ai_draft").count }).to eq(0)

    expect(Queries::Drafts::Expire.run!).to eq(1)
    expect(draft(nightly.id)).to have_attributes(status: "expired", expire_reason: "evidence_changed", decided_by: User::SYSTEM_ID)
    expect(Queries::Drafts::Expire.run!).to eq(0)
  end

  it "下書きの画面は query.approve_draft、集計は query.read。施設を限った付与の集計はその施設だけで、下書きの集計は出さない" do
    make_drafts!("DIABP")
    sign_in(crc)
    get root_path
    expect(inertia.props[:studies].find { _1["id"] == study.id }["queries"].map { _1["status"] }).not_to include("drafts")
    get query_drafts_path(study.id)
    expect(response).to have_http_status(:forbidden)
    get query_stats_path(study.id)
    expect(inertia.props[:drafts]).to be_nil
    expect(inertia.props[:tabs]["items"].map { _1["key"] }).to eq(%w[list stats])
    post approve_query_draft_path(study.id, read_scope(study) { QueryDraft.last.id }), params: { text_ja: "承認したい" }
    expect(flash[:alert]).to eq(I18n.t("errors.codes.PERMISSION_DENIED", locale: :ja))
    post reject_query_draft_path(study.id, read_scope(study) { QueryDraft.last.id }), params: { reason: "却下したい" }
    expect(flash[:alert]).to eq(I18n.t("errors.codes.PERMISSION_DENIED", locale: :ja))
    expect(read_scope(study) { QueryDraft.last.status }).to eq("pending")

    monitor = staff!(study, "MONITOR")
    sign_in(monitor)
    get query_drafts_path(study.id)
    expect(response).to have_http_status(:forbidden)
  end
end
