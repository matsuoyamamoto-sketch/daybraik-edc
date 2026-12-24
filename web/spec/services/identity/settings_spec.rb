# frozen_string_literal: true

require "rails_helper"

# Cookie の名前（DS-02 7.1）。開発で本番環境のサーバ（EDC_DB_NAME=edc_prodsim）を同じホストで動かしても、ログインを消し合わない
RSpec.describe Identity::Settings do
  around do |example|
    old = ENV.fetch("EDC_DB_NAME", nil)
    example.run
  ensure
    ENV["EDC_DB_NAME"] = old
  end

  def env!(name) = allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(name))

  it "開発で DB の名前を替えたサーバは、Cookie の名前に DB の名前を付ける" do
    env!("development")
    ENV["EDC_DB_NAME"] = "edc_prodsim"
    expect([ described_class.session_cookie, described_class.pending_cookie, described_class.reset_cookie, described_class.invitation_cookie ])
      .to eq(%w[__Host-edc_session_edc_prodsim __Host-edc_pending_edc_prodsim __Host-edc_reset_edc_prodsim __Host-edc_invite_edc_prodsim])
    ENV["EDC_DB_NAME"] = nil
    expect(described_class.session_cookie).to eq("__Host-edc_session")
  end

  it "開発のほか（テスト・本番）は DB の名前があっても設定のとおり（通しのテストの edc_e2e を含む）" do
    ENV["EDC_DB_NAME"] = "edc_e2e"
    %w[test production].each do |name|
      env!(name)
      expect(described_class.session_cookie).to eq("__Host-edc_session")
    end
  end
end
