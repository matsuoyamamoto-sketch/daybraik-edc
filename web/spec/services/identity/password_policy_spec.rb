# frozen_string_literal: true

require "rails_helper"

# パスワードの規則（DS-02 2 章、URS-SEC-004）
RSpec.describe Identity::PasswordPolicy do
  let(:user) { create_user!(login: "taro.yamada", name_en: "Taro Yamada") }
  let(:t0) { Time.zone.parse("2026-12-04 10:00:00") }

  def violations(password, enforce_min_age: false, now: Time.current)
    described_class.violations(password, user: user.reload, enforce_min_age:, now:)
  end

  # 4 種（英大・英小・数字・記号）をそろえた長さ n のパスワード
  def pw(n) = ("Kq7#" + ("x" * 64))[0, n]

  it "長さは 12〜64 文字（11・65 は不可）", urs: "URS-SEC-004" do
    expect(violations(pw(11))).to eq([ :length ])
    expect(violations(pw(12))).to be_empty
    expect(violations(pw(64))).to be_empty
    expect(violations(pw(65))).to eq([ :length ])
  end

  it "ASCII の表示可能文字と空白だけ（全角は不可）", urs: "URS-SEC-004" do
    expect(violations("Kq7# horse battery")).to be_empty
    expect(violations("Kq7#ｘhorsebattery")).to include(:characters)
    expect(violations("Kq7#\thorsebattery")).to include(:characters)
  end

  it "4 種のうち 3 種以上", urs: "URS-SEC-004" do
    expect(violations("horsebattery77")).to eq([ :classes ])       # 英小・数字
    expect(violations("Horsebattery77")).to be_empty               # 英大・英小・数字
    expect(violations("horse battery!")).to eq([ :classes ])       # 英小・記号（空白は記号）
    expect(violations("horse battery 7")).to be_empty              # 英小・記号・数字
  end

  it "ログイン ID・メールの @ の前・氏名（英字）を含むものは不可（大文字・小文字を区別しない）", urs: "URS-SEC-004" do
    expect(violations("Xq7#TARO.YAMADA")).to include(:personal)    # ログイン ID とメールの @ の前
    expect(violations("Xq7#Yamada-2026")).to include(:personal)    # 区切った語（4 文字以上）
    expect(violations("Xq7#taro-2026!!")).to include(:personal)    # 氏名の語（taro）
    expect(violations("Xq7#Tar0-Yam4da")).to be_empty
  end

  it "よく使われるパスワード（同梱の一覧。小文字にして完全一致）は不可", urs: "URS-SEC-004" do
    expect(violations("Megaparol12345")).to eq([ :common ])
    expect(violations("MEGAPAROL12345!")).to be_empty
    expect(Identity::CommonPasswords.set.size).to be > 1_000
  end

  it "一覧のファイルは SHA-256 を確かめて読む（取得したままであること）" do
    file = Identity::Settings.common_passwords_file
    expect(Digest::SHA256.file(file).hexdigest).to eq(Identity::Settings.common_passwords_sha256)
    expect(File.foreach(file).count).to eq(99_840)
  end

  it "直近 5 回（今のパスワードを含む）は不可、6 回前は使える", urs: "URS-SEC-004" do
    passwords = Array.new(6) { |i| "Older-Pass-#{i}x" }
    passwords.each_with_index do |p, i|
      travel_to(t0 + i.days) { Identity::Passwords.set!(user.reload, p) }
    end
    expect(violations(EdcFactory::PASSWORD)).to be_empty # 作ったときのパスワード（7 回前）
    expect(violations(passwords[0])).to be_empty          # 6 回前
    passwords[1..].each { expect(violations(_1)).to eq([ :reused ]) }
  end

  it "最短の使用期間 24 時間は、本人の変更でだけ見る", urs: "URS-SEC-004" do
    travel_to(t0) { Identity::Passwords.set!(user.reload, "Fresh-Pass-01x") }
    expect(violations(pw(20), enforce_min_age: true, now: t0 + 24.hours - 1.second)).to eq([ :min_age ])
    expect(violations(pw(20), enforce_min_age: true, now: t0 + 24.hours)).to be_empty
    expect(violations(pw(20), enforce_min_age: false, now: t0 + 1.minute)).to be_empty
  end

  it "違反は INVALID_INPUT にし、文言をすべて返す" do
    expect { described_class.check!("short", user:) }.to raise_error(ServiceError) { |e|
      expect(e.code).to eq(:INVALID_INPUT)
      expect(e.details[:violations]).to eq(%i[length classes])
      expect(e.message).to include("12〜64 文字")
    }
  end
end
