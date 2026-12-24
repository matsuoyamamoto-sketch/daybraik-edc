# frozen_string_literal: true

require "rails_helper"

# 画面（app/javascript）が t("…") で引く文言が、日本語・英語の両方の画面の文言（InertiaPages の messages）にあること。
# キーを文字で書いたものだけを確かめる（`…${x}` のように組み立てるものは、その画面のテストで確かめる）
RSpec.describe "画面の文言のキー" do
  let(:keys) do
    Rails.root.glob("app/javascript/**/*.{ts,tsx}").flat_map do |path|
      path.read.scan(/\bt\(\s*"([a-z0-9_.]+)"/).flatten.map { [ _1, path.relative_path_from(Rails.root).to_s ] }
    end.uniq
  end

  def messages(locale)
    I18n.with_locale(locale) { ApplicationController.new.send(:page_messages) }
  end

  def lookup(tree, key)
    node = key.split(".").reduce(tree) { |n, part| n.is_a?(Hash) ? n[part.to_sym] : nil }
    node.is_a?(String) || (node.is_a?(Hash) && node.key?(:other))
  end

  %i[ja en].each do |locale|
    it "#{locale} にすべてある" do
      tree = messages(locale)
      missing = keys.reject { |key, _| lookup(tree, key) }.map { |key, file| "#{key}（#{file}）" }
      expect(missing).to be_empty, "ない文言: \n#{missing.join("\n")}"
    end
  end

  # YAML は同じキーを 2 度書くと後のものが黙って勝つ（identity.password の文言が入れ子に上書きされていた）
  it "言語ファイルに同じキーを 2 度書かない" do
    dup = Rails.root.glob("config/locales/*.yml").flat_map do |path|
      found = []
      walk = lambda do |node, trail|
        case node
        when Psych::Nodes::Mapping
          names = node.children.each_slice(2).map { |k, _| k.value }
          names.tally.each { |name, n| found << "#{path.basename}: #{(trail + [ name ]).join('.')}" if n > 1 }
          node.children.each_slice(2) { |k, v| walk.call(v, trail + [ k.value ]) }
        when Psych::Nodes::Document, Psych::Nodes::Stream then node.children.each { walk.call(_1, trail) }
        end
      end
      walk.call(Psych.parse_stream(path.read), [])
      found
    end
    expect(dup).to be_empty, dup.join("
")
  end
end
