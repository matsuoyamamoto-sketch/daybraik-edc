# frozen_string_literal: true

# AI ビュー変換の Ruby 版を、Python の参照実装と同じテストベクトル（mcp/tests/ai_view_cases.yaml）で確かめる。
#   ruby mcp/prototype_rb/test_ai_view.rb
require_relative "lib/ai_view"
require_relative "lib/yaml_data"

doc = YamlData.load_file(File.expand_path("../tests/ai_view_cases.yaml", __dir__))
ok_all = true
n = 0
report = lambda do |ok, label, expect, got|
  n += 1
  ok_all &&= ok
  puts "#{ok ? 'OK' : 'NG'}  #{label}#{ok ? '' : "  期待 #{expect.inspect} / 実際 #{got.inspect}"}"
end

doc["anchor_cases"].each do |c|
  a, basis = AiView.resolve_anchor(c["study_ai"], c["has_randomization"], c["values"])
  got = { "anchor" => a&.iso8601, "basis" => basis }
  report.call(got == c["expect"], "起点: #{c['name']}", c["expect"], got)
end

doc["value_cases"].each do |c|
  anchor = c["anchor"] ? Date.iso8601(c["anchor"]) : nil
  got = begin
    AiView.to_ai(c["value"], c["item"], doc["codelists"], anchor, c["lang"] || "ja", c["state"] || "value")
  rescue StandardError => e
    "例外: #{e.message}"
  end
  report.call(got == c["expect"], "値: #{c['name']}", c["expect"], got)
end

(doc["query_text_cases"] || []).each do |c|
  got = AiView.check_query_text(c["text"], c["blinded"], c["arm_terms"])
  report.call(got == c["expect"], "クエリ文: #{c['name']}", c["expect"], got)
end

puts "\n#{n} ケース  結果: #{ok_all ? 'すべて合格' : '不合格あり'}"
exit(ok_all ? 0 : 1)
