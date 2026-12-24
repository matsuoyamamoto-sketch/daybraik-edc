# frozen_string_literal: true

# 差分テスト（spec/tests/test_ecdsl_diff.py）から呼ばれ、Ruby 版の結果を JSON Lines で返す。
#   ruby spec/ruby/ecdsl_eval.rb <ケースの .jsonl>      … 1 行 1 ケース {id, expr | check, data}
#   ruby spec/ruby/ecdsl_eval.rb --yaml <YAML>...       … YAML を読んだ結果（Python の読み込みとの突き合わせ）
require "json"
require_relative "lib/ecdsl"
require_relative "lib/spec_yaml"

$stdout.set_encoding("UTF-8")

def canon(node)
  if Ecdsl.node?(node) then node.map { |x| x.is_a?(Symbol) ? x.to_s : canon(x) }
  elsif node.is_a?(Array) then node.map { canon(_1) }
  else node
  end
end

def outcome
  { "ok" => yield }
rescue Ecdsl::DslError => e
  { "error" => "DslError", "message" => e.message }
rescue StandardError => e
  { "error" => e.class.name, "message" => e.message }
end

def run(c)
  data = c["data"] || {}
  if c.key?("check")
    return { "id" => c["id"], "check" => outcome { Ecdsl.run_check(c["check"]["condition"], c["check"]["assert"], data) } }
  end

  r = { "id" => c["id"] }
  parsed = outcome { Ecdsl.parse(c["expr"]) }
  if parsed.key?("error")
    r["parse"] = parsed
    return r
  end
  node, refs = parsed["ok"]
  r["parse"] = { "ok" => canon(node) }
  r["refs"] = refs
  r["refs_of"] = Ecdsl.refs_of(node)
  r["value"] = outcome { Ecdsl.evaluate(node, data) }
  r
end

if ARGV[0] == "--yaml"
  ARGV[1..].each do |path|
    puts JSON.generate({ "path" => path, "data" => SpecYaml.load_file(path) }, allow_nan: true)
  end
else
  File.foreach(ARGV.fetch(0), encoding: "UTF-8") do |line|
    next if line.strip.empty?

    puts JSON.generate(run(JSON.parse(line, allow_nan: true)), allow_nan: true)
  end
end
