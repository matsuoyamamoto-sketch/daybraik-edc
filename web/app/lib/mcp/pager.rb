# frozen_string_literal: true

require "base64"
require "digest"

module Mcp
  # 一覧のページング（MCP 設計書 5 章、DS-08 9 章）。cursor は条件のハッシュと位置を入れた不透明な文字列。
  # 条件が違う cursor は INVALID_INPUT（前回の応答の next_cursor をそのまま渡す）。extra は cursor に持たせる値
  # （uat_check_run の試行の ID など。最初のページでは空）
  class Pager
    attr_reader :size, :offset, :extra

    def initialize(args, conditions:, default_size: 50)
      @size = args["page_size"] || default_size
      @key = Digest::SHA256.hexdigest(JSON.generate(conditions))[0, 16]
      @offset, @extra = args["cursor"] ? decode(args["cursor"]) : [ 0, {} ]
    end

    def first_page? = @offset.zero? && @extra.empty?

    # [このページの行, next_cursor]
    def page(rows)
      [ rows[offset, size] || [], next_cursor(rows.size) ]
    end

    # 全体の件数から次のページの cursor（最後のページなら nil）。DB で件数と 1 ページ分を読むとき
    def next_cursor(total, extra = {}) = offset + size < total ? encode(offset + size, extra) : nil

    private

    def encode(position, extra) = Base64.urlsafe_encode64(JSON.generate({ "o" => position, "k" => @key, "x" => extra.presence }.compact), padding: false)

    def decode(cursor)
      data = JSON.parse(Base64.urlsafe_decode64(cursor + ("=" * ((4 - (cursor.size % 4)) % 4))))
      position = Integer(data.fetch("o"))
      raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.cursor_mismatch")) if data["k"] != @key || position.negative?

      [ position, data["x"].is_a?(Hash) ? data["x"] : {} ]
    rescue ArgumentError, JSON::ParserError, KeyError, TypeError
      raise ToolError.new("INVALID_INPUT", I18n.t("mcp.errors.cursor_invalid"))
    end
  end
end
