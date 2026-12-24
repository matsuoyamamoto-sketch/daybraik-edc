# frozen_string_literal: true

require "rails_helper"

# 申請（DS-04 7 章）: 申請だけ作られること、反映、反映までに状態が変わったら STALE_OBJECT、決める人（site.manage。
# 申請した本人も可。2026-12-12 のユーザーの決定）、却下・取り下げ、監査証跡の申請 ID のつながり。
# 本番の MCP の経路（効果 request）は spec/requests/mcp_sites_spec.rb。ここは同じサービスを画面の文脈で呼ぶ
RSpec.describe "施設の一括の申請（Sites::RequestBulk・ChangeRequests）" do
  let!(:study) { create_study! }
  let(:requester) { site_manager!(study) }
  let(:approver) { site_manager!(study) } # 申請者とは別の site.manage
  let(:rows) { [ { "site" => "01", "institution_code" => "1410000001", "name" => { "ja" => "架空申請病院" } } ] }

  def request!(by = requester, rows: self.rows)
    ctx = web_ctx(by)
    digest = bulk_plan(ctx, study, rows).digest
    result = Sites::RequestBulk.call(ctx, study: study.id, rows:, change_reason: "施設を追加するため", plan_digest: digest)
    raise "申請できません: #{result.code} #{result.message}" unless result.success?

    result.value
  end

  def approve(request, by = approver, comment: nil)
    ChangeRequests::Approve.call(web_ctx(by), study: study.id, request: request.id, comment:)
  end

  it "申請は承認待ちの行と payload（行と変更）・payload_sha256 だけを作り、施設は変えない", urs: "URS-MCP-004" do
    cr = request!
    expect(cr).to have_attributes(kind: "site_bulk", status: "pending", requested_by: requester.id, channel: "web")
    expect(cr.payload.keys).to contain_exactly("rows", "changes")
    expect(cr.payload_sha256).to eq(EdcSpec::Jcs.sha256(cr.payload))
    expect(cr.summary).to include("add" => 1)
    expect(study_site(study, "01")).to be_nil
  end

  it "site.manage を持つ人が反映すると、計算し直して同じなら反映する。記録は決めた人・画面で、申請 ID でたどれる", urs: %w[URS-MCP-004 URS-SITE-003] do
    cr = request!
    ctx = web_ctx(approver)
    result = ChangeRequests::Approve.call(ctx, study: study.id, request: cr.id)
    expect(result).to be_success
    expect(result.value).to have_attributes(status: "approved", decided_by: approver.id)
    expect(study_site(study, "01").institution_code).to eq("1410000001")

    events = audit_events(study.id, request_id: ctx.request_id)
    expect(events.map(&:action)).to eq(%w[study_site.add change_request.approve site_bulk.apply])
    expect(events).to all(have_attributes(actor_id: approver.id, channel: "web", origin: "human"))
    expect(events.first.reason).to start_with(cr.label)
    expect(events.first.new_value).to include("change_request" => cr.id)
    expect(events.last.new_value).to include("change_request" => cr.id, "kind" => "change_request")
    created = audit_events(study.id).find { _1.action == "change_request.create" }
    expect(created).to have_attributes(actor_id: requester.id, target_id: cr.id)
  end

  it "申請した本人も（site.manage で）反映・却下できる。site.manage がなければ alert.receive があっても PERMISSION_DENIED", urs: "URS-MCP-004" do
    cr = request!
    expect(approve(cr, alert_receiver!(study)).code).to eq(:PERMISSION_DENIED)
    expect(study_site(study, "01")).to be_nil
    expect(approve(cr, requester)).to be_success
    expect(read_scope(study) { ChangeRequest.find(cr.id) }).to have_attributes(status: "approved", decided_by: requester.id)
    expect(study_site(study, "01")).to be_present

    cr2 = request!(rows: [ { "site" => "02", "name" => { "ja" => "架空申請医院" } } ])
    rejected = ChangeRequests::Reject.call(web_ctx(requester), study: study.id, request: cr2.id, comment: "やはり反映しない")
    expect(rejected.value).to have_attributes(status: "rejected", decided_by: requester.id)
  end

  it "承認までに施設が変わっていれば STALE_OBJECT で、申請は承認待ちのまま残る", urs: "URS-MCP-004" do
    cr = request!
    apply_bulk!(web_ctx(site_manager!(study)), study, [ { "site" => "01", "name" => { "ja" => "先に画面で追加した病院" } } ])
    result = approve(cr)
    expect(result.code).to eq(:STALE_OBJECT)
    expect(read_scope(study) { ChangeRequest.find(cr.id).status }).to eq("pending")
  end

  it "計算し直した変更にエラーがなくても、申請のときと違えば（変更前の値が変わった）承認できない", urs: "URS-MCP-004" do
    apply_bulk!(web_ctx(requester), study, rows)
    ss = study_site(study, "01")
    cr = request!(rows: [ { "site" => "01", "irb_approved" => true } ])
    expect(cr.payload["changes"]).to contain_exactly(include("before" => { "irb_approved" => false }))
    expect(Sites::UpdateStudySite.call(web_ctx(site_manager!(study)), study: study.id, study_site: ss.id, lock_version: ss.lock_version,
                                                                     attrs: { site_code: "01", head_approved: true, timezone: "Asia/Tokyo" }))
      .to be_success
    expect(approve(cr).code).to eq(:STALE_OBJECT)
    expect(study_site(study, "01")).to have_attributes(irb_approved: false, head_approved: true)
  end

  it "却下は 5 文字以上のコメントが要る。決定後は変えられない。取り下げは申請者だけ", urs: "URS-MCP-004" do
    cr = request!
    expect(ChangeRequests::Reject.call(web_ctx(approver), study: study.id, request: cr.id, comment: "不要").code).to eq(:REASON_REQUIRED)
    rejected = ChangeRequests::Reject.call(web_ctx(approver), study: study.id, request: cr.id, comment: "施設名の確認が必要です")
    expect(rejected.value).to have_attributes(status: "rejected", decision_comment: "施設名の確認が必要です")
    expect(approve(cr).code).to eq(:STATE_CONFLICT)

    cr2 = request!(rows: [ { "site" => "02", "name" => { "ja" => "架空取り下げ病院" } } ])
    expect(ChangeRequests::Withdraw.call(web_ctx(approver), study: study.id, request: cr2.id, comment: "代わりに取り下げ").code)
      .to eq(:PERMISSION_DENIED)
    withdrawn = ChangeRequests::Withdraw.call(web_ctx(requester), study: study.id, request: cr2.id, comment: "行を直して出し直す")
    expect(withdrawn.value).to have_attributes(status: "withdrawn", decided_by: requester.id)
  end
end
