# frozen_string_literal: true

# spec YAML の読み込み（Python 版 specio.load_spec と同じく、日付・時刻を文字列のまま読む）
#
# Psych（Ruby）と PyYAML（Python）は、どちらも YAML 1.1 の型の決め方だが細部が違う。日付・時刻は
# 書いたとおりの文字列にそろえる（2027-1-5 を 2027-01-05 に直さない）。それ以外の違い（1,000 や 08:30 を
# Psych は整数にする）は spec/tests/test_ecdsl_diff.py が spec ファイルごとに読み込み結果を突き合わせて見つける。
require "psych"

module SpecYaml
  # Psych が日付・時刻にする書き方（Psych::ScalarScanner の規則）
  DATE_TIME_RE = /\A-?\d{4}-\d{1,2}-\d{1,2}(?:(?:[Tt]|\s+)\d{1,2}:\d\d:\d\d.*)?\z/

  module_function

  def load_file(path) = load(File.read(path, encoding: "UTF-8"))

  def load(text)
    doc = Psych.parse(text)
    return nil unless doc

    doc.each do |n|
      next unless n.is_a?(Psych::Nodes::Scalar) && n.plain && n.tag.nil? && DATE_TIME_RE.match?(n.value)

      n.tag = "tag:yaml.org,2002:str"
    end
    # Psych.safe_load と同じ制限（クラスを作らない、別名（アンカー）を使わない）で Ruby の値にする
    loader = Psych::ClassLoader::Restricted.new([], [])
    scanner = Psych::ScalarScanner.new(loader)
    Psych::Visitors::NoAliasRuby.new(scanner, loader).accept(doc)
  end
end
