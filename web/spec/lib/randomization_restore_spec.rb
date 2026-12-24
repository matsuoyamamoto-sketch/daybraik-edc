# frozen_string_literal: true

require "rails_helper"

# 失った割付の入れ直し（Randomization::Restore。DS-09 5.8、OI-B26）。管理の接続（edc_migrator）で書くため、このテスト（edc_app の 1 つの
# トランザクション）では DB に書けない。ここではファイルの確かめ・DB との突き合わせ・試すだけと入れるの違いを、接続の代わりのダブルで確かめる。
# DB の関数（同じ計算での確かめ・二人・監査証跡）は DDL のテスト（10_randomization_test.sql の ⑱）が 4 つの方式で確かめる
RSpec.describe Randomization::Restore do
  let(:conn) { instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) }
  let(:calls) { [] }
  let(:rolled_back) { [] }
  let(:rows) do
    (1..3).map do |i|
      { "seq" => i, "allocation_no" => format("R%04d", i), "site_code" => "11", "subject_no" => "11-00#{i}", "stage" => 1, "rand_id" => "R1",
        "design_digest" => "d" * 64, "allocated_on" => "2026-12-01", "stratum" => "*", "levels" => [], "arm" => %w[A B A][i - 1], "u" => i,
        "v" => nil, "list_seq" => nil, "allocated_by" => "pi@example.jp" }
    end
  end
  let(:text) { rows.map { "#{_1.to_json}\n" }.join }
  let(:args) { { oid: "EX-001", text:, performed_by: "admin", confirmed_by: "rand", reason: "復元で失った割付" } }

  def connect(present:, study: [ 5, "active" ])
    allow(conn).to receive(:transaction) do |&block|
      block.call
    rescue ActiveRecord::Rollback
      rolled_back << true
    end
    allow(conn).to receive(:select_value).and_return(7)
    allow(conn).to receive(:select_rows).and_return([ study ].compact)
    allow(conn).to receive(:select_values).with(described_class::ROWS_SQL, "Randomization", [ 5 ]).and_return(present.map(&:to_json))
    allow(conn).to receive(:select_one).with(described_class::RESTORE_SQL, "Randomization", anything) do |_sql, _name, binds|
      calls << binds
      r = JSON.parse(binds[1])
      { "out_seq" => r["seq"], "out_allocation_no" => r["allocation_no"], "out_subject_id" => 100 + r["seq"] }
    end
  end

  it "SHA-256 がなければ試すだけで取り消し、あれば失った割付だけを割付順に入れる", urs: %w[URS-RND-006 URS-AVL-003] do
    connect(present: rows.take(1))
    tried = described_class.run(conn, **args)
    expect(tried).to include(study_id: 5, applied: false, existing: 1, sha256: Digest::SHA256.hexdigest(text))
    expect(tried[:rows].map { _1[:seq] }).to eq([ 2, 3 ])
    expect(tried[:rows].flat_map(&:keys)).not_to include(:arm)
    expect(rolled_back).to eq([ true ])

    done = described_class.run(conn, **args, sha256: tried[:sha256])
    expect(done).to include(applied: true)
    expect(rolled_back.size).to eq(1) # 入れるときは取り消さない
    expect(calls.last).to match([ 5, rows[2].to_json, "admin", "rand", "復元で失った割付", tried[:sha256] ])
  end

  it "試したファイルと違う・戻した後の割付がある・ファイルより多い・抜けや形の誤りでは、1 件も入れない", urs: %w[URS-RND-006] do
    connect(present: rows.take(1))
    expect { described_class.run(conn, **args, sha256: "0" * 64) }.to raise_error(described_class::Refused, /SHA-256/)
    connect(present: [ rows[0], rows[1].merge("subject_no" => "11-009", "arm" => "A") ])
    expect { described_class.run(conn, **args) }.to raise_error(described_class::Refused, /割付順 2（R0002）/)
    connect(present: rows + [ rows[2].merge("seq" => 4) ])
    expect { described_class.run(conn, **args) }.to raise_error(described_class::Refused, /割付順 4/)
    connect(present: [])
    expect { described_class.run(conn, **args, text: rows.drop(1).map { "#{_1.to_json}\n" }.join) }.to raise_error(described_class::Refused, /抜けなく/)
    expect { described_class.run(conn, **args, text: "x") }.to raise_error(described_class::Refused, /JSON Lines/)
    expect { described_class.run(conn, **args, text: "") }.to raise_error(described_class::Refused, /ありません/)
    connect(present: [], study: nil)
    expect { described_class.run(conn, **args) }.to raise_error(described_class::Refused, /試験 EX-001 がありません/)
    expect(calls).to eq([])
  end
end
