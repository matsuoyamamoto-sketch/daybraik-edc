# frozen_string_literal: true

# EC-DSL の Ruby 版を確かめる（基本設計 5.3 の 1）。外部の gem は使わない。
#   ruby spec/ruby/test_ecdsl.rb [spec の YAML ...]
#
# 1. 共通のテストケース（spec/tests/ecdsl_cases.yaml。Python の参照実装と同じもの）
# 2. spec の edit_checks[].tests（既定: spec/examples/sample_study.yaml と studies/*/*_spec.yaml）を、
#    spec_lint.py と同じ文脈の組み立てで run_check し、期待（pass / fail / skip）と比べる
require_relative "lib/ecdsl"
require_relative "lib/spec_yaml"

$stdout.set_encoding("UTF-8")
ROOT = File.expand_path("../..", __dir__)

# 型まで同じ値か（Float は符号付きのゼロと NaN も区別する）
def same?(a, b)
  return false unless a.class == b.class
  return [a].pack("G") == [b].pack("G") || (a.nan? && b.nan?) if a.is_a?(Float)
  return a.size == b.size && a.zip(b).all? { |x, y| same?(x, y) } if a.is_a?(Array)

  a == b
end

def context(doc, c)
  data = (c["data"] || {}).dup
  data[Ecdsl::CTX_GROUPS] = doc["groups"] || {}
  if c.key?("row")
    data[Ecdsl::CTX_ROW] = c["row"]
    data[Ecdsl::CTX_TARGET_GROUP] = c["target_group"]
  end
  if c.key?("event")
    data[Ecdsl::CTX_EVENT] = c["event"]
    data[Ecdsl::CTX_REPEAT] = c.fetch("repeat", 1)
    data[Ecdsl::CTX_WINDOWS] = doc["windows"] || {}
  end
  data
end

# [合否, 期待, 実際]
def run_case(doc, c)
  data = context(doc, c)
  if c.key?("check")
    got = Ecdsl.run_check(c["check"]["condition"], c["check"]["assert"], data)
    return [got == c["expect_check"], c["expect_check"], got]
  end
  begin
    node, refs = Ecdsl.parse(c["expr"])
  rescue Ecdsl::DslError => e
    return [e.message == c["parse_error"], c["parse_error"], e.message] if c.key?("parse_error")

    return [false, c["expect"], "構文の誤り: #{e.message}"]
  end
  return [false, c["parse_error"], "構文は正しい"] if c.key?("parse_error")
  return [refs == c["refs"] && Ecdsl.refs_of(node) == c["refs"], c["refs"], refs] if c.key?("refs")

  begin
    got = Ecdsl.evaluate(node, data)
  rescue Ecdsl::DslError => e
    return [c["expect_error"] == true, c.fetch("expect", "値"), "誤り: #{e.message}"]
  end
  return [false, "誤り", got] if c["expect_error"]

  [same?(got, c["expect"]), c["expect"], got]
end

# spec の edit_checks[].tests（spec_lint.py の check_edit_checks と同じ文脈）
def spec_tests(path)
  spec = SpecYaml.load_file(path)
  groups = {}
  (spec["forms"] || []).each do |f|
    f["item_groups"].each { |g| g["items"].each { |it| groups["#{f['oid']}.#{it['oid']}"] = g["oid"] } }
  end
  windows = (spec["events"] || []).select { _1["window"] }.to_h { [_1["oid"], _1["window"]] }
  results = []
  (spec["edit_checks"] || []).each do |ec|
    (ec["tests"] || []).each_with_index do |t, i|
      data = t["data"].dup
      data[Ecdsl::CTX_GROUPS] = groups
      if t.key?("row")
        data[Ecdsl::CTX_ROW] = t["row"]
        data[Ecdsl::CTX_TARGET_GROUP] = groups[ec["target"]]
      end
      if t.key?("event")
        data[Ecdsl::CTX_EVENT] = t["event"]
        data[Ecdsl::CTX_REPEAT] = t.fetch("repeat", 1)
        data[Ecdsl::CTX_WINDOWS] = windows
      end
      got = begin
        Ecdsl.run_check(ec["condition"], ec["assert"], data)
      rescue Ecdsl::DslError => e
        "誤り: #{e.message}"
      end
      results << ["#{ec['oid']}.tests[#{t['name'] || "##{i + 1}"}]", t["expect"], got]
    end
  end
  results
end

ok_all = true
n = 0
cases_path = File.join(ROOT, "spec", "tests", "ecdsl_cases.yaml")
doc = SpecYaml.load_file(cases_path)
puts "--- 共通のテストケース（#{File.basename(cases_path)}）"
doc["cases"].each do |c|
  ok, expect, got = run_case(doc, c)
  n += 1
  ok_all &&= ok
  puts "#{ok ? 'OK' : 'NG'}  #{c['name']}#{ok ? '' : "  期待 #{expect.inspect} / 実際 #{got.inspect}"}"
end

specs = ARGV.empty? ? [File.join(ROOT, "spec", "examples", "sample_study.yaml")] + Dir.glob(File.join(ROOT, "studies", "*", "*_spec.yaml")).sort : ARGV
specs.each do |path|
  rs = spec_tests(path)
  bad = rs.reject { _2 == _3 }
  n += rs.size
  ok_all &&= bad.empty?
  puts "--- spec のテスト（#{path.delete_prefix("#{ROOT}/")}）: #{rs.size} 件、不一致 #{bad.size} 件"
  bad.each { |name, expect, got| puts "NG  #{name}  期待 #{expect} / 実際 #{got}" }
end

puts "\n#{n} ケース  結果: #{ok_all ? 'すべて合格' : '不合格あり'}"
exit(ok_all ? 0 : 1)
