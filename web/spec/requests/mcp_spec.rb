# frozen_string_literal: true

require "rails_helper"

# MCP サーバ（DS-08）を SDK の Streamable HTTP を通して確かめる（mcp/prototype_rb/test_server.rb を移したもの。DS-08 12 章）
RSpec.describe "MCP サーバ", type: :request do
  let!(:study) { create_study! }
  let!(:other) { create_study! }
  let(:dm) { builder!(study) }
  let(:token) { issue_mcp_token!(dm) }

  before { https! }

  describe "HTTP・認可" do
    it "保護リソースのメタデータ（RFC 9728）と認可サーバのメタデータ（RFC 8414）", urs: "URS-MCP-001" do
      %w[/.well-known/oauth-protected-resource/mcp /.well-known/oauth-protected-resource].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include("resource" => "https://www.example.com/mcp",
                                                "authorization_servers" => [ "https://www.example.com" ])
        expect(response.parsed_body["scopes_supported"]).to include("edc.read", "edc.build")
      end
      get "/.well-known/oauth-authorization-server"
      meta = response.parsed_body
      expect(meta).to include("issuer" => "https://www.example.com", "code_challenge_methods_supported" => %w[S256],
                              "token_endpoint" => "https://www.example.com/oauth/token",
                              "authorization_response_iss_parameter_supported" => true)
      expect(meta).not_to have_key("registration_endpoint") # 動的クライアント登録はしない
    end

    it "トークンなし・無効なトークン・失効したトークン・別の resource のトークンは 401", urs: "URS-MCP-001" do
      status, = mcp_rpc(nil, "tools/list")
      expect(status).to eq(401)
      expect(response.headers["WWW-Authenticate"]).to include("resource_metadata=", "/.well-known/oauth-protected-resource/mcp")

      expect(mcp_rpc("not-a-token", "tools/list").first).to eq(401)
      expect(response.headers["WWW-Authenticate"]).to include("invalid_token")

      other_resource = issue_mcp_token!(dm, resource: "https://other.example/mcp")
      expect(mcp_rpc(other_resource, "tools/list").first).to eq(401)

      expect(mcp_rpc(token, "tools/list").first).to eq(200)
      family = OauthAccessToken.by_token(token).family
      Identity::OauthGrants.revoke!(family, "user_revoked")
      expect(mcp_rpc(token, "tools/list").first).to eq(401)
    end

    it "ロック中・無効の利用者のトークンは 401。期限切れのトークンも 401" do
      expect(mcp_rpc(token, "tools/list").first).to eq(200)
      setup_scope([]) { User.find(dm.id).update!(locked_at: Time.current, lock_reason: "failed_attempts") }
      expect(mcp_rpc(token, "tools/list").first).to eq(401)

      user = builder!(study)
      expired = issue_mcp_token!(user, expires_in: 900)
      travel 16.minutes do
        expect(mcp_rpc(expired, "tools/list").first).to eq(401)
      end
    end

    it "Host が環境の FQDN でなければ拒否する（DNS リバインディング対策）" do
      status, = mcp_rpc(token, "tools/list", headers: { "HOST" => "evil.example" })
      expect(status).to eq(403)
    end

    it "ステートレス: initialize で Mcp-Session-Id を出さず、サーバ名と instructions を返す。通知は 202" do
      status, data = mcp_rpc(token, "initialize", { protocolVersion: "2025-06-18", capabilities: {},
                                                    clientInfo: { name: "rspec", version: "0" } })
      expect(status).to eq(200)
      expect(response.headers["Mcp-Session-Id"]).to be_nil
      expect(data.dig("result", "serverInfo", "name")).to eq("daybraik")
      expect(data.dig("result", "instructions")).to include("whoami")
      post "/mcp", params: JSON.generate({ jsonrpc: "2.0", method: "notifications/initialized" }),
                   headers: { "CONTENT_TYPE" => "application/json", "Accept" => "application/json, text/event-stream",
                              "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:accepted)
    end

    it "/mcp の下の別のパスは 404" do
      post "/mcp/other", params: "{}", headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:not_found)
    end

    it "最後の利用の日時をトークンと利用者に残す（1 時間に 1 回まで）" do
      mcp_rpc(token, "tools/list")
      first = OauthAccessToken.by_token(token).last_used_at
      expect(first).to be_present
      expect(User.find(dm.id).last_used_at).to be_within(5.seconds).of(first)
      mcp_rpc(token, "tools/list")
      expect(OauthAccessToken.by_token(token).last_used_at).to eq(first)
    end
  end

  describe "ツールの一覧" do
    it "環境で公開 ∩ スコープ ∩ ロールの権限（作ったツールだけ）", urs: %w[URS-MCP-001 URS-MCP-006] do
      expect(mcp_tools(token)).to eq(%w[library_get library_list protocol_get release_status role_list site_list spec_apply spec_get
                                        spec_plan spec_review_list spec_validate study_get study_list whoami])

      expect(mcp_tools(issue_mcp_token!(dm, scopes: "edc.read"))).to eq(%w[protocol_get release_status role_list site_list spec_get study_get
                                                                           study_list whoami])
      # AI の下書きの権限（spec.define か query.draft）がなければ、どのツールも見えない（DS-08 決定 12）
      reader = builder!(study, permissions: %w[study.read])
      expect(mcp_tools(issue_mcp_token!(reader))).to eq([])
    end

    it "定義（inputSchema・outputSchema・annotations）は tools.yaml の生成物のとおり" do
      _, data = mcp_rpc(token, "tools/list")
      tool = data.dig("result", "tools").find { _1["name"] == "spec_apply" }
      definition = Mcp::Policy.tool("spec_apply").definition
      expect(tool["inputSchema"].except("$schema")).to eq(definition["inputSchema"]) # SDK が $schema を足す
      expect(tool["outputSchema"].except("$schema")).to eq(definition["outputSchema"])
      expect(tool.dig("annotations", "destructiveHint")).to be(true)
    end

    it "本番では試験の設定（spec）を変えるツールを一覧に出さず、直に呼んでも断る（policy.json の production は none。DB も拒む）",
       urs: %w[URS-MCP-001 URS-MCP-006 URS-REL-002] do
      full = issue_mcp_token!(dm, scopes: "edc.read edc.build edc.data")
      revisions = -> { read_scope(study) { [ StudyVersion.where(study_id: study.id).count, McpPlan.where(study_id: study.id).count ] } }
      before = revisions.call
      with_edc_env("production") do
        tools = mcp_tools(full)
        expect(tools).to include("spec_get", "study_get", "protocol_get") # 原本は本番でも渡す（公開パッケージで受け取ったもの）
        expect(tools & %w[spec_validate spec_plan spec_apply spec_review_list library_list library_get release_plan release_apply
                          uat_testdata_plan uat_testdata_apply uat_check_run]).to eq([])
        %w[spec_plan spec_apply spec_validate].each do |name|
          _, data = mcp_rpc(full, "tools/call", { name:, arguments: { study: study.oid, spec_yaml: "study: {}", plan_id: "pln_x", plan_digest: "x" } })
          expect(data.dig("error", "code")).to eq(-32_602), "#{name}: #{data.inspect[0, 300]}"
          expect(data["result"]).to be_nil
        end
        # 一覧に出すかの判定（Mcp::Endpoint）を通らずに呼ばれても、呼び出しの確かめ（Mcp::Dispatcher）が環境で断る
        auth = Struct.new(:scopes, :claims).new(%w[edc.read edc.build edc.data], { "user_id" => dm.id })
        response = Mcp::Dispatcher.call("spec_plan", { "study" => study.oid, "spec_yaml" => "study: {}" }, Struct.new(:auth_info).new(auth))
        expect(response.structured_content.dig("error", "code")).to eq("NOT_AVAILABLE_IN_ENV")
      end
      expect(revisions.call).to eq(before)
    end

    it "見えないツール・存在しないツールの呼び出しは JSON-RPC のエラー -32602" do
      reader_token = issue_mcp_token!(builder!(study, permissions: %w[study.read]))
      _, data = mcp_rpc(reader_token, "tools/call", { name: "spec_plan", arguments: { study: study.oid } })
      expect(data.dig("error", "code")).to eq(-32_602)
      expect(data["result"]).to be_nil
      _, data = mcp_rpc(token, "tools/call", { name: "no_such_tool", arguments: {} })
      expect(data.dig("error", "code")).to eq(-32_602)
    end
  end

  describe "MCP を使える人と試験（AI の下書きの権限。2026-12-12 のユーザーの決定、DS-08 決定 12）", urs: %w[URS-MCP-001 URS-MCP-006] do
    it "どの試験でも spec.define・query.draft を持たない人は、トークンがあってもツールが見えず、呼べない" do
      crc = builder!(study, permissions: %w[study.read data.view])
      crc_token = issue_mcp_token!(crc, scopes: "edc.read edc.data")
      expect(mcp_tools(crc_token)).to eq([])
      _, data = mcp_rpc(crc_token, "tools/call", { name: "whoami", arguments: {} })
      expect(data.dig("error", "code")).to eq(-32_602)

      # 一覧の絞り込みをすり抜けて呼ばれても、ツールの処理の前に断る
      allow(Mcp::Policy).to receive(:visible).and_return(Mcp::Policy.published.select { Mcp::Tools::REGISTRY.key?(_1.name) })
      result = mcp_call(crc_token, "whoami")
      expect(error_code(result)).to eq("PERMISSION_DENIED")
      expect(result.dig("structuredContent", "error", "message")).to include("AI の下書きを作れる権限")
    end

    it "試験 A で CRC、試験 B で DM の人は、B だけで使える（A は試験の一覧に出さず、A を指定すると断る）" do
      grant!(dm, create_role!(other, code: "CRC", permissions: %w[study.read data.view]))
      items = mcp_call(token, "study_list")["structuredContent"]["items"]
      expect(items.map { _1["study"] }).to eq([ study.oid ])

      denied = mcp_call(token, "study_get", { study: other.oid })
      expect(error_code(denied)).to eq("PERMISSION_DENIED")
      expect(denied.dig("structuredContent", "error", "message")).to include("試験 #{other.oid}", "MCP では使えません")
      expect(mcp_call(token, "study_get", { study: study.oid })["isError"]).to be_falsey

      # ロールのない試験は今までどおり NOT_FOUND（試験の有無を漏らさない）
      third = create_study!
      expect(error_code(mcp_call(token, "study_get", { study: third.oid }))).to eq("NOT_FOUND")
    end
  end

  describe "共通のツールとエラーの形" do
    it "whoami: 環境・利用者・スコープ。request_id は X-Request-Id と同じ", urs: "URS-AUD-002" do
      result = mcp_call(token, "whoami")
      body = result["structuredContent"]
      expect(body).to include("env" => "dev", "user" => { "login" => dm.login, "name" => dm.name_ja },
                              "scopes" => %w[edc.build edc.read])
      expect(body["request_id"]).to match(/\Areq_[0-9A-Z]{26}\z/).and eq(response.headers["X-Request-Id"])
      expect(JSON.parse(result["content"].last["text"])).to eq(body) # 古いクライアント向けに本文にも同じ JSON
    end

    it "study_list: study.read のある試験だけ。盲検は MCP の値、ロールのコード" do
      body = mcp_call(token, "study_list")["structuredContent"]
      expect(body["items"]).to eq([ { "study" => study.oid, "name" => { "ja" => study.name_ja }, "regulatory_category" => "gcp",
                                      "blinding" => "double_blind", "status" => "setup", "my_roles" => %w[DM] } ])
      expect(body).to include("total" => 1, "next_cursor" => nil)
      expect(mcp_call(token, "study_list", { status: "active" })["structuredContent"]["items"]).to eq([])
    end

    it "study_list のページング: next_cursor で次のページ。条件の違う cursor は INVALID_INPUT" do
      grant!(dm, create_role!(other, code: "DM", permissions: %w[study.read spec.define]))
      first = mcp_call(token, "study_list", { page_size: 1 })["structuredContent"]
      expect(first["items"].size).to eq(1)
      expect(first["total"]).to eq(2)
      second = mcp_call(token, "study_list", { page_size: 1, cursor: first["next_cursor"] })["structuredContent"]
      expect(second["items"].map { _1["study"] }).not_to eq(first["items"].map { _1["study"] })
      expect(second["next_cursor"]).to be_nil
      result = mcp_call(token, "study_list", { page_size: 1, cursor: first["next_cursor"], status: "setup" })
      expect(error_code(result)).to eq("INVALID_INPUT")
      expect(error_code(mcp_call(token, "study_list", { cursor: "!!" }))).to eq("INVALID_INPUT")
    end

    it "study_get・role_list: 権限と版。ロールのない試験は NOT_FOUND（試験の有無を漏らさない）" do
      body = mcp_call(token, "study_get", { study: study.oid })["structuredContent"]
      expect(body).to include("study" => study.oid, "blinding" => "double_blind", "my_permissions" => %w[spec.define study.read],
                              "versions" => { "draft_revision" => nil, "uat_version" => nil, "published_version" => nil })
      roles = mcp_call(token, "role_list", { study: study.oid })["structuredContent"]["roles"]
      expect(roles.map { _1["role"] }).to include("DM")

      [ other.oid, "NO-SUCH-STUDY" ].each do |oid|
        result = mcp_call(token, "study_get", { study: oid })
        expect(result["isError"]).to be(true)
        expect(error_code(result)).to eq("NOT_FOUND")
      end
    end

    it "入力の誤りは INVALID_INPUT と箇所（SDK の文面ではない）。request_id 付き", urs: "URS-MCP-006" do
      result = mcp_call(token, "whoami", { unexpected: 1 })
      expect(error_code(result)).to eq("INVALID_INPUT")
      expect(result.dig("structuredContent", "request_id")).to start_with("req_")

      result = mcp_call(token, "study_get", {})
      expect(error_code(result)).to eq("INVALID_INPUT")
      expect(result.dig("structuredContent", "error", "details", "errors")).to be_present

      errors = mcp_call(token, "study_list", { page_size: 0 }).dig("structuredContent", "error", "details", "errors")
      expect(errors.map { _1["path"] }).to include("/page_size")
    end

    it "権限のない試験では PERMISSION_DENIED（試験のロールはあるが権限がない）" do
      grant!(dm, create_role!(other, code: "CRC", permissions: %w[subject.read]))
      result = mcp_call(token, "spec_get", { study: other.oid, version: "draft" })
      expect(error_code(result)).to eq("PERMISSION_DENIED")
    end

    it "呼び出しが多すぎれば RATE_LIMITED" do
      allow(Mcp::Settings).to receive(:rate_per_minute).and_return(2)
      2.times { expect(mcp_call(token, "whoami")["isError"]).to be_falsey }
      expect(error_code(mcp_call(token, "whoami"))).to eq("RATE_LIMITED")
    end

    it "想定外の失敗は INTERNAL だけを返す（内容は返さない）" do
      allow(Mcp::Tools::Whoami).to receive(:call).and_raise(RuntimeError, "秘密の内部の情報")
      result = mcp_call(token, "whoami")
      expect(error_code(result)).to eq("INTERNAL")
      expect(result.to_s).not_to include("秘密の内部の情報")
    end

    it "処理時間（既定 30 秒）を超えた DB の文は止めて INTERNAL（DS-08 9 章）" do
      allow(Mcp::Settings).to receive(:time_limit).and_return(0.05)
      allow(Mcp::Tools::Whoami).to receive(:call) do |call|
        Db::Scope.read(call.ctx, studies: []) { ApplicationRecord.lease_connection.select_value("SELECT pg_sleep(0.5)") }
      end
      result = mcp_call(token, "whoami")
      expect(error_code(result)).to eq("INTERNAL")
      expect(result.dig("structuredContent", "error", "message")).to include("0.05")
    end

    it "運用ログにトークン・引数の値を残さない", urs: "URS-MCP-006" do
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      allow(Rails).to receive(:logger).and_return(logger)
      mcp_call(token, "spec_validate", { study: study.oid, spec_yaml: sample_yaml(study.oid) })
      mcp_call(token, "whoami")
      log = io.string
      expect(log).to include("[mcp]", "spec_validate")
      expect(log).not_to include(token)
      expect(log).not_to include("XY-123") # spec の中身
    end
  end

  describe "試験定義（spec_get・spec_validate・spec_plan・spec_apply）", urs: %w[URS-MCP-002 URS-MCP-004 URS-MCP-005 URS-MCP-009] do
    let(:yaml) { sample_yaml(study.oid) }

    def plan!(spec_yaml = yaml, base: nil, who: token, reason: "MCP からの作成（プロトコル 1.0）")
      mcp_call(who, "spec_plan", { study: study.oid, spec_yaml:, base_revision: base, change_reason: reason,
                                   source_documents: [ "プロトコル 1.0" ] })
    end

    def apply!(plan, who: token, digest: nil)
      mcp_call(who, "spec_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: digest || plan["plan_digest"] })
    end

    it "検証 → plan → apply で下書きの r1。監査証跡に経路 mcp・AI 支援・plan の ID" do
      validation = mcp_call(token, "spec_validate", { study: study.oid, spec_yaml: yaml })["structuredContent"]
      expect(validation.dig("validation", "errors")).to eq([])
      expect(validation["counts"]).to include("forms" => be_positive, "items" => be_positive)

      result = plan!
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      plan = body["plan"]
      expect(plan).to include("applicable" => true, "effect" => "direct", "expires_in_minutes" => 30)
      expect(plan["plan_id"]).to match(/\Apln_[0-9A-Z]{26}\z/)
      expect(plan["plan_digest"]).to match(/\Asha256:[0-9a-f]{64}\z/)
      expect(body["changes"]).to all(include("op", "path", "summary"))
      expect(body["changes"].first).not_to have_key("key")
      expect(body["summary"]).to be_present
      expect(read_scope(study) { StudyVersion.latest_draft(study.id) }).to be_nil # plan では何も変えない

      applied = apply!(plan)
      expect(applied["isError"]).to be_falsey
      # 作った改訂の AI 支援要素をレビューする画面（版の詳細の「AI の変更とレビュー」。DS-03 8.3）
      expect(applied["structuredContent"]).to include("effect" => "direct", "ref" => "r1",
                                                      "approval_url" => "#{Mcp::Settings.base_url}/studies/#{study.id}/versions/r1#elements")
      version = read_scope(study) { StudyVersion.latest_draft(study.id) }
      expect(version).to have_attributes(seq: 1, channel: "mcp", mcp_plan_id: plan["plan_id"])
      event = audit_events(study.id).find { _1.action == "spec_version.create" }
      expect(event).to have_attributes(channel: "mcp", origin: "ai_assisted", mcp_plan_id: plan["plan_id"],
                                       request_id: applied.dig("structuredContent", "request_id"))
      stored = read_scope(study) { McpPlan.find_by(number: plan["plan_id"]) }
      expect(stored).to have_attributes(applied?: true, created_by: dm.id, env: "dev", tool: "spec_plan")
      expect(stored.client).to be_present

      expect(error_code(apply!(plan))).to eq("PLAN_ALREADY_APPLIED")
      draft = mcp_call(token, "spec_get", { study: study.oid, version: "draft" })["structuredContent"]
      expect(draft).to include("version" => "r1", "revision" => 1, "spec_yaml" => yaml)
      part = mcp_call(token, "spec_get", { study: study.oid, version: "r1", sections: %w[codelists] })["structuredContent"]
      expect(YAML.safe_load(part["spec_yaml"]).keys).to contain_exactly("spec_version", "codelists")
      expect(error_code(mcp_call(token, "spec_get", { study: study.oid, version: "r9" }))).to eq("NOT_FOUND")
    end

    it "plan_digest の違い・他人の plan・ない plan・エラーのある plan は適用できず、plan は未適用のまま" do
      plan = plan!["structuredContent"]["plan"]
      expect(error_code(apply!(plan, digest: "sha256:#{'0' * 64}"))).to eq("PLAN_DIGEST_MISMATCH")
      expect(error_code(apply!(plan, who: issue_mcp_token!(builder!(study))))).to eq("PLAN_OWNER_MISMATCH")
      expect(error_code(apply!(plan.merge("plan_id" => Edc::Ids.plan_id)))).to eq("PLAN_NOT_FOUND")
      expect(read_scope(study) { McpPlan.find_by(number: plan["plan_id"]) }.applied?).to be(false)

      bad = plan!(yaml.sub(/^  oid: #{study.oid}$/, "  oid: OTHER-001"))["structuredContent"]
      expect(bad.dig("plan", "applicable")).to be(false)
      expect(bad.dig("plan", "validation", "errors")).to be_present
      expect(error_code(apply!(bad["plan"]))).to eq("PLAN_NOT_APPLICABLE")
      expect(apply!(plan)["isError"]).to be_falsey # 期限内なら最初の plan はまだ適用できる
    end

    it "plan の後に下書きが更新されていれば PLAN_STALE（トランザクションごと取り消し、plan は未適用）" do
      plan = plan!["structuredContent"]["plan"]
      apply_spec!(web_ctx(dm), study, yaml) # 画面から先に r1 を作る
      expect(error_code(apply!(plan))).to eq("PLAN_STALE")
      expect(read_scope(study) { McpPlan.find_by(number: plan["plan_id"]) }.applied?).to be(false)

      # 次の改訂（base r1）。MCP の変更は AI 支援になる（DS-03 8.1）
      changed = yaml.sub("{ja: 架空薬 XY-123 の第 II 相", "{ja: 架空薬 XY-123（改訂）の第 II 相")
      expect(changed).not_to eq(yaml)
      plan2 = plan!(changed, base: 1)["structuredContent"]
      expect(plan2.dig("plan", "applicable")).to be(true), plan2.dig("plan", "validation").inspect
      expect(apply!(plan2["plan"])["structuredContent"]["ref"]).to eq("r2")
    end

    it "spec_review_list: 最新の改訂の AI 支援要素の状態と、差し戻しの理由（日付・番号は伏せる）・前の内容に戻した改訂", urs: "URS-PRT-005" do
      empty = mcp_call(token, "spec_review_list", { study: study.oid })["structuredContent"]
      expect(empty).to include("counts" => { "unreviewed" => 0, "approved" => 0, "rejected" => 0 }, "items" => [])
      expect(empty).not_to have_key("revision")
      apply_spec!(web_ctx(dm), study, yaml)
      lead = reviewer!(study)
      call!(StudyBuild::RecordReview, web_ctx(lead), study:, revision: 1, keys: :all, comment: "照合済み")
      changed = mutate_yaml(yaml) { find_item(_1, "DM", "AGE")["derivation"] = "age(DM.BRTHDAT, IC.DSSTDAT) + 1" }
      expect(apply!(plan!(changed, base: 1)["structuredContent"]["plan"])["isError"]).to be_falsey
      call!(StudyBuild::RejectElement, web_ctx(lead), study:, revision: 2, key: "item:DM.AGE",
                                                      reason: "プロトコル 2026-11-01 版の 5.1 節と違う（被験者 100123 の例）")

      body = mcp_call(token, "spec_review_list", { study: study.oid })["structuredContent"]
      expect(body).to include("revision" => 3, "url" => "#{Mcp::Settings.base_url}/studies/#{study.id}/versions/r3#elements",
                              "counts" => { "unreviewed" => 0, "approved" => 1, "rejected" => 1 }, "total" => 2)
      rejected = body["items"].find { _1["state"] == "rejected" }
      expect(rejected).to include("element" => "item:DM.AGE", "name" => "AGE 年齢（同意取得時）", "op" => "change",
                                  "rejected_in" => 2, "reverted_revision" => 3)
      expect(rejected["comment"]).to eq("プロトコル [日付]版の 5.1 節と違う（被験者 [番号] の例）") # 日付の後の空白も日付の一部
      expect(body["items"].find { _1["state"] == "approved" }).to include("element" => "item:AE.AEIRR", "comment" => "照合済み")

      only = mcp_call(token, "spec_review_list", { study: study.oid, status: %w[rejected], page_size: 1 })["structuredContent"]
      expect(only["items"].map { _1["element"] }).to eq([ "item:DM.AGE" ])
      expect(only["counts"]).to include("approved" => 1) # 件数は絞り込みの前
    end

    it "plan は MCP からだけ作れ、apply 中の plan なしに MCP の経路で下書きは作れない（DB が止める）" do
      ctx = RequestContext.mcp(actor: dm, request_id: Edc::Ids.request_id)
      result = apply_spec(ctx, study, yaml)
      expect(result).to be_failure
      expect(result.code).to eq(:PERMISSION_DENIED)
    end
  end

  describe "CRF ライブラリ（library_list・library_get）" do
    let(:manager_role) { create_global_role!(code: "LIB_MGR", permissions: %w[library.manage]) }
    let(:fragment) do
      <<~YAML
        forms:
          - oid: AEX
            name: {ja: 有害事象（ライブラリ）, en: Adverse Events}
            item_groups:
              - oid: AEX_MAIN
                items:
                  - oid: AETERM
                    label: {ja: 有害事象名, en: Term}
                    data_type: text
                    length: 200
      YAML
    end

    it "承認済みの版だけを一覧し、spec YAML の断片で返す" do
      registrant = create_user!.tap { grant!(_1, manager_role, study: nil) }
      approver = create_user!.tap { grant!(_1, manager_role, study: nil) }
      registered = Library::Register.call(web_ctx(registrant), fragment_yaml: fragment, description: "AE の基本形")
      expect(registered).to be_success, registered.inspect
      form = registered.value[:form]
      expect(mcp_call(token, "library_list", { study: study.oid })["structuredContent"]["items"]).to eq([])

      Library::Decide.call(web_ctx(approver), form:, decision: "approve", comment: nil)
      list = mcp_call(token, "library_list", { study: study.oid, keyword: "aex" })["structuredContent"]
      expect(list["items"]).to eq([ { "form_oid" => "AEX", "version" => 1, "name" => { "ja" => "有害事象（ライブラリ）", "en" => "Adverse Events" },
                                      "description" => "AE の基本形", "sha256" => LibraryForm.find(form.id).content_sha256_hex } ])
      got = mcp_call(token, "library_get", { study: study.oid, form_oid: "AEX" })["structuredContent"]
      expect(YAML.safe_load(got["spec_yaml"])["forms"].first["oid"]).to eq("AEX")
      expect(error_code(mcp_call(token, "library_get", { study: study.oid, form_oid: "AEX", version: 2 }))).to eq("NOT_FOUND")
    end
  end
end
