# frozen_string_literal: true

# EDC の MCP サーバ（Ruby 試作）の自動テスト。Python 試作の test_prototype.py の MCP 部分と同じことを、
# 公式 Ruby SDK（mcp gem）の上で確かめる。認可サーバ（ログイン・PKCE・トークン発行）は Rails では Doorkeeper のため対象外。
#   ruby mcp/prototype_rb/test_server.rb
#
# 1. 保護リソースのメタデータ（RFC 9728）・401 と WWW-Authenticate・Host の確認（DNS リバインディング対策）
# 2. initialize・通知・ステートレス（セッション ID を出さない）
# 3. tools/list を利用者のスコープと権限で絞る
# 4. 4 ツール（出力は SDK が outputSchema で検証）・ページング・AI ビュー
# 5. エラーの形（MCP 設計書 5.1）: INVALID_INPUT・FILTER_REQUIRED・NOT_FOUND・NOT_IMPLEMENTED
# 6. アクセスログ・1 日の読み取り症例数の警告（DS-08 決定）・ログに秘密が残らない
require "json"
require "net/http"
require "socket"
require "tmpdir"
require "rack"
require "rackup"
require "rackup/handler/webrick"
require_relative "lib/edc_mcp"

FX = YamlData.load_file(File.join(EdcMcp::ROOT, "mcp", "prototype", "fixtures.yaml"))
REAL_DATE = /(19|20)\d{2}[-\/]\d{2}/
$fails = 0
$n = 0

def check(name, ok, detail = "")
  $n += 1
  $fails += 1 unless ok
  puts "#{ok ? 'OK' : 'NG'}  #{name}#{ok || detail.to_s.empty? ? '' : "  … #{detail}"}"
end

port = TCPServer.open("127.0.0.1", 0) { _1.addr[1] }
logdir = Dir.mktmpdir("edc_mcp_rb")
DAILY_WARN = 2 # テストでは目安を小さくして警告を起こす
app, metadata = EdcMcp.build_app(port: port, daily_warn: DAILY_WARN, log_dir: logdir)
tokens = JSON.parse(File.read(File.join(logdir, "tokens.json")))
server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1", Port: port, AccessLog: [],
                                 Logger: WEBrick::Log.new($stderr, WEBrick::Log::ERROR))
server.mount "/", Rackup::Handler::WEBrick, app
th = Thread.new { server.start }

HTTP = Net::HTTP.new("127.0.0.1", port)
HTTP.start

def req(method, path, body: nil, headers: {})
  r = (method == "GET" ? Net::HTTP::Get : Net::HTTP::Post).new(path)
  r["Host"] = headers.delete("Host") || "127.0.0.1:#{HTTP.port}"
  headers.each { r[_1] = _2 }
  if body
    r["Content-Type"] = "application/json"
    r["Accept"] ||= "application/json, text/event-stream"
    r.body = JSON.generate(body)
  end
  res = HTTP.request(r)
  data = begin
    JSON.parse(res.body.to_s)
  rescue JSON::ParserError
    res.body.to_s
  end
  [res.code.to_i, res, data]
end

class Mcp
  def initialize(token) = (@token = token; @id = 0)

  def rpc(method, params = nil)
    body = { jsonrpc: "2.0", id: (@id += 1), method: method }
    body[:params] = params if params
    req("POST", "/mcp", body: body, headers: { "Authorization" => "Bearer #{@token}", "MCP-Protocol-Version" => "2025-06-18" })
  end

  def call(name, args = {})
    _, _, d = rpc("tools/call", { name: name, arguments: args })
    d["result"] || d
  end
end

begin
  # ------------------------------------------------------------- 1. メタデータ・401・Host
  st, _, prm = req("GET", "/.well-known/oauth-protected-resource/mcp")
  check("保護リソースのメタデータ（RFC 9728）", st == 200 && prm["resource"] == "http://127.0.0.1:#{port}/mcp" &&
        prm["scopes_supported"].include?("edc.data"), prm.inspect)
  st, res, = req("POST", "/mcp", body: { jsonrpc: "2.0", id: 1, method: "tools/list" })
  www = res["WWW-Authenticate"].to_s
  check("トークンなしの /mcp は 401 と resource_metadata", st == 401 && www.include?("resource_metadata=") &&
        www.include?("/.well-known/oauth-protected-resource/mcp"), "#{st} #{www}")
  st, res, = req("POST", "/mcp", body: { jsonrpc: "2.0", id: 1, method: "tools/list" },
                                 headers: { "Authorization" => "Bearer not-a-token" })
  check("無効なトークンは 401 と invalid_token", st == 401 && res["WWW-Authenticate"].to_s.include?("invalid_token"),
        res["WWW-Authenticate"])
  st, = req("POST", "/mcp", body: { jsonrpc: "2.0", id: 1, method: "tools/list" },
                            headers: { "Host" => "evil.example:#{port}", "Authorization" => "Bearer #{tokens['dm.test']}" })
  check("Host が自分以外なら 403（DNS リバインディング対策）", st == 403, st)

  # ------------------------------------------------------------- 2. initialize・通知・ステートレス
  m = Mcp.new(tokens["dm.test"])
  st, res, d = m.rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "0" } })
  check("initialize: クライアントの版を返す", st == 200 && d.dig("result", "protocolVersion") == "2025-06-18", d.inspect[0, 300])
  check("ステートレス: Mcp-Session-Id を出さない", res["Mcp-Session-Id"].nil?, res["Mcp-Session-Id"])
  check("サーバ名と instructions", d.dig("result", "serverInfo", "name") == "daybraik-prototype-rb" &&
        d.dig("result", "instructions").to_s.include?("whoami"))
  st, = req("POST", "/mcp", body: { jsonrpc: "2.0", method: "notifications/initialized" },
                            headers: { "Authorization" => "Bearer #{tokens['dm.test']}" })
  check("通知には 202", st == 202, st)

  # ------------------------------------------------------------- 3. tools/list
  _, _, d = m.rpc("tools/list")
  tools = d.dig("result", "tools") || []
  names = tools.map { _1["name"] }.to_set
  dm = FX["users"].find { _1["login"] == "dm.test" }
  dm_perms = FX["roles"]["DM"]
  expected = EdcMcp::POLICY.select do |_, p|
    p["envs"].fetch("uat", "none") != "none" && dm["scopes"].include?(p["scope"]) &&
      (p["permission"].nil? || dm_perms.include?(p["permission"]))
  end.keys.to_set
  check("tools/list: DM のロールで使える #{expected.size} ツール（施設・ユーザー管理は出ない）",
        names == expected && EdcMcp::TOOLS.size == 32 && !names.include?("site_plan"), (names ^ expected).to_a.sort.inspect)
  t = tools.find { _1["name"] == "form_data_get" } || {}
  check("ツール定義: inputSchema・outputSchema・annotations（readOnlyHint）がそのまま出る",
        t.dig("inputSchema", "required") == EdcMcp::TOOLS["form_data_get"]["inputSchema"]["required"] &&
        t.dig("outputSchema", "properties", "items") && t.dig("annotations", "readOnlyHint") == true, t.keys.inspect)
  check("tools/list に $ref がない（2025-06-18 以前のクライアント向け）", !JSON.generate(tools).include?("$ref"))

  # ------------------------------------------------------------- 4. ツール
  who = m.call("whoami")
  check("whoami", who.dig("structuredContent", "user", "login") == "dm.test" && who.dig("structuredContent", "env") == "uat",
        who.inspect[0, 300])
  check("request_id の形式（req_ + ULID）", who.dig("structuredContent", "request_id").to_s.match?(/\Areq_[0-9A-Z]{26}\z/))
  sl = m.call("study_list")["structuredContent"] || {}
  check("study_list: 権限のある試験だけ（REG-001 は出ない）", (sl["items"] || []).map { _1["study"] } == ["EX-001"], sl.inspect[0, 300])

  r = m.call("subject_list", { study: "EX-001" })
  check("subject_list: 絞り込みなしは FILTER_REQUIRED", r["isError"] && r.dig("structuredContent", "error", "code") == "FILTER_REQUIRED",
        r.inspect[0, 300])
  r = m.call("subject_list", { study: "EX-001", site: "S01" })["structuredContent"] || {}
  basis = (r["items"] || []).to_h { [_1["subject"], _1["day_basis"]] }
  check("subject_list S01: 起点の種類（割付済み = reference、脱落 = fallback）",
        basis == { "S01-001" => "reference", "S01-002" => "fallback" }, basis.inspect)
  r = m.call("subject_list", { study: "EX-001", status: "screening" })["structuredContent"] || {}
  check("subject_list 状態で絞り込み: 起点なし = none",
        (r["items"] || []).map { [_1["subject"], _1["day_basis"]] } == [["S02-001", "none"]], r.inspect[0, 300])
  r = m.call("subject_list", { study: "EX-001", site: "S01", page_size: 1 })["structuredContent"] || {}
  r2 = m.call("subject_list", { study: "EX-001", site: "S01", page_size: 1, cursor: r["next_cursor"] })
  check("ページング: next_cursor で次のページ", r["next_cursor"] && r2.dig("structuredContent", "items", 0, "subject") == "S01-002")
  r3 = m.call("subject_list", { study: "EX-001", site: "S02", page_size: 1, cursor: r["next_cursor"] })
  check("ページング: 条件の違う cursor は INVALID_INPUT", r3["isError"] && r3.dig("structuredContent", "error", "code") == "INVALID_INPUT")

  fd = m.call("form_data_get", { study: "EX-001", subject: "S01-001" })
  text = JSON.generate(fd)
  check("form_data_get: 応答のどこにも実日付がない", !REAL_DATE.match?(text), text[REAL_DATE])
  rec = (fd.dig("structuredContent", "items") || []).to_h { [[_1["event"], _1["form"]], _1] }
  check("起点前の日付（同意日 2027-03-30、割付日 2027-04-12）= Day -13", rec.dig(%w[SCR IC], "values", "DSSTDAT") == { "dy" => -13 })
  check("生年月日（identifiable）は masked",
        rec.dig(%w[SCR DM], "values", "BRTHDAT") == { "masked" => true, "reason" => "identifiable" })
  ae = rec.dig(%w[LOG AE], "rows", "AE_MAIN") || [{}, {}]
  check("AE 発現日 2027-04-20 = Day 9", ae[0]["AESTDAT"] == { "dy" => 9 })
  check("部分日付 2027-05 = Day 20〜50（month）",
        ae[1]["AESTDAT"] == { "dy_min" => 20, "dy_max" => 50, "precision" => "month" }, ae[1]["AESTDAT"].inspect)
  check("AE 名（pass）の日付・電話番号は伏せ字",
        ae[1]["AETERM"].to_s.include?("[日付]") && ae[1]["AETERM"].to_s.include?("[電話]") && !ae[1]["AETERM"].to_s.include?("03-1234"),
        ae[1]["AETERM"])
  check("選択肢はコードと表示名", ae[0]["AETOXGR"] == { "code" => 1, "decode" => "Grade 1" })
  check("未入力は null", rec[%w[W4 VS]] && rec.dig(%w[W4 VS], "values").key?("PULSE") && rec.dig(%w[W4 VS], "values", "PULSE").nil?)
  check("未解決クエリ（行つき）",
        (rec.dig(%w[LOG AE], "open_queries") || []).include?({ "item" => "AESTDAT", "query_id" => "qry_00000000000000000000000002", "row" => 2 }))
  check("本文にも構造化と同じ JSON を入れる（古いクライアント向け）",
        JSON.parse(fd["content"][1]["text"]) == fd["structuredContent"])
  fd = m.call("form_data_get", { study: "EX-001", subject: "S02-001" })["structuredContent"] || {}
  check("起点のない症例: 日付は no_anchor で masked、day_basis = none",
        fd["day_basis"] == "none" && fd.dig("items", 0, "values", "BRTHDAT", "masked") == true)
  fd = m.call("form_data_get", { study: "EX-001", subject: "S01-002", forms: ["IE"] })["structuredContent"] || {}
  check("フォームで絞り込み・繰り返し行", (fd["items"] || []).map { _1["form"] } == ["IE"] &&
        fd.dig("items", 0, "rows", "IE_UNMET", 0, "IETESTCD", "code") == "IN02")

  # ------------------------------------------------------------- 5. エラーの形
  r = m.call("subject_list", { study: "REG-001", site: "S01" })
  check("権限のない試験: NOT_FOUND", r["isError"] && r.dig("structuredContent", "error", "code") == "NOT_FOUND")
  r = m.call("study_get", { study: "EX-001" })
  check("未実装ツール: NOT_IMPLEMENTED", r["isError"] && r.dig("structuredContent", "error", "code") == "NOT_IMPLEMENTED")
  r = m.call("whoami", { unexpected: 1 })
  check("知らない引数: INVALID_INPUT（request_id 付き）", r["isError"] && r.dig("structuredContent", "error", "code") == "INVALID_INPUT" &&
        r.dig("structuredContent", "request_id").to_s.start_with?("req_"), r.inspect[0, 300])
  r = m.call("form_data_get", { study: "EX-001" })
  errs = r.dig("structuredContent", "error", "details", "errors") || []
  check("必須の引数がない: SDK の文面ではなく INVALID_INPUT と箇所", r["isError"] &&
        r.dig("structuredContent", "error", "code") == "INVALID_INPUT" && errs.any?, r.inspect[0, 300])
  r = m.call("subject_list", { study: "EX-001", site: "S01", page_size: 0 })
  errs = r.dig("structuredContent", "error", "details", "errors") || []
  check("範囲外の値: INVALID_INPUT と箇所（/page_size）", errs.any? { _1["path"] == "/page_size" }, errs.inspect)
  _, _, d = m.rpc("tools/call", { name: "no_such_tool", arguments: {} })
  check("存在しないツール: JSON-RPC エラー（結果を返さない）", d["error"] && d["result"].nil?, d.inspect[0, 300])

  mm = Mcp.new(tokens["monitor.test"])
  _, _, d = mm.rpc("tools/list")
  mnames = (d.dig("result", "tools") || []).map { _1["name"] }
  check("モニター: tools/list に臨床データ・構築系が出ない",
        !mnames.include?("subject_list") && !mnames.include?("spec_apply") && mnames.include?("whoami"), mnames.sort.inspect)
  _, _, d = mm.rpc("tools/call", { name: "form_data_get", arguments: { study: "EX-001", subject: "S01-001" } })
  check("モニター: 見えないツールの呼び出しは拒否（JSON-RPC エラー）", d["error"] && d["result"].nil?, d.inspect[0, 300])

  # ------------------------------------------------------------- 6. ログ
  logs = Dir[File.join(logdir, "*.jsonl")].sum("") { File.read(_1, encoding: "UTF-8") }
  check("ログにトークンが残らない", tokens.values.none? { logs.include?(_1) })
  acc = File.readlines(File.join(logdir, "access_log.jsonl"), encoding: "UTF-8").map { JSON.parse(_1) }
  check("アクセスログ: form_data_get の対象症例を記録",
        acc.any? { _1["tool"] == "form_data_get" && _1.dig("returned", "subjects") == ["S01-001"] })
  warn_ev = acc.select { _1["event"] == "daily_read_warning" }
  check("1 日の読み取り症例数: 目安（試験では #{DAILY_WARN}）を超えたら 1 回だけ警告を記録（止めない）",
        warn_ev.size == 1 && warn_ev[0]["subjects_today"] == DAILY_WARN + 1 &&
        acc.any? { _1["tool"] == "form_data_get" && _1["daily_warning"] == true && _1["subjects_today"] == 3 }, warn_ev.inspect)
  rpc = File.readlines(File.join(logdir, "rpc_log.jsonl"), encoding: "UTF-8").map { JSON.parse(_1) }
  check("呼び出しの記録（SDK の instrumentation）: tools/call とツール名", rpc.any? { _1["method"] == "tools/call" && _1["tool"] == "form_data_get" })
  check("臨床データ（AE 名）が呼び出しの記録に入らない", !rpc.to_s.include?("[電話]") && !logs.include?("頭痛"))
ensure
  server.shutdown
  th.join(5)
  FileUtils.rm_rf(logdir)
end

puts "\n#{$n} 項目  結果: #{$fails.zero? ? 'すべて合格' : "不合格 #{$fails} 件"}"
exit($fails.zero? ? 0 : 1)
