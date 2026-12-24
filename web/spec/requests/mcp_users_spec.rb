# frozen_string_literal: true

require "rails_helper"

# MCP の利用者のツール（DS-02 9 章、DS-08 6.3。段階 17 の 17-2）: user_list・user_plan・user_apply。
# UAT（開発は UAT と同じ）は plan → apply で付与・取り消しを反映し、新しい人は本人確認待ちに入れる（アカウントは作らない）。
# 本番は申請だけを作り、画面の承認で反映する（新しい人は承認の後に本人確認待ち）。本人確認待ちは、人が試験の利用者の画面で
# 本人確認を記録して招待する（画面の招待と同じ処理）か取り消す（2026-12-19 のユーザーの決定）
RSpec.describe "MCP の利用者のツール", type: :request do
  let!(:study) { create_study! }
  let!(:site01) { create_site!(study, code: "01") }
  # MCP を使えるのは AI の下書きの権限（spec.define か query.draft）のある試験だけ（DS-08 決定 12）
  let!(:um_role) { create_role!(study, code: "UM", permissions: %w[study.read user.manage query.draft]) }
  let!(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
  let!(:mon_role) { create_role!(study, code: "MON", permissions: %w[study.read data.view]) }
  let(:manager) { create_user!.tap { grant!(_1, um_role) } }
  let(:token) { issue_mcp_token!(manager, scopes: "edc.read edc.admin") }
  let(:existing) { create_user! }
  let(:leaver) { create_user!.tap { grant!(_1, mon_role) } }
  let(:rows) do
    [ { "action" => "grant", "email" => existing.email.upcase, "role" => "MON" },
      { "action" => "grant", "email" => "New.CRC@example.org", "name" => "架空 新しい CRC", "role" => "CRC", "site" => "01" },
      { "action" => "revoke", "email" => leaver.email, "role" => "MON" } ]
  end

  before { https! }

  def plan!(rows = self.rows, who: token) = mcp_call(who, "user_plan", { study: study.oid, rows:, change_reason: "施設の担当者の登録（MCP）" })

  def apply!(plan, who: token, digest: nil)
    mcp_call(who, "user_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: digest || plan["plan_digest"] })
  end

  def pending_rows = read_scope(study) { PendingInvitation.where(study_id: study.id).order(:id).to_a }
  def held(user) = read_scope(study) { RoleAssignment.active.where(study_id: study.id, user_id: user.id).joins(:role).pluck("roles.code") }
  def user_by_email(email) = User.find_by("lower(email) = ?", email.downcase)

  describe "UAT（効果 direct）", urs: %w[URS-MCP-004 URS-MCP-005 URS-USR-004] do
    it "plan では何も変えず、apply で付与・取り消しを反映し、新しい人は本人確認待ちだけ（アカウント・付与・メールなし）" do
      result = plan!
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      plan = body["plan"]
      expect(plan).to include("applicable" => true, "effect" => "direct")
      expect(body["summary"]).to eq("invite" => 1, "grant" => 1, "revoke" => 1, "unchanged" => 0)
      expect(body["changes"].map { _1["op"] }).to eq(%w[remove add add]) # 取り消し → 付与 → 本人確認待ち
      expect(body["changes"].last["path"]).to eq("users/New.CRC@example.org/CRC@01")
      expect(body["changes"].last["summary"]).to eq("New.CRC@example.org（架空 新しい CRC）を本人確認待ちに入れる: CRC（施設 01）")
      expect(held(existing)).to eq([])

      sent_mails.clear
      applied = apply!(plan)
      expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
      out = applied["structuredContent"]
      expect(out).to include("effect" => "direct", "ref" => plan["plan_id"],
                             "approval_url" => "https://www.example.com/studies/#{study.id}/members")
      expect(held(existing)).to eq(%w[MON])
      expect(held(leaver)).to eq([])
      expect(user_by_email("new.crc@example.org")).to be_nil
      expect(sent_mails).to be_empty
      expect(pending_rows).to contain_exactly(
        have_attributes(email: "New.CRC@example.org", name_ja: "架空 新しい CRC", role_id: crc_role.id, site_id: site01, status: "pending",
                        channel: "mcp", origin: "ai_assisted", mcp_plan_id: plan["plan_id"], created_by: manager.id,
                        reason: "施設の担当者の登録（MCP）")
      )

      events = audit_events(study.id, request_id: out["request_id"])
      expect(events.map(&:action)).to eq(%w[role_assignment.revoke role_assignment.grant pending_invitation.create user_bulk.apply])
      expect(events).to all(have_attributes(channel: "mcp", origin: "ai_assisted", mcp_plan_id: plan["plan_id"]))
      expect(events.last.new_value).to include("kind" => "mcp", "plan_id" => plan["plan_id"],
                                               "summary" => include("invite" => 1, "grant" => 1, "revoke" => 1))
      expect(audit_events(Study::GLOBAL_ID, request_id: out["request_id"])).to be_empty # 全体の区画（アカウント）は書かない
      expect(error_code(apply!(plan))).to eq("PLAN_ALREADY_APPLIED")

      # 同じ行をもう一度計画すると、付与済み・本人確認待ち済みは変更なし。取り消した付与は警告だけ
      again = plan!["structuredContent"]
      expect(again["summary"]).to include("invite" => 0, "grant" => 0, "revoke" => 0, "unchanged" => 3)
      expect(again.dig("plan", "applicable")).to be(false)
      expect(again.dig("plan", "validation", "warnings")).to contain_exactly(include("path" => "rows/2"))
    end

    it "user_list は有効な付与ごと（施設・有効）。施設・ロールでしぼれる。本人確認待ちは出さない" do
      expect(apply!(plan!["structuredContent"]["plan"])["isError"]).to be_falsey
      crc = create_user!.tap { grant!(_1, crc_role, site_id: site01) }
      list = mcp_call(token, "user_list", { study: study.oid })["structuredContent"]
      expect(list).to include("total" => 3, "next_cursor" => nil)
      expect(list["items"]).to contain_exactly(
        include("login" => manager.login, "role" => "UM", "site" => nil, "active" => true),
        include("login" => existing.login, "role" => "MON", "site" => nil, "active" => true),
        include("login" => crc.login, "role" => "CRC", "site" => "01", "active" => true)
      )
      expect(list["items"]).to all(satisfy { !_1.key?("training_complete") })
      expect(list["items"].map { _1["login"] }).not_to include(a_string_matching(/new\.crc/i))
      only = mcp_call(token, "user_list", { study: study.oid, site: "01", role: "CRC" })["structuredContent"]["items"]
      expect(only).to contain_exactly(include("login" => crc.login))
      expect(mcp_call(token, "user_list", { study: study.oid, site: "99" })["structuredContent"]["items"]).to eq([])
    end

    it "行のエラー: 知らないロール・施設単位のロールの施設なし・無効のアカウント・新しい人の氏名なし・重複・最後の管理者の取り消し・" \
       "ほかの人の前のログイン ID（2026-12-19）" do
      disabled = create_user!(status: "disabled", disabled_at: Time.current, disabled_reason: "admin")
      # メールを変えた人の前のログイン ID（メールの形）は、ほかの人の招待に使えない（URS-ESG-004）
      moved = create_user!
      setup_scope([]) do
        moved.update!(email: "Old.Address@example.org", login: "old.address@example.org")
        moved.update!(email: "new.address@example.org", login: "new.address@example.org")
      end
      bad = plan!([ { "action" => "grant", "email" => "a@example.org", "name" => "架空 a", "role" => "NONE" },
                    { "action" => "grant", "email" => "b@example.org", "name" => "架空 b", "role" => "CRC" },
                    { "action" => "grant", "email" => disabled.email, "role" => "MON" },
                    { "action" => "grant", "email" => "c@example.org", "role" => "MON" },
                    { "action" => "grant", "email" => "d@example.org", "name" => "架空 d", "role" => "MON" },
                    { "action" => "grant", "email" => "D@example.org", "name" => "架空 d", "role" => "MON" },
                    { "action" => "revoke", "email" => manager.email, "role" => "UM" },
                    { "action" => "grant", "email" => "OLD.address@example.org", "name" => "架空 別の人", "role" => "MON" } ])["structuredContent"]
      expect(bad.dig("plan", "applicable")).to be(false)
      errors = bad.dig("plan", "validation", "errors")
      expect(errors.map { _1["path"] }).to contain_exactly(
        "rows/0/role", "rows/1/site", "rows/2/email", "rows/3/name", "rows/5", "rows/6", "rows/7/email"
      )
      expect(errors.find { _1["path"] == "rows/7/email" }["message"]).to include("前に使われていた")
      expect(error_code(apply!(bad["plan"]))).to eq("PLAN_NOT_APPLICABLE")
    end

    it "範囲「試験」の権限を持つロールを施設を限って付与する行はエラー（全施設や施設のモニターはよい。DS-01 5.1。2026-12-21）",
       urs: "URS-USR-002" do
      create_role!(study, code: "STAT", permissions: %w[study.read export.blinded])
      bad = plan!([ { "action" => "grant", "email" => existing.email, "role" => "STAT", "site" => "01" },
                    { "action" => "grant", "email" => "e@example.org", "name" => "架空 e", "role" => "STAT", "site" => "01" },
                    { "action" => "grant", "email" => "f@example.org", "name" => "架空 f", "role" => "STAT" },
                    { "action" => "grant", "email" => "g@example.org", "name" => "架空 g", "role" => "MON", "site" => "01" } ])
      body = bad["structuredContent"]
      errors = body.dig("plan", "validation", "errors")
      expect(errors.map { _1["path"] }).to eq(%w[rows/0/site rows/1/site])
      expect(errors.first["message"]).to eq("ロール STAT には施設を限ると効かない権限があるため、施設を限って付与できません" \
                                            "（施設を書かずに全施設で付与します）。")
      expect(body.dig("plan", "applicable")).to be(false)
    end

    it "plan の後に画面で同じ付与をすれば PLAN_STALE（plan は未適用）。施設を限った利用者の管理（PI）は user_plan を使えない" do
      plan = plan!["structuredContent"]["plan"]
      grant!(existing, mon_role)
      expect(error_code(apply!(plan))).to eq("PLAN_STALE")
      expect(read_scope(study) { McpPlan.find_by(number: plan["plan_id"]) }.applied?).to be(false)
      expect(pending_rows).to eq([])

      pi_role = create_role!(study, code: "PI", permissions: %w[study.read user.manage query.draft], site_scoped: true)
      pi = create_user!.tap { grant!(_1, pi_role, site_id: site01) }
      pi_token = issue_mcp_token!(pi, scopes: "edc.read edc.admin")
      denied = plan!(rows.first(2), who: pi_token)
      expect(error_code(denied)).to eq("PERMISSION_DENIED")
      expect(denied.dig("structuredContent", "error", "message")).to include("利用者と招待")
      items = mcp_call(pi_token, "user_list", { study: study.oid })["structuredContent"]["items"]
      expect(items.map { _1["role"] }).to eq(%w[PI]) # 施設を限った付与はその施設の施設単位のロールだけ

      expect(mcp_tools(token)).to include("user_list", "user_plan", "user_apply")
      read_only = mcp_tools(issue_mcp_token!(manager, scopes: "edc.read")) # 同じ人の新しい認可（前のトークンは使えなくなる）
      expect(read_only).to include("user_list")
      expect(read_only).not_to include("user_plan")
    end
  end

  describe "本人確認待ちの招待と取り消し（試験の利用者の画面）", urs: %w[URS-USR-001 URS-USR-002 URS-USR-004] do
    before { expect(apply!(plan!["structuredContent"]["plan"])["isError"]).to be_falsey }

    it "本人確認を記録して招待する: 画面の招待と同じ処理（アカウント・本人確認・付与・メール）。氏名・言語は直せる" do
      row = pending_rows.first
      ctx = web_ctx(manager)
      sent_mails.clear
      result = Identity::InvitePending.call(ctx, study: study.id, pending: row.id, name_ja: "架空 直した CRC", name_en: "New CRC",
                                                 locale: "en", verification_method: "photo_id", verification_note: "免許証")
      expect(result).to be_success, result.message.to_s
      user = user_by_email("new.crc@example.org")
      expect(user).to have_attributes(status: "invited", name_ja: "架空 直した CRC", name_en: "New CRC", locale: "en",
                                      identity_verification_method: "photo_id", identity_verified_by: manager.id)
      expect(held(user)).to eq(%w[CRC])
      expect(sent_mails.size).to eq(1)
      expect(pending_rows.first).to have_attributes(status: "invited", user_id: user.id, decided_by: manager.id)
      expect(audit_events(study.id, request_id: ctx.request_id).map(&:action)).to eq(%w[role_assignment.grant pending_invitation.invite])
      expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id).map(&:action)).to eq(%w[user.invite user.identity_verify])
      expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id)).to all(have_attributes(channel: "web", origin: "human"))

      again = Identity::InvitePending.call(web_ctx(manager), study: study.id, pending: row.id, name_ja: "x", verification_method: "photo_id")
      expect(again.code).to eq(:STATE_CONFLICT)
    end

    it "本人確認の方法がなければ招待しない。取り消しは理由が必須で、アカウントを作らない" do
      row = pending_rows.first
      expect(Identity::InvitePending.call(web_ctx(manager), study: study.id, pending: row.id, name_ja: "架空", verification_method: ""))
        .to be_failure
      expect(user_by_email("new.crc@example.org")).to be_nil
      expect(Identity::CancelPending.call(web_ctx(manager), study: study.id, pending: row.id, reason: "").code).to eq(:REASON_REQUIRED)

      ctx = web_ctx(manager)
      expect(Identity::CancelPending.call(ctx, study: study.id, pending: row.id, reason: "別の担当者に替えた")).to be_success
      expect(pending_rows.first).to have_attributes(status: "cancelled", cancel_reason: "別の担当者に替えた", decided_by: manager.id)
      expect(user_by_email("new.crc@example.org")).to be_nil
      expect(audit_events(study.id, request_id: ctx.request_id).map(&:action)).to eq(%w[pending_invitation.cancel])
    end

    it "施設を限った利用者の管理（PI）は、その施設の施設単位のロールの行だけを決められる（ほかの行は NOT_FOUND）" do
      pi_role = create_role!(study, code: "PI", permissions: %w[study.read user.manage], site_scoped: true)
      pi = create_user!.tap { grant!(_1, pi_role, site_id: site01) }
      site02 = create_site!(study, code: "02")
      pi2 = create_user!.tap { grant!(_1, pi_role, site_id: site02) }
      row = pending_rows.first
      expect(Identity::CancelPending.call(web_ctx(pi2), study: study.id, pending: row.id, reason: "ほかの施設").code).to eq(:NOT_FOUND)
      expect(Identity::CancelPending.call(web_ctx(pi), study: study.id, pending: row.id, reason: "自分の施設")).to be_success
    end
  end

  describe "画面（試験の利用者の上・ホームの件数・申請の内容）" do
    def sign_in(user)
      enroll_totp!(user)
      cookies[Identity::Settings.session_cookie] = start_session!(user)
    end

    it "本人確認待ちは行があるときだけ一覧の上に出し、招待・取り消しの URL を持つ。ホームに件数", urs: "URS-USR-004" do
      sign_in(manager)
      get study_members_path(study.id)
      expect(inertia.props[:pending]).to eq([])

      expect(apply!(plan!["structuredContent"]["plan"])["isError"]).to be_falsey
      row = pending_rows.first
      get study_members_path(study.id)
      expect(inertia.props[:pending]).to contain_exactly(
        include(id: row.id, label: "INV-#{row.id}", email: "New.CRC@example.org", name_ja: "架空 新しい CRC", role: "CRC（CRC）",
                reason: "施設の担当者の登録（MCP）", change_request: nil,
                invite_url: invite_pending_study_member_path(study.id, row.id), cancel_url: cancel_pending_study_member_path(study.id, row.id))
      )
      get root_path
      review = inertia.props[:studies].find { _1[:id] == study.id }[:review]
      expect(review).to include(include(key: "identity_pending", count: 1, url: study_members_path(study.id)))

      post invite_pending_study_member_path(study.id, row.id), params: { name_ja: "架空 新しい CRC", verification_method: "staff_directory" }
      expect(response).to redirect_to(study_members_path(study.id))
      expect(flash[:notice]).to include("New.CRC@example.org")
      expect(pending_rows.first.status).to eq("invited")
      post cancel_pending_study_member_path(study.id, row.id), params: { reason: "もう一度" }
      expect(flash[:alert]).to eq(I18n.t("members.pending.decided"))
      get root_path
      expect(inertia.props[:studies].find { _1[:id] == study.id }[:review].map { _1[:key] }).not_to include("identity_pending")
    end

    it "本番の申請の画面は利用者の一括の内容（件数・変更）を施設の一括と同じ形で出す" do
      with_edc_env("production") do
        ref = apply!(plan!["structuredContent"]["plan"]).dig("structuredContent", "ref")
        sign_in(manager)
        get change_request_path(study.id, ref.delete_prefix("CR-").to_i)
        plan = inertia.props[:plan]
        expect(plan[:summary]).to eq("本人確認待ち 1、付与 1、取り消し 1")
        expect(plan[:changes].map { _1[:kind] }).to eq(%w[取り消し 付与 本人確認待ち])
        expect(inertia.props[:actions].keys).to contain_exactly("approve", "reject", "withdraw") # 頼んだ本人も反映できる
      end
    end
  end

  describe "本番（効果 request）", urs: %w[URS-MCP-004 URS-MCP-005 URS-USR-004] do
    it "user_apply は申請だけを作る。頼んだ本人（user.manage）が画面で確かめて反映し、新しい人は承認の後に本人確認待ち" do
      with_edc_env("production") do
        plan = plan!["structuredContent"]["plan"]
        expect(plan["effect"]).to eq("request")
        applied = apply!(plan)
        expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
        out = applied["structuredContent"]
        cr = read_scope(study) { ChangeRequest.find(out["ref"].delete_prefix("CR-").to_i) }
        expect(out["approval_url"]).to eq("https://www.example.com/studies/#{study.id}/requests/#{cr.id}")
        expect(cr).to have_attributes(kind: "user_bulk", status: "pending", channel: "mcp", origin: "ai_assisted",
                                      mcp_plan_id: plan["plan_id"], requested_by: manager.id)
        expect(cr.summary).to include("invite" => 1, "grant" => 1, "revoke" => 1)
        expect(held(existing)).to eq([])
        expect(pending_rows).to eq([])
        expect(audit_events(study.id, request_id: out["request_id"]).map(&:action)).to eq(%w[change_request.create])

        ctx = web_ctx(manager)
        result = ChangeRequests::Approve.call(ctx, study: study.id, request: cr.id)
        expect(result).to be_success, result.message.to_s
        expect(held(existing)).to eq(%w[MON])
        expect(held(leaver)).to eq([])
        expect(pending_rows).to contain_exactly(have_attributes(channel: "web", origin: "human", change_request_id: cr.id,
                                                                mcp_plan_id: plan["plan_id"], created_by: manager.id,
                                                                reason: "#{cr.label}: 施設の担当者の登録（MCP）"))
        approved = audit_events(study.id, request_id: ctx.request_id)
        expect(approved.map(&:action)).to eq(%w[change_request.approve role_assignment.revoke role_assignment.grant
                                                pending_invitation.create user_bulk.apply])
        expect(approved.last.new_value).to include("change_request" => cr.id, "plan_id" => plan["plan_id"])
        expect(audit_events(Study::GLOBAL_ID, request_id: ctx.request_id)).to be_empty
      end
    end

    it "申請の後に状態が変われば承認できない（STALE_OBJECT。本人確認待ちも作らない）" do
      with_edc_env("production") do
        ref = apply!(plan!["structuredContent"]["plan"]).dig("structuredContent", "ref")
        grant!(existing, mon_role)
        result = ChangeRequests::Approve.call(web_ctx(manager), study: study.id, request: ref.delete_prefix("CR-").to_i)
        expect(result.code).to eq(:STALE_OBJECT)
        expect(pending_rows).to eq([])
      end
    end
  end
end
