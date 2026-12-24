# frozen_string_literal: true

require "rails_helper"

# 出力・アーカイブのワーカーが、大きな問い合わせの行を少しずつ読む部品（DS-12 5 章・DS-13 7.1）
RSpec.describe Db::Cursor do
  let(:conn) { ApplicationRecord.lease_connection }
  let(:sql) { "SELECT n, n::text AS t, '{\"a\": 1}'::jsonb AS j, now() AS at, n % 2 = 0 AS even, n / 2.0 AS half FROM generate_series(1, $1) n ORDER BY n" }

  def in_scope(&) = Db::Scope.read(RequestContext.system, studies: [], &)
  def open_cursors = conn.select_value("SELECT count(*) FROM pg_cursors WHERE name LIKE 'edc\\_cursor\\_%'").to_i

  it "行の数が 1 回に読む数の倍数でもそうでなくても、select_all と同じ行を同じ順に返し、読み終わったら閉じる" do
    in_scope do
      [ 0, 1, 3, 4, 6, 7 ].each do |n|
        expect(described_class.new(conn, sql, "spec", [ n ], batch: 3).to_a).to eq(conn.select_all(sql, "spec", [ n ]).to_a)
      end
      expect(open_cursors).to eq(0)
    end
  end

  it "クエリキャッシュが有効でも、続きの行を読む" do
    in_scope do
      conn.cache { expect(described_class.new(conn, sql, "spec", [ 7 ], batch: 2).map { _1["n"] }).to eq((1..7).to_a) }
    end
  end

  it "途中でやめると残りを読まずに閉じ、行のブロックの中でほかの問い合わせ・ほかのカーソルも使える" do
    in_scope do
      fetches = 0
      allow(conn).to receive(:select_all).and_wrap_original { |m, *args, **kw| fetches += 1 if args[0].start_with?("FETCH"); m.call(*args, **kw) }
      expect(described_class.new(conn, sql, "spec", [ 100 ], batch: 2).first(3).size).to eq(3)
      expect(fetches).to eq(2)
      inner = described_class.new(conn, sql, "spec", [ 3 ], batch: 2)
      expect(described_class.new(conn, sql, "spec", [ 3 ], batch: 2).map { |r| inner.sum { _1["n"] } * r["n"] }).to eq([ 6, 12, 18 ])
      expect(open_cursors).to eq(0)
    end
  end

  it "読んでいる途中の DB の誤りを、そのまま上げる（カーソルを閉じる失敗で隠さない）" do
    expect { in_scope { described_class.new(conn, "SELECT 1 / (3 - n) AS x FROM generate_series(1, 5) n", "spec", batch: 1).to_a } }
      .to raise_error(ActiveRecord::StatementInvalid, /division by zero/)
  end
end
