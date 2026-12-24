# frozen_string_literal: true

module Mcp
  # /mcp（DS-08 3 章、5 章）。SDK の Streamable HTTP をステートレス（決定 4）で使う Rack アプリ。config/routes.rb で mount する
  #
  # - Host の確認（DNS リバインディング対策。環境の FQDN と loopback だけ）と Bearer トークンの確認（Mcp::TokenVerifier）は SDK が行う。
  #   無効なら 401 と WWW-Authenticate: Bearer resource_metadata=…（保護リソースのメタデータは WellKnownController が返す）
  # - ツールの定義は config/mcp/tools.<env>.json（tools.yaml の生成物の写し）。tools/list と tools/call は、利用者に見えるツール
  #   （Mcp::Policy.visible）だけを扱う。見えないツールの呼び出しは JSON-RPC のエラー -32602
  # - 入力の検査は SDK に任せない（Mcp::InputSchema、決定 5）。出力は SDK が outputSchema で確かめる
  module Endpoint
    VERSION = "0.1.0"
    INSTRUCTIONS = "EDC（電子データ収集）の MCP サーバです。作業の最初に whoami で接続先の環境（dev / uat / production）を確かめてください。" \
                   "試験定義の変更は spec_validate → spec_plan → 利用者が差分を確認 → spec_apply の順に行います。" \
                   "臨床データの日付は相対日（Day 1 が起点）で返り、実日付は返りません。"

    module_function

    def call(env)
      return [ 404, { "content-type" => "application/json" }, [ '{"error":"not_found"}' ] ] unless [ "", "/" ].include?(env["PATH_INFO"].to_s)

      request = ActionDispatch::Request.new(env)
      Current.request_id = request.request_id.presence || Edc::Ids.request_id
      Current.client_ip = request.remote_ip
      Current.user_agent = request.user_agent.to_s[0, 500].presence
      transport.call(env)
    end

    def transport = @transport ||= build_transport

    def metadata
      @metadata ||= MCP::Server::OAuth::ProtectedResourceMetadata.new(
        resource: Settings.resource, authorization_servers: [ Settings.issuer ], scopes_supported: Policy.scopes,
        resource_name: "EDC（#{Settings.env_label}）"
      )
    end

    # 名前 => SDK のツールのクラス（定義のあるもの。見せるかは tools_list_handler が決める）
    def tool_classes
      @tool_classes ||= Policy.tools.values.select(&:definition).to_h { [ _1.name, define(_1) ] }
    end

    def define(tool)
      d = tool.definition
      anno = d["annotations"] || {}
      name = tool.name
      MCP::Tool.define(
        name:, title: d["title"], description: d["description"], input_schema: InputSchema.new(d["inputSchema"]),
        output_schema: d["outputSchema"],
        annotations: { read_only_hint: anno["readOnlyHint"], destructive_hint: anno["destructiveHint"],
                       idempotent_hint: anno["idempotentHint"], open_world_hint: anno["openWorldHint"] }.compact
      ) { |server_context:, **args| Dispatcher.call(name, args, server_context) }
    end

    def build_transport
      server = MCP::Server.new(
        name: Settings.all.fetch(:server_name), title: "#{Settings.all.fetch(:server_title)}（#{Settings.env_label}）",
        version: VERSION, tools: tool_classes.values, instructions: INSTRUCTIONS, configuration:
      )
      server.tools_list_handler do |_params, server_context:|
        auth = server_context.auth_info
        next [] unless auth

        ctx = Dispatcher.context(auth, Current.request_id || Edc::Ids.request_id)
        Policy.visible(auth.scopes, Dispatcher.permissions(ctx)).map { tool_classes.fetch(_1.name) }
      end
      MCP::Server::Transports::StreamableHTTPTransport.new(
        server, stateless: true, enable_json_response: true, allowed_hosts: [ Settings.host ],
                token_verifier: TokenVerifier.new, resource_metadata: metadata, max_request_bytes: Settings.max_request_bytes
      )
    end

    # 呼び出しの記録（運用ログ。メソッド・ツール・所要時間・クライアント。引数・結果は入れない）と想定外の例外
    def configuration
      MCP::Configuration.new(
        validate_tool_call_arguments: false, validate_tool_call_results: true,
        instrumentation_callback: lambda { |d|
          Rails.logger.info do
            "[mcp] #{JSON.generate({ request_id: Current.request_id, method: d[:method], tool: d[:tool_name], error: d[:error],
                                     ms: d[:duration] && (d[:duration] * 1000).round, client: d[:client] }.compact)}"
          end
        },
        exception_reporter: lambda { |e, _ctx|
          level = e.is_a?(MCP::Server::RequestHandlerError) ? :warn : :error
          Rails.logger.public_send(level) { "[mcp] #{JSON.generate({ request_id: Current.request_id, error: e.class.name, message: e.message.to_s[0, 300] })}" }
        }
      )
    end
  end
end
