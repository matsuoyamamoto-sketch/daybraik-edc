# frozen_string_literal: true

module Mcp
  # 利用者ごとの呼び出しの回数（DS-08 9 章。既定 1 分 120 回）。数える場所は画面の流量と同じ（主 DB。RateLimitStore）。
  # 最初の呼び出しから 1 分の枠で数える
  module RateLimiter
    module_function

    def hit!(user_id)
      count = RateLimitStore.increment("mcp:rate:#{user_id}", 1, expires_in: 1.minute)
      raise ToolError.new("RATE_LIMITED") if count > Settings.rate_per_minute

      count
    end
  end
end
