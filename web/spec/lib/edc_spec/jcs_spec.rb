# frozen_string_literal: true

require "rails_helper"

# JSON の正規形（RFC 8785 JCS。DS-03 4.3）
RSpec.describe EdcSpec::Jcs do
  # 逆斜線（\）は bs で組み立てる（エスケープの読み違いを避けるため）
  let(:bs) { 92.chr }

  it "RFC 8785 3.2.2 の例と同じバイト列になる" do
    # 文字列の値: € $ U+000F 改行 A ' B " \ \ " /
    input = { "numbers" => [ 333333333.33333329, 1e30, 4.50, 2e-3, 0.000000000000000000000000001 ],
              "string" => "\u{20AC}$\u{F}\nA'B\"#{bs}#{bs}\"/", "literals" => [ nil, true, false ] }
    escaped = "\u{20AC}$#{bs}u000f#{bs}nA'B#{bs}\"#{bs}#{bs}#{bs}#{bs}#{bs}\"/"
    expected = "{\"literals\":[null,true,false],\"numbers\":[333333333.3333333,1e+30,4.5,0.002,1e-27],\"string\":\"#{escaped}\"}"
    expect(described_class.dump(input)).to eq(expected)
    expect(JSON.parse(expected)).to eq(input)
  end

  it "キーは UTF-16 の符号単位の順に並べる（RFC 8785 3.2.3 の例）" do
    input = { "\u{20AC}" => "Euro Sign", "\r" => "Carriage Return", "\u{FB33}" => "Hebrew Letter Dalet With Dagesh",
              "1" => "One", "\u{1F600}" => "Emoji: Grinning Face", "\u{80}" => "Control", "\u{F6}" => "Latin Small Letter O With Diaeresis" }
    order = JSON.parse(described_class.dump(input)).keys
    expect(order).to eq([ "\r", "1", "\u{80}", "\u{F6}", "\u{20AC}", "\u{1F600}", "\u{FB33}" ])
  end

  it "数は ECMAScript の表記にする" do
    cases = { 0.0 => "0", -0.0 => "0", 1.0 => "1", -1.5 => "-1.5", 1e21 => "1e+21", 1e20 => "100000000000000000000",
              1e-6 => "0.000001", 1e-7 => "1e-7", 123.456 => "123.456", 5e-324 => "5e-324",
              1.7976931348623157e308 => "1.7976931348623157e+308" }
    cases.each { |f, s| expect(described_class.dump(f)).to eq(s), f.inspect }
    expect(described_class.dump(10**20)).to eq("100000000000000000000")
  end

  it "NaN・無限大と JSON にない値は扱わない" do
    expect { described_class.dump(Float::NAN) }.to raise_error(ArgumentError)
    expect { described_class.dump(Float::INFINITY) }.to raise_error(ArgumentError)
    expect { described_class.dump(Date.new(2026, 1, 1)) }.to raise_error(ArgumentError)
  end

  it "ハッシュは JCS のバイト列の SHA-256（キーの順や空白に左右されない）" do
    a = described_class.sha256_hex(JSON.parse('{"b": [1, 2], "a": {"y": 1, "x": 2}}'))
    b = described_class.sha256_hex(JSON.parse('{"a":{"x":2,"y":1},"b":[1,2]}'))
    expect(a).to eq(b)
    expect(a).to eq(Digest::SHA256.hexdigest('{"a":{"x":2,"y":1},"b":[1,2]}'))
    expect(described_class.sha256_hex([ 2, 1 ])).not_to eq(described_class.sha256_hex([ 1, 2 ])) # 配列の順は意味を持つ
  end
end
