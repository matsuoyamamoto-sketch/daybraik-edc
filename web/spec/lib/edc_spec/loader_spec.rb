# frozen_string_literal: true

require "rails_helper"

# spec YAML の安全な読み込み（DS-03 4.2）
RSpec.describe EdcSpec::Loader do
  def msgs(text) = described_class.load(text).last.map { "#{_1['where']}: #{_1['msg']}" }

  it "ふつうの YAML を読む（日付は書いたとおりの文字列）" do
    spec, errors = described_class.load("study:\n  oid: EX-001\n  date: 2026-11-01\n")
    expect(errors).to be_empty
    expect(spec).to eq("study" => { "oid" => "EX-001", "date" => "2026-11-01" })
  end

  it "別名とアンカーは使えない" do
    expect(msgs("a: &x {k: 1}\nb: *x\n")).to include(match(/アンカー（&x）/), match(/2 行 4 桁: 別名（\*x）/))
  end

  it "キーの重複はエラー（位置は 2 回目）" do
    expect(msgs("study:\n  oid: A\n  oid: B\n")).to eq([ "YAML 3 行 3 桁: キー oid が重複しています（2 回）" ])
  end

  it "2 MB を超える spec は読まない" do
    big = "a: \"#{'x' * EdcSpec::Loader::MAX_BYTES}\"\n"
    expect(msgs(big).first).to match(/2 MB を超えています/)
  end

  it "UTF-8 でない・NUL 文字・空・最上位がキーと値でないものはエラー" do
    expect(msgs("a: \xff\n".b)).to eq([ "YAML: 文字コードが UTF-8 ではありません" ])
    expect(msgs("a: \"x\u0000\"\n")).to eq([ "YAML: NUL 文字（U+0000）は使えません" ])
    expect(msgs("")).to eq([ "YAML: spec が空です" ])
    expect(msgs("- a\n- b\n")).to eq([ "YAML: spec の最上位は「キー: 値」の形にしてください" ])
  end

  it "文法エラーは位置と直し方の手がかりを返す" do
    expect(msgs("name: {ja: a, b: c\n").first).to match(/\AYAML \d+ 行 \d+ 桁: YAML の文法エラー: .*引用符で囲んでください\z/)
  end

  it "型の印（タグ）は基本の型だけ（任意のクラス・バイナリなどは作らない）" do
    expect(msgs("a: !ruby/object:OpenStruct {x: 1}\n")).to eq([ "YAML 1 行 4 桁: 型の印（!ruby/object:OpenStruct）は使えません" ])
    expect(msgs("a: !!binary aGVsbG8=\n")).to eq([ "YAML 1 行 4 桁: 型の印（tag:yaml.org,2002:binary）は使えません" ])
    expect(described_class.load("a: !!str 123\n")).to eq([ { "a" => "123" }, [] ])
  end
end
