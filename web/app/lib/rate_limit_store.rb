# frozen_string_literal: true

require "digest"

# 回数の制限を数える場所（DS-02 2 章、DS-08 9 章。OI-B35）: 主 DB の rate_limit_counters。すべてのコンテナで合わせて数える。
# Rails の rate_limit の store: と Mcp::RateLimiter が使う（ActiveSupport::Cache と同じ形の increment だけを持つ）。
# 鍵は SHA-256 にして渡す（IP や、ログイン ID の欄に打たれた文字を DB に平文で残さない）。
# 要求の処理のトランザクション（Db::Scope）の外で呼ぶ: 中で数えると、取り消しで回数も戻り、同じ鍵の要求がコミットまで待たされる
module RateLimitStore
  SQL = "SELECT rate_limit_hit(decode($1, 'hex'), $2)"

  module_function

  def increment(key, amount = 1, expires_in:)
    raise ArgumentError, "1 回ずつ数えます" unless amount == 1
    raise Db::Scope::Error, "回数の制限は Db::Scope の外で数えます" if Db::Scope.active?

    # 同じ文・同じ値でも毎回実行する（画面の要求ではクエリキャッシュが有効）
    ApplicationRecord.uncached do
      ApplicationRecord.lease_connection.select_value(SQL, "RateLimitStore", [ Digest::SHA256.hexdigest(key.to_s), expires_in.to_i ]).to_i
    end
  end
end
