# frozen_string_literal: true

require "json_schemer"

module Mcp
  # ツールの呼び出しの共通処理（DS-08 4 章）。上から順に確かめ、最初に失敗したもののエラーを返す
  #
  #   1 流量（RATE_LIMITED） 1.5 MCP を使える人か（AI の下書きの権限。PERMISSION_DENIED。DS-08 決定 12） 2 スコープ（SCOPE_REQUIRED） 3 絞り込み条件（FILTER_REQUIRED） 4 入力スキーマ（INVALID_INPUT）
  #   5 試験の存在と試験ロールの有無（NOT_FOUND。権限のない試験も同じ） 6 試験ロールの権限（PERMISSION_DENIED）
  #
  # 応答は structuredContent（outputSchema どおり。SDK が検証する）と content（日本語の短い要約と同じ JSON の本文）。
  # 失敗は isError: true と structuredContent.error（MCP 設計書 5.1）。どちらにも request_id（X-Request-Id と同じ）を入れる
  module Dispatcher
    # ハンドラに渡すもの。study は試験単位のツールだけ（Study。試験スコープの外で読んだ値）
    Call = Data.define(:ctx, :args, :study, :tool, :auth, :permissions, :client) do
      def study_permissions = study ? permissions[study.id] : Set.new
    end

    module_function

    def call(name, args, server_context)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      request_id = Current.request_id || Edc::Ids.request_id
      outcome = "ok"
      begin
        body, summary = run(name, JSON.parse(JSON.generate(args || {})), server_context, request_id)
        body = { "request_id" => request_id }.merge(body)
        MCP::Tool::Response.new([ { type: "text", text: summary }, { type: "text", text: JSON.generate(body) } ],
                                structured_content: body)
      rescue ToolError => e
        outcome = e.code
        failure(request_id, e)
      end
    ensure
      log(request_id, name, outcome, started)
    end

    def run(name, args, server_context, request_id)
      auth = server_context.auth_info or raise ToolError.new("UNAUTHENTICATED")
      tool = Policy.tool(name) or raise ToolError.new("NOT_FOUND")
      client = client_name(server_context)
      ctx = context(auth, request_id, client)
      RateLimiter.hit!(ctx.actor.id)
      perms = permissions(ctx)
      # 一覧に出さないツールを直に呼ばれても断る（Policy.visible と同じ規則。DS-08 決定 12）
      raise ToolError.new("PERMISSION_DENIED", I18n.t("mcp.errors.ai_users_only")) if perms.empty?
      raise ToolError.new("SCOPE_REQUIRED", I18n.t("mcp.errors.scope_required", scope: tool.scope)) unless auth.scopes.include?(tool.scope)
      raise ToolError.new("NOT_AVAILABLE_IN_ENV") unless tool.published?

      handler = Tools::REGISTRY[name] or raise ToolError.new("NOT_FOUND")
      check_filter!(handler, args) if tool.filter_required
      validate!(name, args)
      study = tool.study_scoped ? find_study!(ctx, args["study"], perms) : nil
      if study && tool.permission && !perms[study.id].include?(tool.permission)
        raise ToolError.new("PERMISSION_DENIED", I18n.t("mcp.errors.permission_required", study: study.oid, permission: tool.permission))
      end
      if study && tool.permission == "data.read_ai" && !ai_enabled?(ctx, study)
        raise ToolError.new("PERMISSION_DENIED", I18n.t("mcp.errors.ai_disabled", study: study.oid))
      end

      handler.call(Call.new(ctx:, args:, study:, tool:, auth:, permissions: perms, client:))
    rescue ActiveRecord::StatementInvalid => e
      error = ToolError.from_db(e)
      report(e, request_id, name) if error.code == "INTERNAL"
      raise error
    rescue ToolError
      raise
    rescue StandardError => e
      report(e, request_id, name)
      raise ToolError.new("INTERNAL")
    end

    # 試験の AI への受け渡し（spec の study.ai.enabled。省略時は true。2026-12-08 の決定、DS-08 16 章 No.4）。今の版（UAT は最新の
    # UAT 版、本番は最新の公開版）の値で決める。false なら、臨床データを AI に返すツール（権限 data.read_ai）をこの試験では使えない
    def ai_enabled?(ctx, study)
      Db::Scope.read(ctx, studies: [ study.id ]) do
        version = DataCapture::Definition.current_version(study.id)
        version.nil? || DataCapture::Definition.for_version(version).study.dig("ai", "enabled") != false
      end
    end

    # 利用者の試験ごとの権限（tools/list と tools/call で同じ要求の中では 1 回だけ引く）
    # MCP で使える試験（AI の下書きの権限のある試験。DS-08 決定 12）だけの権限。ほかの試験は MCP からは見えない
    def permissions(ctx) = Policy.ai_studies(all_permissions(ctx))

    # ロールのあるすべての試験の権限
    def all_permissions(ctx)
      cached = Current.mcp_permissions
      return cached[1] if cached && cached[0] == ctx.actor.id

      perms = Policy.permissions_by_study(ctx)
      Current.mcp_permissions = [ ctx.actor.id, perms ]
      perms
    end

    def context(auth, request_id, client = nil)
      user = User.find_by(id: auth.claims["user_id"]) or raise ToolError.new("UNAUTHENTICATED")
      RequestContext.mcp(actor: user, request_id:, client_ip: Current.client_ip, user_agent: client || Current.user_agent)
    end

    # 絞り込みの要るツール（filter_required。症例一覧など）は、ハンドラの FILTER_KEYS のどれかが要る
    def check_filter!(handler, args)
      keys = handler.const_defined?(:FILTER_KEYS) ? handler::FILTER_KEYS : []
      return if keys.empty? || keys.intersect?(args.keys)

      raise ToolError.new("FILTER_REQUIRED", I18n.t("mcp.errors.filter_required", keys: keys.join(" / ")))
    end

    def validate!(name, args)
      errors = validator(name).validate(args).first(10).map do |e|
        { "path" => e["data_pointer"].presence || "(root)", "message" => e["error"] }
      end
      raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.schema"), { "errors" => errors }) if errors.any?
    end

    def validator(name)
      @validators ||= Policy.tools.values.select(&:definition).to_h { [ _1.name, JSONSchemer.schema(_1.definition["inputSchema"]) ] }
      @validators.fetch(name)
    end

    # 試験 OID から試験を引く。付与のない試験は試験スコープの外で見えないため、ない試験と同じ NOT_FOUND
    def find_study!(ctx, oid, perms)
      study = Db::Scope.read(ctx, studies: :all) { Study.find_by(oid: oid.to_s) }
      # ロールはあるが AI の下書きの権限がない試験は、MCP では使えないと伝える（DS-08 決定 12。ロールのない試験は今までどおり NOT_FOUND）
      if study && !perms.key?(study.id) && all_permissions(ctx).key?(study.id)
        raise ToolError.new("PERMISSION_DENIED", I18n.t("mcp.errors.ai_study_only", study: study.oid))
      end
      raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.study_not_found", study: oid)) if study.nil? || !perms.key?(study.id)

      study
    end

    # クライアントの名前（initialize の clientInfo。ステートレスでは要求ごとに来ないことが多いため User-Agent で補う）
    def client_name(server_context)
      info = server_context.respond_to?(:client_info) ? server_context.client_info : nil
      info = info.to_h.transform_keys(&:to_s) if info.respond_to?(:to_h)
      name = info.is_a?(Hash) && info["name"].present? ? [ info["name"], info["version"] ].compact.join("/") : Current.user_agent
      name.to_s[0, 200].presence
    end

    def failure(request_id, error)
      body = { "request_id" => request_id, "error" => error.to_h }
      MCP::Tool::Response.new([ { type: "text", text: "#{error.code}: #{error.message}" } ], error: true, structured_content: body)
    end

    # 運用ログ（DS-08 10 章）。引数・結果の値は入れない
    def log(request_id, tool, outcome, started)
      ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      Rails.logger.info { "[mcp] #{JSON.generate({ request_id:, tool:, outcome:, ms: })}" }
    end

    # 想定外の失敗（応答は INTERNAL だけ。運用者は request_id で調べる）。DB のエラーは SQLSTATE だけを残す
    def report(error, request_id, tool)
      detail = error.is_a?(ActiveRecord::StatementInvalid) ? { sqlstate: Db::Errors.sqlstate(error) } : { message: error.message.to_s[0, 500] }
      Rails.logger.error { "[mcp] #{JSON.generate({ request_id:, tool:, error: error.class.name, **detail, at: error.backtrace&.first(3) })}" }
    end
  end
end
