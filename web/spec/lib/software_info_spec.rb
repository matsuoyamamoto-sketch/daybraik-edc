# frozen_string_literal: true

require "rails_helper"

# 画面に出すソフトの版とソースの入手先（AGPLv3 の 13 条。design/open_items.md OI-D16）
RSpec.describe SoftwareInfo do
  let(:rev) { "0123456789abcdef0123456789abcdef01234567" }

  it "版・コミット・ソースの URL（{revision} はコミットに置き換える）・ライセンスを返す" do
    env = { "EDC_VERSION" => "v1.0.0", "EDC_REVISION" => rev, "EDC_SOURCE_URL" => "https://example.org/edc/tree/{revision}" }
    expect(described_class.build(env)).to eq(version: "v1.0.0 · 0123456", source_url: "https://example.org/edc/tree/#{rev}", license: "AGPLv3")
  end

  it "URL がなければ版だけ、何もなければ空" do
    expect(described_class.build({ "EDC_REVISION" => rev })).to eq(version: "0123456", source_url: nil, license: nil)
    expect(described_class.build({})).to eq(version: nil, source_url: nil, license: nil)
  end

  it "http(s) でない URL・形の違うコミット・置き換えるコミットがないときは、起動のときに止まる" do
    expect { described_class.build({ "EDC_SOURCE_URL" => "javascript:alert(1)" }) }.to raise_error(ArgumentError, /EDC_SOURCE_URL/)
    expect { described_class.build({ "EDC_REVISION" => "main" }) }.to raise_error(ArgumentError, /EDC_REVISION/)
    expect { described_class.build({ "EDC_SOURCE_URL" => "https://example.org/{revision}" }) }.to raise_error(ArgumentError, /EDC_REVISION/)
  end

  it "LICENSE は AGPLv3 の原文のまま" do
    expect(Digest::SHA256.file(Rails.root.join("../LICENSE")).hexdigest).to eq("0d96a4ff68ad6d4b6f1f30f713b18d5184912ba8dd389f86aa7710db079abcb0")
  end
end
