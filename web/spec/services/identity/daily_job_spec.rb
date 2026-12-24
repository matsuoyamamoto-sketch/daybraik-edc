# frozen_string_literal: true

require "rails_helper"

# Identity の日次ジョブ（DS-02 10 章、URS-USR-006）
RSpec.describe Identity::DailyJob do
  let(:t0) { Time.zone.parse("2026-12-04 03:00:00") }

  before { travel_to(t0) }

  it "最後の利用から 90 日を過ぎた人を無効にする（システムの処理として記録し、本人にメール）", urs: "URS-USR-006" do
    stale = create_user!(last_used_at: t0 - 90.days - 1.second)
    recent = create_user!(last_used_at: t0 - 90.days + 1.minute)
    never = create_user!(last_used_at: nil, activated_at: t0 - 91.days)
    session = UserSession.find_by(token_digest: UserSession.digest(start_session!(stale)))
    stale.reload.update!(last_used_at: t0 - 90.days - 1.second) # ログインで更新されたのを戻す

    expect(described_class.call[:disabled]).to eq(2)
    expect(stale.reload).to have_attributes(status: "disabled", disabled_reason: "inactivity")
    expect(never.reload.status).to eq("disabled")
    expect(recent.reload.status).to eq("active")
    expect(session.reload.end_reason).to eq("disabled")
    event = audit_events(Study::GLOBAL_ID).find { _1.action == "user.disable" && _1.target_id == stale.id }
    expect(event).to have_attributes(channel: "system", origin: "system", actor_id: User::SYSTEM_ID)
    expect(sent_mails.map { _1[:subject] }.uniq).to eq([ "[EDC] アカウントが無効になりました" ])
  end

  it "パスワードの期限の 14 日前・3 日前に本人へ知らせる（13 日前には送らない）", urs: "URS-SEC-004" do
    in14 = create_user!(password_changed_at: t0 - 365.days + 14.days, last_used_at: t0)
    in3 = create_user!(password_changed_at: t0 - 365.days + 3.days, last_used_at: t0)
    create_user!(password_changed_at: t0 - 365.days + 13.days, last_used_at: t0)

    expect(described_class.call[:expiry_notices]).to eq(2)
    expect(sent_mails.map { _1[:to] }).to contain_exactly(in14.email, in3.email)
  end

  it "OAuth の認可: 最初の認可から 7 日・最後の発行から 24 時間を過ぎたものを失効させる（DS-02 11.4）", urs: "URS-MCP-001" do
    app = OauthApplication.create!(uid: "claude-code-daily", name: "Claude Code", redirect_uri: "http://localhost:53682/callback",
                                   confidential: false)
    make = lambda do |created:, refreshed:|
      OauthGrantFamily.create!(user_id: create_user!(last_used_at: t0).id, application_id: app.id, scopes: "edc.read",
                               created_at: created, expires_at: created + 7.days, last_refreshed_at: refreshed)
    end
    old = make.call(created: t0 - 7.days, refreshed: t0 - 1.hour)
    idle = make.call(created: t0 - 2.days, refreshed: t0 - 24.hours)
    live = make.call(created: t0 - 2.days, refreshed: t0 - 23.hours)

    expect(described_class.call[:oauth_expired]).to eq(2)
    expect([ old, idle, live ].map { _1.reload.revoke_reason }).to eq([ "expired", "idle", nil ])
  end
end
