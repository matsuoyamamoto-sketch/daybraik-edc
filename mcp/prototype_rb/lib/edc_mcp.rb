# frozen_string_literal: true

# EDC の MCP サーバ（リソースサーバ側）の Ruby 試作。公式 Ruby SDK（mcp gem）の評価用（DS-08）。
#
# SDK に任せるもの: Streamable HTTP（Rack アプリ）、JSON-RPC、initialize とプロトコル版の取り決め、Host・Origin の確認、
#                   Bearer トークンの確認と 401 の WWW-Authenticate、保護リソースのメタデータ（RFC 9728）、
#                   tools/list・tools/call の振り分け、出力スキーマの確認。
# EDC 側で持つもの: ツールごとのスコープ・権限、入力の検査とエラーの形（MCP 設計書 5.1）、ページング、
#                   AI ビュー変換（ai_view.rb）、アクセスログ、流量制限、1 日の読み取り症例数の警告（DS-08 決定）。
# 認可サーバ（ログイン・トークン発行）は Rails では Doorkeeper が受け持つため、ここでは作らない。
# 試作では起動時に利用者ごとのテスト用トークンを作り、.local/tokens.json にだけ書く（チャットや文書に書かない）。
require "json"
require "digest"
require "securerandom"
require "base64"
require "time"
require "mcp"
require "json_schemer"
require_relative "ai_view"
require_relative "yaml_data"

module EdcMcp
  ROOT = File.expand_path("../../..", __dir__)
  GENERATED = File.join(ROOT, "mcp", "schema", "generated")
  TOOLS = JSON.parse(File.read(File.join(GENERATED, "tools.uat.json"), encoding: "UTF-8"))["tools"].to_h { [_1["name"], _1] }
  POLICY = JSON.parse(File.read(File.join(GENERATED, "policy.json"), encoding: "UTF-8"))["tools"]
  SCOPES = POLICY.values.map { _1["scope"] }.uniq.sort
  IMPLEMENTED = %w[whoami study_list subject_list form_data_get].freeze
  SERVER_VERSION = "prototype-rb-0.1"
  RATE_PER_MIN = 120          # 利用者ごとの呼び出し上限（基本設計 8 章）
  TOKEN_TTL = 15 * 60         # アクセストークン 15 分（DS-02 決定 4）

  def self.now = Process.clock_gettime(Process::CLOCK_REALTIME)
  def self.utc_iso = Time.now.utc.iso8601(3)

  # 時刻順に並ぶ 26 文字（Crockford Base32）。試作の request_id 用
  CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  def self.ulid
    n = ((now * 1000).to_i << 80) | SecureRandom.random_number(1 << 80)
    Array.new(26) { |i| CROCKFORD[(n >> (5 * (25 - i))) & 31] }.join
  end

  # JSON Lines の記録（アクセスログ・呼び出しの記録）
  class JsonlLog
    def initialize(path)
      @path = path
      @lock = Mutex.new
    end

    def write(**rec)
      line = JSON.generate({ at: EdcMcp.utc_iso, **rec }) + "\n"
      @lock.synchronize { File.write(@path, line, mode: "a", encoding: "UTF-8") }
    end
  end

  # ツールの失敗（isError: true と structuredContent.error で返す。MCP 設計書 5.1）
  class ToolError < StandardError
    attr_reader :code, :details

    def initialize(code, message, details = {})
      super(message)
      @code = code
      @details = details
    end
  end

  # =============================================================== データ（架空。Python 試作と同じ fixtures.yaml）
  class Store
    attr_reader :env, :roles, :users, :studies

    def initialize(path)
      fx = YamlData.load_file(path)
      @env = fx["env"]
      @roles = fx["roles"]
      # パスワードは使わない（認可サーバは作らない）。平文を保持しないよう読み込み直後に捨てる
      @users = fx["users"].to_h { |u| [u["login"], u.except("password")] }
      @studies = fx["studies"].to_h do |s|
        if s["spec"]
          spec = YamlData.load_file(File.join(ROOT, s["spec"]))
          st = spec["study"]
          s = s.merge("spec" => spec, "ix" => index(spec), "name" => st["name"], "blinding" => st["blinding"],
                      "regulatory_category" => st["regulatory_category"],
                      "codelists" => spec["codelists"].to_h { [_1["oid"], _1] })
        end
        [s["study"], s]
      end
    end

    def permissions(user, study)
      (user["roles"][study] || []).flat_map { @roles[_1] }.uniq
    end

    private

    def index(spec)
      items = {}
      spec["forms"].each do |f|
        f["item_groups"].each { |g| g["items"].each { |it| items["#{f['oid']}.#{it['oid']}"] = [f, g, it] } }
      end
      { "forms" => spec["forms"].to_h { [_1["oid"], _1] }, "items" => items,
        "events" => spec["events"].to_h { [_1["oid"], _1] } }
    end
  end

  # =============================================================== トークンの確認（Rails では Doorkeeper の表を引く）
  class TokenVerifier
    def initialize(store, resource)
      @resource = resource
      @tokens = {}
      @issued = {}
      store.users.each_value do |u|
        raw = SecureRandom.urlsafe_base64(32)
        @issued[u["login"]] = raw
        @tokens[Digest::SHA256.hexdigest(raw)] = { "login" => u["login"], "scopes" => u["scopes"],
                                                   "exp" => EdcMcp.now + TOKEN_TTL }
      end
    end

    # 試作のテストだけが読む（平文はこのファイルにだけ書く）
    def write_test_tokens(path) = File.write(path, JSON.pretty_generate(@issued), encoding: "UTF-8")

    # SDK の約束: 無効なら InvalidTokenError を上げる（期限切れを含む）。メッセージは WWW-Authenticate に出るため秘密を含めない
    def verify(token)
      t = @tokens[Digest::SHA256.hexdigest(token.to_s)]
      raise MCP::Server::OAuth::InvalidTokenError, "トークンが無効です" if t.nil? || t["exp"] < EdcMcp.now

      MCP::Server::OAuth::AccessToken.new(token: token, client_id: "edc-claude-code-uat", scopes: t["scopes"],
                                          expires_at: t["exp"].to_i, subject: t["login"], resource: @resource)
    end
  end

  # SDK の入力検査を止める。SDK の検査は「必須の引数がない」を本文だけの isError で返し、MCP 設計書 5.1 のエラーの形
  # （structuredContent.error.code = INVALID_INPUT と request_id）にならないため。検査は Dispatcher が json_schemer で行う。
  # tools/list には元のスキーマがそのまま出る（to_h は変えない）。
  class EdcInputSchema < MCP::Tool::InputSchema
    def missing_required_arguments(_arguments) = []
    def validate_arguments(_arguments) = nil
  end

  # =============================================================== ツールの振り分け（Rails の Mcp::Dispatcher に当たる）
  class Dispatcher
    def initialize(store, access_log, daily_warn:)
      @store = store
      @access_log = access_log
      @daily_warn = daily_warn
      @validators = TOOLS.transform_values { JSONSchemer.schema(_1["inputSchema"]) }
      @calls = Hash.new { |h, k| h[k] = [] }
      @daily = Hash.new { |h, k| h[k] = {} }   # [login, study, 日付] => {症例 => true}
      @lock = Mutex.new
    end

    # 利用者のスコープと権限で見えるツール（tools/list と tools/call の両方がこれで絞る）
    def visible(login, scopes)
      user = @store.users[login]
      TOOLS.keys.select do |name|
        pol = POLICY[name]
        next false if pol["envs"].fetch(@store.env, "none") == "none" || !scopes.include?(pol["scope"])

        pol["permission"].nil? || user["roles"].keys.any? { @store.permissions(user, _1).include?(pol["permission"]) }
      end
    end

    def call(name, args, auth)
      rid = "req_#{EdcMcp.ulid}"
      user = @store.users[auth.subject]
      args = JSON.parse(JSON.generate(args))          # SDK は記号のキーで渡すため、文字列のキーに戻す
      begin
        rate_limit(user["login"])
        pol = POLICY[name]
        unless auth.scopes.include?(pol["scope"])
          raise ToolError.new("SCOPE_REQUIRED", "このツールにはスコープ #{pol['scope']} が必要です。")
        end
        # 絞り込みなしはスキーマ（anyOf）でも弾かれるが、利用者に分かるよう専用のコードを先に返す（Python 試作と同じ順）
        if pol["filter_required"] && name == "subject_list" && (args.keys & %w[site status]).empty?
          raise ToolError.new("FILTER_REQUIRED", "施設（site）か状態（status）を指定してください。")
        end
        errors = @validators[name].validate(args).first(10).map do |e|
          { "path" => e["data_pointer"].empty? ? "(root)" : e["data_pointer"], "message" => e["error"] }
        end
        raise ToolError.new("INVALID_INPUT", "入力がスキーマに合いません。", { "errors" => errors }) if errors.any?
        raise ToolError.new("NOT_IMPLEMENTED", "#{name} は試作では未実装です。") unless IMPLEMENTED.include?(name)

        study = args["study"]
        if pol["study_scoped"] || study
          s = @store.studies[study]
          raise ToolError.new("NOT_FOUND", "試験 #{study} がない、又は権限がありません。") if s.nil? || !user["roles"].key?(study)
          if pol["permission"] && !@store.permissions(user, study).include?(pol["permission"])
            raise ToolError.new("PERMISSION_DENIED", "試験 #{study} でのロールに権限 #{pol['permission']} がありません。")
          end
        end
        result, summary = send("t_#{name}", rid, args, user, auth)
      rescue ToolError => e
        body = { "request_id" => rid, "error" => { "code" => e.code, "message" => e.message, "details" => e.details } }
        return MCP::Tool::Response.new([{ type: "text", text: "#{e.code}: #{e.message}" }], error: true, structured_content: body)
      end
      MCP::Tool::Response.new([{ type: "text", text: summary }, { type: "text", text: JSON.generate(result) }],
                              structured_content: result)
    end

    private

    def rate_limit(login)
      t = EdcMcp.now
      @lock.synchronize do
        q = @calls[login].select { _1 > t - 60 }
        raise ToolError.new("RATE_LIMITED", "呼び出しが多すぎます。1 分ほど待ってください。") if q.size >= RATE_PER_MIN

        @calls[login] = q << t
      end
    end

    # 1 日に読んだ症例数（利用者・試験ごと）。目安を超えたら止めずに記録し、試験の管理者へ通知する（DS-08 決定）
    def count_subjects(login, study, subjects)
      key = [login, study, Time.now.utc.to_date.iso8601]
      @lock.synchronize do
        seen = @daily[key]
        before = seen.size
        subjects.each { seen[_1] = true }
        [seen.size, before <= @daily_warn && seen.size > @daily_warn]
      end
    end

    def log_read(rid, user, tool, study, filters, subjects, extra = {})
      total, crossed = count_subjects(user["login"], study, subjects)
      @access_log.write(request_id: rid, login: user["login"], channel: "mcp", tool: tool, study: study, filters: filters,
                        returned: { subjects: subjects, **extra }, subjects_today: total,
                        daily_warning: total > @daily_warn ? true : nil)
      return unless crossed

      # Rails では試験の管理者へメール（SES）。試作では記録だけ
      @access_log.write(request_id: rid, event: "daily_read_warning", login: user["login"], study: study,
                        subjects_today: total, threshold: @daily_warn)
    end

    def page(items, args, key, default_size)
      size = args["page_size"] || default_size
      off = 0
      if args["cursor"]
        begin
          c = JSON.parse(Base64.urlsafe_decode64(args["cursor"] + "=" * ((4 - args["cursor"].size % 4) % 4)))
          off = Integer(c["o"])
          k = c["k"]
        rescue StandardError
          raise ToolError.new("INVALID_INPUT", "cursor が正しくありません。")
        end
        raise ToolError.new("INVALID_INPUT", "cursor は同じ条件の前回の応答のものを渡してください。") if k != key
      end
      nxt = (Base64.urlsafe_encode64(JSON.generate({ o: off + size, k: key }), padding: false) if off + size < items.size)
      [items[off, size] || [], nxt]
    end

    def key_of(*parts) = Digest::SHA256.hexdigest(JSON.generate(parts))[0, 12]

    # ---- A. 共通
    def t_whoami(rid, _args, user, auth)
      [{ "request_id" => rid, "env" => @store.env, "user" => { "login" => user["login"], "name" => user["name"] },
         "scopes" => auth.scopes.sort, "server_version" => SERVER_VERSION },
       "接続先: #{@store.env}（Ruby 試作） / 利用者: #{user['name']}（#{user['login']}）"]
    end

    def t_study_list(rid, args, user, _auth)
      rows = @store.studies.values.filter_map do |s|
        next unless @store.permissions(user, s["study"]).include?("study.read")
        next if args["status"] && s["status"] != args["status"]
        next if args["regulatory_category"] && s["regulatory_category"] != args["regulatory_category"]

        { "study" => s["study"], "name" => s["name"].is_a?(Hash) ? s["name"] : { "ja" => s["name"] },
          "regulatory_category" => s["regulatory_category"], "blinding" => s["blinding"], "status" => s["status"],
          "my_roles" => user["roles"][s["study"]] }
      end
      items, nxt = page(rows, args, key_of(args["status"], args["regulatory_category"]), 50)
      [{ "request_id" => rid, "total" => rows.size, "next_cursor" => nxt, "items" => items }, "試験 #{rows.size} 件"]
    end

    # ---- F. 臨床データ（AI ビュー）
    def anchor_of(s, subj)
      study_ai = s["spec"]["study"]["ai"] || {}
      values = (subj["sys"] || {}).dup
      [study_ai["reference_date"], study_ai["reference_fallback"]].each do |key|
        next if key.nil? || key.start_with?("SYS.")

        form, item = key.split(".")
        rec = (subj["records"] || []).find { _1["form"] == form && (_1["values"] || {})[item] }
        values[key] = rec["values"][item] if rec
      end
      AiView.resolve_anchor(study_ai, !s["spec"]["randomization"].nil?, values)
    end

    def t_subject_list(rid, args, user, _auth)
      s = @store.studies[args["study"]]
      rows = s["subjects"].filter_map do |subj|
        next if args["site"] && subj["site"] != args["site"]
        next if args["status"] && subj["status"] != args["status"]

        _, basis = anchor_of(s, subj)
        recs = subj["records"] || []
        sched = recs.reject { _1["event"] == "LOG" }
        expected = sched.map { _1["event"] }.uniq.sum { s["ix"]["events"][_1]["forms"].size }
        row = { "subject" => subj["subject"], "site" => subj["site"], "status" => subj["status"], "day_basis" => basis,
                "forms_entered" => recs.size, "forms_missing" => [0, expected - sched.size].max,
                "open_queries" => (subj["queries"] || []).size, "lock" => subj["lock"] || "none", "signed" => subj["signed"] || false,
                "forms_unsigned" => recs.count { _1["status"] == "complete" && !_1["signed"] },
                "forms_sdv_pending" => recs.count { _1["sdv"] == "pending" } }
        row["last_event"] = { "event" => sched.last["event"], "repeat" => sched.last["repeat"] || 1 } unless sched.empty?
        row
      end
      items, nxt = page(rows, args, key_of(args["study"], args["site"], args["status"]), 20)
      log_read(rid, user, "subject_list", args["study"], args.slice("site", "status"), items.map { _1["subject"] })
      [{ "request_id" => rid, "total" => rows.size, "next_cursor" => nxt, "items" => items },
       "症例 #{rows.size} 件（このページ #{items.size} 件）"]
    end

    def t_form_data_get(rid, args, user, _auth)
      s = @store.studies[args["study"]]
      subj = s["subjects"].find { _1["subject"] == args["subject"] }
      raise ToolError.new("NOT_FOUND", "症例 #{args['subject']} がありません。") unless subj

      anchor, basis = anchor_of(s, subj)
      conv = ->(form, item, v) { AiView.to_ai(v, s["ix"]["items"]["#{form}.#{item}"][2], s["codelists"], anchor) }
      out = (subj["records"] || []).filter_map do |rec|
        next if args["forms"] && !args["forms"].include?(rec["form"])
        next if args["events"] && !args["events"].include?(rec["event"])

        f = rec["form"]
        item = { "event" => rec["event"], "repeat" => rec["repeat"] || 1, "form" => f, "status" => rec["status"] || "in_progress",
                 "lock" => rec["lock"] || "none", "signed" => rec["signed"] || false, "sdv" => rec["sdv"] || "not_required",
                 "values" => (rec["values"] || {}).to_h { |k, v| [k, conv.call(f, k, v)] } }
        if rec["rows"]
          item["rows"] = rec["rows"].transform_values { |rows| rows.map { |r| r.to_h { |k, v| [k, conv.call(f, k, v)] } } }
        end
        qs = (subj["queries"] || []).select { _1["event"] == rec["event"] && _1["form"] == f }
                                    .map { |q| { "item" => q["item"], "query_id" => q["query_id"], **q.slice("row") } }
        item["open_queries"] = qs unless qs.empty?
        item
      end
      items, nxt = page(out, args, key_of(args["study"], args["subject"], args["forms"], args["events"]), 20)
      log_read(rid, user, "form_data_get", args["study"], args.slice("forms", "events"), [subj["subject"]],
               forms: items.map { "#{_1['event']}/#{_1['form']}" })
      [{ "request_id" => rid, "subject" => subj["subject"], "day_basis" => basis, "next_cursor" => nxt, "items" => items },
       "症例 #{subj['subject']} のフォーム #{out.size} 件（このページ #{items.size} 件、起点: #{basis}）"]
    end
  end

  # =============================================================== 組み立て（Rails では config/routes.rb で /mcp に mount する）
  def self.build_app(port:, daily_warn: 500, log_dir: File.join(__dir__, "..", ".local"))
    Dir.mkdir(log_dir) unless Dir.exist?(log_dir)
    store = Store.new(File.join(ROOT, "mcp", "prototype", "fixtures.yaml"))
    base = "http://127.0.0.1:#{port}"
    resource = "#{base}/mcp"
    verifier = TokenVerifier.new(store, resource)
    verifier.write_test_tokens(File.join(log_dir, "tokens.json"))
    access_log = JsonlLog.new(File.join(log_dir, "access_log.jsonl"))
    rpc_log = JsonlLog.new(File.join(log_dir, "rpc_log.jsonl"))
    dispatcher = Dispatcher.new(store, access_log, daily_warn: daily_warn)

    tools = TOOLS.to_h do |name, t|
      anno = t["annotations"] || {}
      klass = MCP::Tool.define(
        name: name, title: t["title"], description: t["description"],
        input_schema: EdcInputSchema.new(t["inputSchema"]), output_schema: t["outputSchema"],
        annotations: { read_only_hint: anno["readOnlyHint"], destructive_hint: anno["destructiveHint"],
                       idempotent_hint: anno["idempotentHint"], open_world_hint: anno["openWorldHint"] }.compact
      ) { |server_context:, **args| dispatcher.call(name, args, server_context.auth_info) }
      [name, klass]
    end

    config = MCP::Configuration.new(
      validate_tool_call_arguments: false,     # 入力の検査は Dispatcher（エラーの形を揃える）
      validate_tool_call_results: true,        # 出力が outputSchema に合わなければ内部エラー（定義と実装のずれを見逃さない）
      # 呼び出しの記録（Rails では監査証跡・アクセスログの request_id と結ぶ）。秘密・臨床データは入れない
      instrumentation_callback: lambda { |d|
        rpc_log.write(method: d[:method], tool: d[:tool_name], error: d[:error], duration: d[:duration]&.round(4),
                      client: d[:client])
      },
      exception_reporter: ->(e, _ctx) { warn "#{EdcMcp.utc_iso} ERROR #{e.class}: #{e.message}" }
    )
    server = MCP::Server.new(
      name: "daybraik-prototype-rb", title: "EDC（Ruby 試作・UAT）", version: SERVER_VERSION, tools: tools.values,
      instructions: "EDC の試作サーバ（UAT・架空データ）。最初に whoami で接続先を確認する。" \
                    "臨床データの日付は相対日（dy。Day 1 が起点）で返る。実日付は返らない。",
      configuration: config
    )
    server.tools_list_handler do |_params, server_context:|
      auth = server_context.auth_info
      auth ? dispatcher.visible(auth.subject, auth.scopes).map { tools[_1] } : []
    end

    metadata = MCP::Server::OAuth::ProtectedResourceMetadata.new(
      resource: resource, authorization_servers: [base], scopes_supported: SCOPES, resource_name: "EDC（Ruby 試作・UAT）"
    )
    transport = MCP::Server::Transports::StreamableHTTPTransport.new(
      server, stateless: true, enable_json_response: true,
      allowed_hosts: ["127.0.0.1:#{port}", "localhost:#{port}"],
      token_verifier: verifier, resource_metadata: metadata
    )
    app = Rack::Builder.new do
      use MCP::Server::OAuth::ProtectedResourceMetadataMiddleware, metadata
      map("/mcp") { run transport }
      run ->(_env) { [404, { "content-type" => "application/json" }, ['{"error":"not_found"}']] }
    end
    [app, metadata]
  end
end
