# frozen_string_literal: true

require "rails_helper"

# 画面の言語（DS-01 9 章）: 日本語と英語の文言の項目がそろっていること
RSpec.describe "画面の文言" do
  def keys(hash, prefix = nil)
    hash.flat_map { |k, v| v.is_a?(Hash) ? keys(v, [ prefix, k ].compact.join(".")) : [ [ prefix, k ].compact.join(".") ] }
  end

  # ja.yml と <機能>.ja.yml のように、言語ごとに分けたファイルの項目（ファイルの組も同じであること）
  def locale_files(locale)
    Rails.root.glob("config/locales/*.yml").select { _1.basename.to_s =~ /\A(.+\.)?#{locale}\.yml\z/ }
  end

  it "ja と en のファイルの組が同じ" do
    names = ->(locale) { locale_files(locale).map { _1.basename.to_s.sub(/(\A|\.)#{locale}\.yml\z/, "") }.sort }
    expect(names.call("en")).to eq(names.call("ja"))
  end

  it "ja と en の項目が同じ（ファイルごと）" do
    locale_files("ja").each do |ja_file|
      en_file = ja_file.dirname.join(ja_file.basename.to_s.sub(/ja\.yml\z/, "en.yml"))
      ja = YAML.load_file(ja_file).fetch("ja")
      en = YAML.load_file(en_file).fetch("en")
      expect(keys(en)).to match_array(keys(ja)), "#{ja_file.basename} と #{en_file.basename}"
    end
  end
end
