# frozen_string_literal: true

require "rails_helper"

# ユーザーの一括の申請（user_bulk。本番の MCP の user_apply が作る）を決める人（DS-04 7 章）。
# 2026-12-16 のユーザーの決定で、施設の一括と同じく、利用者を画面で管理できる人（試験の user.manage。施設を限らない付与）が
# 確かめて決める（申請した本人も可）。前は申請者以外の change.approve だった。ここは決める人を却下で確かめ、申請の行は画面の文脈で
# 作る。MCP の申請と反映（承認）は spec/requests/mcp_users_spec.rb（段階 17 の 17-2）
RSpec.describe "ユーザーの一括の申請を決める人" do
  let!(:study) { create_study! }
  let(:manager_role) { create_role!(study, code: "USER_MGR", permissions: %w[study.read user.manage]) }
  let(:requester) { create_user!.tap { grant!(_1, manager_role) } }

  def request!(by = requester)
    Db::Scope.write(web_ctx(by), studies: [ study.id ]) do
      ChangeRequest.create!(study_id: study.id, kind: "user_bulk", summary: { "invite" => 1 }, payload: [],
                            payload_sha256: Digest::SHA256.digest("[]"), change_reason: "架空の担当者を招待するため")
    end
  end

  def reject(request, by)
    ChangeRequests::Reject.call(web_ctx(by), study: study.id, request: request.id, comment: "今回は招待しない")
  end

  it "申請した本人（user.manage）が却下でき、別の user.manage を持つ人（LEAD_DM）も決められる", urs: %w[URS-MCP-004 URS-USR-004] do
    cr = request!
    expect(read_scope(study) { ChangeRequest.find(cr.id) }).to have_attributes(requested_by: requester.id, status: "pending")
    expect(reject(cr, requester).value).to have_attributes(status: "rejected", decided_by: requester.id)

    lead = create_user!.tap { grant!(_1, create_role!(study, code: "LEAD_DM", permissions: %w[study.read release.approve user.manage])) }
    expect(reject(request!, lead).value).to have_attributes(status: "rejected", decided_by: lead.id)
  end

  it "alert.receive（前の change.approve）だけの人と、施設を限った user.manage（PI）は決められない", urs: "URS-MCP-004" do
    cr = request!
    expect(reject(cr, alert_receiver!(study)).code).to eq(:PERMISSION_DENIED)

    pi_role = create_role!(study, code: "PI", permissions: %w[study.read form.sign user.manage], site_scoped: true)
    pi = create_user!.tap { grant!(_1, pi_role, site_id: create_site!(study)) }
    result = reject(cr, pi)
    expect(result.code).to eq(:PERMISSION_DENIED)
    expect(result.message.to_s).not_to include("change_requests:") # アプリが DB の前に断る（DB のトリガは多重の守り）
    expect(read_scope(study) { ChangeRequest.find(cr.id) }).to have_attributes(status: "pending", decided_by: nil)
  end

  it "行のない申請（内容の形が違う）は反映できない（STALE_OBJECT。却下はできる）", urs: "URS-USR-004" do
    cr = request!
    expect(ChangeRequests::Approve.call(web_ctx(requester), study: study.id, request: cr.id).code).to eq(:STALE_OBJECT)
    expect(read_scope(study) { ChangeRequest.find(cr.id) }.status).to eq("pending")
  end
end
