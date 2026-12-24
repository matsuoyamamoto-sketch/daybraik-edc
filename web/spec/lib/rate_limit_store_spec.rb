# frozen_string_literal: true

require "rails_helper"

# 回数の制限を数える場所（DS-02 2 章、DS-08 9 章。OI-B35）: 数は主 DB にあり、どのコンテナから足しても同じ数になる
RSpec.describe RateLimitStore, urs: %w[URS-SEC-004] do
  it "鍵ごとに 1 から数え、要求の中（クエリキャッシュが有効）でも毎回足す" do
    ApplicationRecord.cache do
      expect(Array.new(3) { described_class.increment("a", 1, expires_in: 1.minute) }).to eq([ 1, 2, 3 ])
      expect(described_class.increment("b", 1, expires_in: 1.minute)).to eq(1)
    end
  end

  it "枠が過ぎれば 1 から数え直す" do
    2.times { described_class.increment("a", 1, expires_in: 1.second) }
    sleep 1.1
    expect(described_class.increment("a", 1, expires_in: 1.second)).to eq(1)
  end

  it "アプリは表を直接読めず、鍵は平文で渡さない" do
    readable = ApplicationRecord.lease_connection.select_value("SELECT has_table_privilege('rate_limit_counters', 'SELECT')")
    expect(readable).to be(false)
    sent = []
    callback = ->(*, payload) { sent << payload.values_at(:sql, :type_casted_binds).inspect }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      described_class.increment("rate-limit:sessions:login:secret-typed-by-mistake", 1, expires_in: 1.minute)
    end
    expect(sent.join).to include("rate_limit_hit")
    expect(sent.join).not_to include("secret-typed-by-mistake")
  end

  it "Db::Scope の中では数えない（取り消しで回数が戻るため）" do
    Db::Scope.read(RequestContext.system, studies: []) do
      expect { described_class.increment("a", 1, expires_in: 1.minute) }.to raise_error(Db::Scope::Error)
    end
  end
end
