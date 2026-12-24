# frozen_string_literal: true

module Mcp
  # ツールの失敗（MCP 設計書 5.1）。isError: true と structuredContent.error（code・message・details）で返す
  class ToolError < StandardError
    CODES = %w[UNAUTHENTICATED SCOPE_REQUIRED PERMISSION_DENIED NOT_AVAILABLE_IN_ENV INVALID_INPUT FILTER_REQUIRED
               NOT_FOUND PLAN_NOT_FOUND PLAN_EXPIRED PLAN_DIGEST_MISMATCH PLAN_OWNER_MISMATCH PLAN_STALE
               PLAN_NOT_APPLICABLE PLAN_ALREADY_APPLIED SOD_VIOLATION RATE_LIMITED INTERNAL].freeze

    attr_reader :code, :details

    def initialize(code, message = nil, details = {})
      code = code.to_s
      raise ArgumentError, "知らないエラーコードです: #{code}" unless CODES.include?(code)

      @code = code
      @details = details
      super(message.presence || I18n.t("mcp.errors.#{code}"))
    end

    # サービスの失敗（Result.failure）から。apply では楽観ロックの衝突は PLAN_STALE、状態の不一致は PLAN_NOT_APPLICABLE
    def self.from_result(result)
      reason = result.details[:reason_code].to_s
      return new(reason) if reason.start_with?("PLAN_") || reason == "NOT_AVAILABLE_IN_ENV"

      case result.code
      when :STALE_OBJECT then new("PLAN_STALE")
      when :STATE_CONFLICT then new("PLAN_NOT_APPLICABLE", result.message)
      when :REASON_REQUIRED then new("INVALID_INPUT", result.message)
      when :INVALID_INPUT then new("INVALID_INPUT", result.message, result.details.except(:reason_code))
      when :NOT_FOUND, :PERMISSION_DENIED, :SOD_VIOLATION, :RATE_LIMITED then new(result.code, result.message)
      else new("INTERNAL")
      end
    end

    # DB の例外から（DS-08 4 章の表。変えられないものは INTERNAL で、内容は返さない）
    def self.from_db(error)
      state = Db::Errors.sqlstate(error)
      message = error.cause.respond_to?(:result) && error.cause.result ? error.cause.result.error_field(PG::Result::PG_DIAG_MESSAGE_PRIMARY).to_s : ""
      prefix = message[/\A([A-Z][A-Z_]+): /, 1].to_s
      return new(prefix) if prefix.start_with?("PLAN_") || prefix == "NOT_AVAILABLE_IN_ENV"

      case state
      when "42501" then new(prefix == "SOD_VIOLATION" ? "SOD_VIOLATION" : "PERMISSION_DENIED")
      when "23514" then new("INVALID_INPUT")
      when "23505" then new("PLAN_STALE")
      when "55000" then new("PLAN_NOT_APPLICABLE")
      when "57014" then new("INTERNAL", I18n.t("mcp.errors.time_limit", seconds: Settings.time_limit))
      else new("INTERNAL")
      end
    end

    def to_h = { "code" => code, "message" => message, "details" => details.as_json }
  end
end
