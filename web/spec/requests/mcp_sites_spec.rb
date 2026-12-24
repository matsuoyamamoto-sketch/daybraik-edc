# frozen_string_literal: true

require "rails_helper"

# MCP の施設のツール（DS-04 9 章、DS-08 6.3）: site_list・site_plan・site_apply。
# UAT（開発は UAT と同じ）は plan → apply で施設を変える。本番は申請だけを作り、画面の承認で反映する
RSpec.describe "MCP の施設のツール", type: :request do
  let!(:study) { create_study! }
  # MCP を使えるのは AI の下書きの権限（spec.define か query.draft）のある試験だけ（DS-08 決定 12）。施設の権限に query.draft を足す
  let(:manager) { site_manager!(study, permissions: %w[study.read site.manage query.draft]) }
  let(:token) { issue_mcp_token!(manager, scopes: "edc.read edc.admin") }
  let(:rows) do
    [ { "site" => "01", "institution_code" => "1610000001", "name" => { "ja" => "架空 MCP 病院", "en" => "MCP Hospital" },
        "irb_approved" => true, "head_approved" => true }, # 確認の印は 2026-12-16 に日付から変えた
      { "site" => "02", "name" => { "ja" => "架空 MCP 医院" } } ]
  end

  before { https! }

  def plan!(rows = self.rows, who: token) = mcp_call(who, "site_plan", { study: study.oid, rows:, change_reason: "施設の一覧の登録（MCP）" })

  def apply!(plan, who: token, digest: nil)
    mcp_call(who, "site_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: digest || plan["plan_digest"] })
  end

  describe "UAT（効果 direct）", urs: %w[URS-MCP-004 URS-MCP-005 URS-SITE-001 URS-SITE-003] do
    it "plan では何も変えず、apply で試験への追加。記録は経路 mcp・AI 支援・plan の ID" do
      result = plan!
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      plan = body["plan"]
      expect(plan).to include("applicable" => true, "effect" => "direct")
      expect(body["summary"]).to eq("add" => 2, "change" => 0, "status" => 0, "unchanged" => 0)
      expect(body["changes"].map { _1["op"] }).to eq(%w[add add])
      expect(body["changes"]).to all(include("op", "path", "summary"))
      expect(result.dig("content", 0, "text")).to include(plan["plan_id"])
      expect(study_site(study, "01")).to be_nil

      applied = apply!(plan)
      expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
      expect(applied["structuredContent"]).to include("effect" => "direct", "ref" => plan["plan_id"])
      expect(study_site(study, "01")).to have_attributes(institution_code: "1610000001", name_en: "MCP Hospital", irb_approved: true,
                                                         head_approved: true, contract_signed: false)

      request_id = applied.dig("structuredContent", "request_id")
      events = audit_events(study.id, request_id:)
      expect(events.map(&:action)).to eq(%w[study_site.add study_site.add site_bulk.apply])
      expect(events).to all(have_attributes(channel: "mcp", origin: "ai_assisted", mcp_plan_id: plan["plan_id"]))
      expect(events.last.new_value).to include("kind" => "mcp", "plan_id" => plan["plan_id"])
      expect(audit_events(Study::GLOBAL_ID, request_id:)).to be_empty
      expect(error_code(apply!(plan))).to eq("PLAN_ALREADY_APPLIED")

      list = mcp_call(token, "site_list", { study: study.oid })["structuredContent"]
      expect(list).to include("total" => 2, "next_cursor" => nil)
      expect(list["items"]).to eq([ { "site" => "01", "name" => { "ja" => "架空 MCP 病院", "en" => "MCP Hospital" }, "status" => "pending",
                                      "subjects" => 0 },
                                    { "site" => "02", "name" => { "ja" => "架空 MCP 医院" }, "status" => "pending", "subjects" => 0 } ])
      expect(mcp_call(token, "site_list", { study: study.oid, status: "enrolling" })["structuredContent"]["items"]).to eq([])
    end

    it "施設番号を省いた行は 3 桁の連番で追加する（付けた番号は changes に出る。2026-12-16）" do
      body = plan!([ { "name" => { "ja" => "架空 MCP 診療所" } } ])["structuredContent"]
      expect(body.dig("plan", "applicable")).to be(true)
      expect(body["changes"]).to contain_exactly(include("op" => "add", "path" => "sites/001"))
      expect(apply!(body["plan"])["isError"]).to be_falsey
      expect(study_site(study, "001")).to have_attributes(name_ja: "架空 MCP 診療所", institution_code: start_with("S"))
    end

    it "準備中の施設を中止にし、中止した施設を準備中に戻せる。site_list は中止も返す（2026-12-16）" do
      expect(apply!(plan!["structuredContent"]["plan"])["isError"]).to be_falsey
      %w[cancelled pending cancelled].each do |to|
        body = plan!([ { "site" => "02", "status" => to } ])["structuredContent"]
        expect(body["changes"]).to contain_exactly(include("path" => "sites/02/status"))
        expect(apply!(body["plan"])["isError"]).to be_falsey
      end
      items = mcp_call(token, "site_list", { study: study.oid, status: "cancelled" })["structuredContent"]["items"]
      expect(items.map { _1["site"] }).to eq([ "02" ])
    end

    it "エラーのある plan は applicable false で PLAN_NOT_APPLICABLE。plan の後に施設が変われば PLAN_STALE（plan は未適用）" do
      bad = plan!([ { "site" => "01", "institution_code" => "S999999", "name" => { "ja" => "架空病院" } } ])["structuredContent"]
      expect(bad.dig("plan", "applicable")).to be(false)
      expect(bad.dig("plan", "validation", "errors")).to contain_exactly(include("path" => "rows/0/institution_code"))
      expect(error_code(apply!(bad["plan"]))).to eq("PLAN_NOT_APPLICABLE")

      plan = plan!["structuredContent"]["plan"]
      apply_bulk!(web_ctx(site_manager!(study)), study, [ { "site" => "02", "name" => { "ja" => "画面で先に追加した医院" } } ])
      expect(error_code(apply!(plan))).to eq("PLAN_STALE")
      expect(read_scope(study) { McpPlan.find_by(number: plan["plan_id"]) }.applied?).to be(false)
      expect(study_site(study, "01")).to be_nil
    end

    it "site_list は施設を限った付与ではその施設だけ。site_plan は site.manage と edc.admin のスコープが要る" do
      apply_bulk!(web_ctx(manager), study, rows)
      local = site_user!(study, study_site(study, "02").site_id, permissions: %w[study.read query.draft])
      items = mcp_call(issue_mcp_token!(local, scopes: "edc.read"), "site_list", { study: study.oid })["structuredContent"]["items"]
      expect(items.map { _1["site"] }).to eq(%w[02])

      expect(mcp_tools(issue_mcp_token!(manager, scopes: "edc.read"))).not_to include("site_plan")
      expect(mcp_tools(token)).to include("site_list", "site_plan", "site_apply")
    end
  end

  describe "本番（効果 request）", urs: %w[URS-MCP-004 URS-MCP-005] do
    it "site_apply は反映待ちの申請だけを作る。頼んだ本人（site.manage）が画面で確かめて反映し、申請 ID でたどれる" do
      with_edc_env("production") do
        plan = plan!["structuredContent"]["plan"]
        expect(plan["effect"]).to eq("request")

        applied = apply!(plan)
        expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
        out = applied["structuredContent"]
        expect(out).to include("effect" => "request", "ref" => match(/\ACR-[0-9]+\z/))
        cr = read_scope(study) { ChangeRequest.find(out["ref"].delete_prefix("CR-").to_i) }
        expect(out["approval_url"]).to eq("https://www.example.com/studies/#{study.id}/requests/#{cr.id}")
        expect(cr).to have_attributes(kind: "site_bulk", status: "pending", channel: "mcp", origin: "ai_assisted",
                                      mcp_plan_id: plan["plan_id"], requested_by: manager.id)
        expect(study_site(study, "01")).to be_nil
        created = audit_events(study.id, request_id: out["request_id"])
        expect(created.map(&:action)).to eq(%w[change_request.create])
        expect(created.first).to have_attributes(channel: "mcp", mcp_plan_id: plan["plan_id"], target_id: cr.id)
        expect(audit_events(Study::GLOBAL_ID, request_id: out["request_id"])).to be_empty

        ctx = web_ctx(manager) # 頼んだ本人が確かめて反映する（2026-12-12 のユーザーの決定）
        result = ChangeRequests::Approve.call(ctx, study: study.id, request: cr.id)
        expect(result).to be_success
        expect(study_site(study, "01")).to be_present
        approved = audit_events(study.id, request_id: ctx.request_id)
        expect(approved.map(&:action)).to eq(%w[study_site.add study_site.add change_request.approve site_bulk.apply])
        expect(approved.last.new_value).to include("change_request" => cr.id, "plan_id" => plan["plan_id"])
        expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id)).to be_empty
      end
    end

    it "申請の後に施設が変われば承認できない（STALE_OBJECT）。plan の後に変われば申請も作れない（PLAN_STALE）" do
      with_edc_env("production") do
        plan = plan!["structuredContent"]["plan"]
        cr_ref = apply!(plan).dig("structuredContent", "ref")
        apply_bulk!(web_ctx(site_manager!(study)), study, [ { "site" => "01", "name" => { "ja" => "画面で先に追加した病院" } } ])
        result = ChangeRequests::Approve.call(web_ctx(manager), study: study.id, request: cr_ref.delete_prefix("CR-").to_i)
        expect(result.code).to eq(:STALE_OBJECT)

        plan2 = plan!([ { "site" => "03", "name" => { "ja" => "架空 MCP 第三病院" } } ])["structuredContent"]["plan"]
        apply_bulk!(web_ctx(site_manager!(study)), study, [ { "site" => "03", "name" => { "ja" => "画面で先に追加した第三病院" } } ])
        expect(error_code(apply!(plan2))).to eq("PLAN_STALE")
        expect(read_scope(study) { ChangeRequest.where(study_id: study.id).count }).to eq(1)
      end
    end
  end
end
