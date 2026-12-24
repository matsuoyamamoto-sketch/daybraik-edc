# frozen_string_literal: true

require "rails_helper"

# 全員のセッションと AI の接続を終わらせる（OI-B27。運用の手順書 OP-02）
RSpec.describe Identity::RevokeAll do
  let(:ctx) { RequestContext.system(global_read: true) }

  it "全員のセッション・AI の接続・再設定のリンクを終わらせ、人ごとに監査証跡を残す。招待のリンクとアカウントは変えない",
     urs: %w[URS-USR-003 URS-USR-006] do
    user, other, idle, invited = Array.new(4) { create_user! }
    sessions = [ user, other ].map { UserSession.find_by(token_digest: UserSession.digest(start_session!(_1))) }
    family, token = create_oauth_token!(user)
    Db::Scope.write(anon_ctx, studies: []) do
      Identity::PasswordReset.send_link!(User.lock.find(other.id), created_by: 1, now: Time.current)
      Identity::OneTimeTokens.issue!(invited, purpose: "invitation", created_by: 1, valid_for: 72.hours)
    end

    expect(described_class.call(ctx, reason: " DB を戻した ")).to eq(users: 2, sessions: 2, grants: 1, links: 1)
    expect(sessions.map { _1.reload.end_reason }).to eq(%w[admin admin])
    expect(oauth_revoked?(family, token)).to eq("admin_revoked")
    expect(OneTimeToken.unused.pluck(:user_id, :purpose)).to eq([ [ invited.id, "invitation" ] ])
    expect(User.where(id: [ user, other, idle, invited ].map(&:id)).pluck(:status).uniq).to eq(%w[active])

    events = audit_events(Study::GLOBAL_ID, request_id: ctx.request_id)
    expect(events.map { [ _1.action, _1.target_id.to_i, _1.reason, _1.new_value ] }).to contain_exactly(
      [ "user.sessions_end", user.id, "DB を戻した", { "sessions_ended" => 1, "grants_revoked" => 1, "links_ended" => 0 } ],
      [ "user.sessions_end", other.id, "DB を戻した", { "sessions_ended" => 1, "grants_revoked" => 0, "links_ended" => 1 } ]
    )
    expect(described_class.call(ctx, reason: "2 回目")).to eq(users: 0, sessions: 0, grants: 0, links: 0)
  end

  it "システムだけが、理由を書いて行える", urs: "URS-USR-003" do
    expect { described_class.call(web_ctx(create_admin!), reason: "x") }.to raise_error(ServiceError) { expect(_1.code).to eq(:PERMISSION_DENIED) }
    expect { described_class.call(ctx, reason: " ") }.to raise_error(ServiceError) { expect(_1.code).to eq(:REASON_REQUIRED) }
  end
end
