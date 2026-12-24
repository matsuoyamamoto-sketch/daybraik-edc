# frozen_string_literal: true

module Mcp
  # config/mcp.yml と、環境の URL・環境名（DS-08 2 章、5 章、DS-02 11.1）
  module Settings
    LOCAL_BASE_URLS = { "development" => "http://localhost:3000", "test" => "https://www.example.com" }.freeze

    module_function

    def all = @all ||= Rails.application.config_for(:mcp).freeze
    def oauth = all.fetch(:oauth)

    # dev / uat / production（DB の edc_environment と同じ値。20261205000001_set_edc_environment.rb）
    def env
      @env ||= ENV.fetch("EDC_ENVIRONMENT") do
        Rails.env.local? ? "dev" : raise(KeyError, "EDC_ENVIRONMENT を設定してください（uat / production）")
      end
    end

    # ツールの公開と plan の効果の列（policy.json の envs）。dev は uat と同じ（08_mcp.sql の edc_mcp_effect）
    def policy_env = env == "production" ? "production" : "uat"

    def base_url
      @base_url ||= ENV.fetch("EDC_BASE_URL") do
        LOCAL_BASE_URLS.fetch(Rails.env) { raise KeyError, "EDC_BASE_URL を設定してください（https://…）" }
      end.delete_suffix("/")
    end

    def issuer = base_url
    def resource = "#{base_url}/mcp"
    def host = URI(base_url).then { |u| u.default_port == u.port ? u.host : "#{u.host}:#{u.port}" }

    def tools_file = Rails.root.join(all.fetch(:tools_files).fetch(policy_env.to_sym))
    def policy_file = Rails.root.join(all.fetch(:policy_file))
    def rate_per_minute = all.fetch(:rate_per_minute)
    def max_request_bytes = all.fetch(:max_request_bytes)
    def time_limit = all.fetch(:time_limit_seconds)
    def plan_changes_max = all.fetch(:plan_changes_max)

    def access_token_expires_in = oauth.fetch(:access_token_minutes).minutes
    def grant_lifetime = oauth.fetch(:grant_days).days
    def grant_idle = oauth.fetch(:idle_hours).hours
    def return_for = oauth.fetch(:return_minutes).minutes
    def last_used_interval = oauth.fetch(:last_used_interval_minutes).minutes
    def return_cookie = oauth.fetch(:return_cookie)
    def claude_code = oauth.fetch(:claude_code)

    # この環境を Claude Code に登録するときの名前と、登録のコマンド（環境ごとに別の名前で登録し、認可を分ける。2026-12-13。
    # 登録は作業フォルダごと（local）。フォルダを環境ごとに分ければ、ほかの環境の MCP は候補に出ない。2026-12-23）
    def claude_code_server_name = claude_code.fetch(:server_names).fetch(env.to_sym)

    def claude_code_add_command
      "claude mcp add --transport http --scope local --client-id #{claude_code.fetch(:uid)} " \
        "#{claude_code_server_name} #{resource}"
    end

    # 起動用プログラム（tools/claude_launcher）の準備のコマンド。準備した PC では、「Claude Code を開く」がこの環境の MCP だけをつなぐ（2026-12-23）
    def claude_code_setup_command
      "powershell -ExecutionPolicy Bypass -File .\\install.ps1 -Name #{claude_code_server_name} -Url #{resource}"
    end

    # 環境の表示名（同意の画面・whoami。UAT と本番を取り違えない）
    def env_label = Identity::Settings.env_label
  end
end
