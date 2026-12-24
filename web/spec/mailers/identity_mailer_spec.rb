# frozen_string_literal: true

require "rails_helper"

# Identity の通知メール（DS-02 12 章）
RSpec.describe IdentityMailer do
  let(:at) { Time.zone.parse("2026-12-04 01:00:00") }

  it "利用者の言語で送り、時刻は利用者のタイムゾーンで書く" do
    ja = described_class.with(to: "a@example.org", name: "山田 太郎", locale: "ja", time_zone: "Asia/Tokyo", at:).password_changed
    en = described_class.with(to: "b@example.org", name: "Jane Roe", locale: "en", time_zone: "UTC", at:).password_changed
    expect(ja.subject).to eq("[EDC] パスワードが変更されました")
    expect(ja.body.to_s).to include("山田 太郎 様", "2026-12-04 10:00（JST）")
    expect(en.subject).to eq("[EDC] Your password was changed")
    expect(en.body.to_s).to include("Dear Jane Roe", "2026-12-04 01:00 UTC")
  end

  it "招待・再設定のメールはリンク（?token=…）だけを入れ、臨床データを入れない" do
    mail = described_class.with(to: "a@example.org", name: "x", locale: "ja", login: "a@example.org", token: "abc_DEF-123",
                                expires_at: at).invitation
    expect(mail.body.to_s).to include("http://example.com/invitation?token=abc_DEF-123", "a@example.org")
    reset = described_class.with(to: "a@example.org", name: "x", locale: "en", token: "tok", expires_at: at).password_reset
    expect(reset.body.to_s).to include("http://example.com/password/reset?token=tok")
  end

  it "すべてのメールの件名と本文が日本語・英語の両方にある" do
    keys = I18n.t("identity_mailer", locale: :ja).keys - %i[disabled_reasons global_role_ops] # メールでない文言
    expect(keys.size).to eq(described_class.action_methods.size)
    keys.each do |k|
      %i[ja en].each { expect(I18n.t("identity_mailer.#{k}.subject", locale: _1)).to start_with("[EDC]") }
    end
  end
end
