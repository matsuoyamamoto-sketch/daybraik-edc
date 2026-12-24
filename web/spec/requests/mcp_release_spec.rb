# frozen_string_literal: true

require "rails_helper"

# MCP のリリースのツール（DS-11 4 章、5 章、12 章、DS-08 6 章）: release_plan・release_apply（target: uat・production）、release_status。
# target: uat は画面の「UAT に展開」と同じ Release::DeployUat で、plan で見せた下書きを UAT 版にし、UAT のフォームを付け替える。
# target: production は画面の「申請して送付」と同じ Release::BuildPackage（承認は本番の人だけ）
RSpec.describe "MCP のリリースのツール", type: :request do
  let!(:world) { uat_study! } # 下書き r1 を UAT 版 u1 に展開済み
  let(:study) { world[0] }
  let(:dm) { world[1] } # spec の DM（release.request を持つ）
  let(:token) { issue_mcp_token!(dm, scopes: "edc.read edc.build") }
  let(:note) { "SYSBP の表示名を直した版（MCP から展開）" }

  before { https! }

  # 下書きの新しい改訂（項目の表示名だけを変える）
  def new_draft!
    yaml = mutate_yaml(sample_yaml(study.oid)) { find_item(_1, "VS", "SYSBP")["label"] = { "ja" => "収縮期血圧（座位）", "en" => "Systolic BP" } }
    base = read_scope(study) { StudyVersion.latest_draft(study.id) }
    apply_spec!(web_ctx(dm), study, yaml, base: base.seq, reason: "表示名の修正")
  end

  def uat_versions = read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").order(:seq).map(&:label) }

  def plan!(args = {}) = mcp_call(token, "release_plan", { study: study.oid, target: "uat", note: }.merge(args))

  def apply!(plan, digest: nil)
    mcp_call(token, "release_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: digest || plan["plan_digest"] })
  end

  it "plan では展開せず、変更と前提条件を返す。apply で UAT 版を作り、UAT のフォームを付け替える。記録は経路 mcp・plan の ID",
     urs: %w[URS-MCP-005 URS-MCP-009 URS-REL-001] do
    site = enrolling_site!(study, dm, "11")
    crc = staff!(study, "CRC", site.site_id)
    subject = register!(web_ctx(crc), study, site)
    scr = open_event!(web_ctx(crc), study, subject, "SCR")
    save_form!(web_ctx(crc), study, scr, "VS", { "VS_MAIN" => [ { "row_no" => 1, "values" => { "SYSBP" => v("120") } } ] })
    draft = new_draft!

    result = plan!
    expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
    body = result["structuredContent"]
    expect(body["plan"]).to include("applicable" => true, "effect" => "direct")
    expect(body).to include("from_version" => "u1", "to_version" => "u2")
    expect(body["preconditions"]).to all(include("ok" => true))
    expect(body["changes"]).to contain_exactly(include("op" => "change", "path" => include("SYSBP"), "breaking" => false))
    expect(uat_versions).to eq(%w[u1])

    applied = apply!(body["plan"])
    expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
    expect(applied["structuredContent"]).to include("effect" => "direct", "ref" => "u2")
    expect(uat_versions).to eq(%w[u1 u2])
    u2 = read_scope(study) { StudyVersion.find_by!(study_id: study.id, kind: "uat", seq: 2) }
    expect(u2).to have_attributes(based_on_id: draft.id, change_reason: note)
    expect(form_instance(study, scr, "VS").study_version_id).to eq(u2.id) # 入力済みのフォームを付け替えた
    expect(stored_values(study, scr, "VS")).to include("VS_MAIN.1.SYSBP" => %w[120 value entry])

    deploy = audit_events(study.id, request_id: applied.dig("structuredContent", "request_id")).find { _1.action == "release.deploy_uat" }
    expect(deploy).to have_attributes(channel: "mcp", origin: "ai_assisted", mcp_plan_id: body["plan"]["plan_id"], reason: note)
    expect(error_code(apply!(body["plan"]))).to eq("PLAN_ALREADY_APPLIED")
  end

  it "plan の後に画面で展開されたら PLAN_STALE（plan は未適用のまま）。ない改訂は applicable false", urs: %w[URS-MCP-005] do
    draft = new_draft!
    plan = plan!["structuredContent"]["plan"]
    deploy_uat!(dm, study, draft, note: "画面から先に展開した")
    expect(error_code(apply!(plan))).to eq("PLAN_STALE")
    expect(uat_versions).to eq(%w[u1 u2])

    missing = plan!(revision: 99)["structuredContent"]
    expect(missing["plan"]["applicable"]).to be(false)
    expect(missing["preconditions"]).to include(include("name" => "draft", "ok" => false))
    expect(error_code(apply!(missing["plan"]))).to eq("PLAN_NOT_APPLICABLE")
  end

  it "未レビューの AI 支援要素がある下書きは plan で applicable false（DS-03 決定 14）。レビューすれば展開できる", urs: %w[URS-PRT-005] do
    yaml = mutate_yaml(sample_yaml(study.oid)) { find_item(_1, "VS", "SYSBP")["origin"] = "ai" }
    apply_spec!(web_ctx(dm), study, yaml, base: 1, reason: "AI が直した表示名")
    blocked = plan!["structuredContent"]
    expect(blocked["plan"]["applicable"]).to be(false)
    expect(blocked["preconditions"]).to include(include("name" => "ai_reviewed", "ok" => false, "detail" => "未レビューの AI 支援要素 1 件"))
    expect(error_code(apply!(blocked["plan"]))).to eq("PLAN_NOT_APPLICABLE")

    review_all!(study, read_scope(study) { StudyVersion.latest_draft(study.id) })
    reviewed = plan!["structuredContent"]
    expect(reviewed["preconditions"]).to include(include("name" => "ai_reviewed", "ok" => true))
    expect(apply!(reviewed["plan"])["structuredContent"]).to include("ref" => "u2")
  end

  it "下書きが今の UAT 版と同じなら警告。release.request のないロールには見えない" do
    same = plan!["structuredContent"]
    expect(same["plan"]["applicable"]).to be(true)
    expect(same["plan"]["validation"]["warnings"].map { _1["path"] }).to eq(%w[revision])
    expect(same["changes"]).to eq([])

    stat = staff!(study, "STAT") # AI の下書きの権限もないため、MCP のツールがすべて見えない（DS-08 決定 12）
    expect(mcp_tools(issue_mcp_token!(stat, scopes: "edc.read edc.build"))).to eq([])
  end

  describe "target: production（公開の申請。DS-11 5 章・12 章）" do
    let(:lead) { staff!(study, "LEAD_DM") }

    before { clear_release_inbox! }

    it "前提条件を満たさなければ applicable false。満たせば apply でパッケージを作って送り、承認は本番の人（effect request）",
       urs: %w[URS-MCP-005 URS-REL-002 URS-REL-004] do
      blocked = plan!(target: "production", note: "最初の公開（MCP）")["structuredContent"]
      expect(blocked["plan"]["applicable"]).to be(false)
      expect(blocked["preconditions"]).to include(include("name" => "protocol_document", "ok" => false))
      expect(error_code(apply!(blocked["plan"]))).to eq("PLAN_NOT_APPLICABLE")

      release_ready!(study, dm, lead)
      result = plan!(target: "production", note: "最初の公開（MCP）")
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      expect(body["plan"]).to include("applicable" => true, "effect" => "direct") # UAT では apply がそのまま申請する（承認は本番）
      expect(body).to include("from_version" => nil, "to_version" => "v1.0")
      expect(body["plan"]["validation"]["warnings"].map { _1["path"] }).to eq(%w[uat_trial]) # 試行の評価が 0 件（2026-12-23）
      expect(body["preconditions"]).to all(include("ok" => true))
      expect(read_scope(study) { ReleasePackage.where(study_id: study.id).count }).to eq(0)

      applied = apply!(body["plan"])
      expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
      ref = applied.dig("structuredContent", "ref")
      expect(applied["structuredContent"]).to include("effect" => "request")
      expect(ref).to start_with("pkg_")
      pkg = package_of(study, ref)
      expect(pkg).to be_sent
      expect(pkg).to have_attributes(channel: "mcp", mcp_plan_id: body["plan"]["plan_id"])
      expect(Release::Inbox.pending).to eq([ pkg.storage_key ])
      build = audit_events(study.id).find { _1.action == "release.package_build" }
      expect(build).to have_attributes(channel: "mcp", mcp_plan_id: body["plan"]["plan_id"])

      again = plan!(target: "production", note: "2 回目の申請（MCP）")["structuredContent"]
      expect(again["plan"]["applicable"]).to be(false) # 結果を記録していないパッケージがある
    end

    it "plan の後に UAT 版が変わったら PLAN_STALE" do
      release_ready!(study, dm, lead)
      plan = plan!(target: "production", note: "最初の公開（MCP）")["structuredContent"]["plan"]
      deploy_uat!(dm, study, new_draft!, note: "plan の後に画面から展開した")
      expect(error_code(apply!(plan))).to eq("PLAN_STALE")
      expect(read_scope(study) { ReleasePackage.where(study_id: study.id).count }).to eq(0)
    end

    it "release_status: UAT は下書き・UAT 版・試行・パッケージ、本番は公開版と承認者・公開の申請を返す", urs: %w[URS-REL-006] do
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      status = mcp_call(token, "release_status", { study: study.oid })
      expect(status["isError"]).to be_falsey, status.inspect[0, 1500]
      body = status["structuredContent"]
      expect(body["draft"]).to include("revision" => 1, "ai_elements_unreviewed" => 0)
      # レビューは UAT 展開の前（テストの準備のデータマネジメント責任者。DS-03 決定 14）
      expect(body["draft"]["reviews"]).to include(include("reviewer" => be_present, "result" => "approved"))
      expect(body["uat"]).to include("version" => "u1", "from_revision" => 1, "last_check_run" => include("mismatches" => 0))
      expect(body["published"]).to eq("version" => nil)
      expect(body["requests"]).to eq([ { "id" => no, "kind" => "publish", "status" => "pending", "requested_by" => dm.login, "approver" => nil } ])

      cr_id = import_inbox!.sole.change_request_id
      approved = approve(lead, study, cr_id)
      expect(approved).to be_success
      with_edc_env("production") do
        # LEAD_DM は AI の下書きの権限がなく MCP を使えないため、本番の状況も DM が読む（DS-08 決定 12）
        prod = mcp_call(issue_mcp_token!(dm, scopes: "edc.read"), "release_status", { study: study.oid })
        expect(prod["isError"]).to be_falsey, prod.inspect[0, 1500]
        expect(prod["structuredContent"]["published"]).to include("version" => "v1.0", "signed_by" => lead.login)
        expect(prod["structuredContent"]["requests"].first).to include("id" => no, "status" => "approved", "approver" => lead.login)
      end
    end

    it "release_status: UAT で本番の結果の知らせを記録したパッケージは、本番で承認した人を出す（DS-11 9 章）", urs: %w[URS-REL-006] do
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      put_result_notice!(study, no, decided_by: lead.login)
      expect(Release::ReceiveResults.run!.sole.status).to eq(:recorded)
      body = mcp_call(token, "release_status", { study: study.oid })["structuredContent"]
      expect(body["published"]).to include("version" => "v1.0", "signed_by" => lead.login)
      expect(body["requests"].first).to include("id" => no, "status" => "approved", "approver" => lead.login)
    end
  end
end
