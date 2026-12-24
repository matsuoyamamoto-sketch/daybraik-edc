# frozen_string_literal: true

require "rails_helper"
require "tmpdir"

# 割付のシミュレーションの R（lib/r_verify/r_simulate.R。DS-09 11 章）を DB なしで直接動かす: 3 つの方式のくり返しの割付を、レビュー済みの
# r_verify.R 0.2 がすべて再計算して一致すること、答えの分かる場合（置換ブロック法の予測可能性・群の差）、シード値で同じ結果になること
RSpec.describe "割付のシミュレーションの R（r_simulate.R）" do
  def arms2 = [ { "code" => "A", "ratio" => 1 }, { "code" => "B", "ratio" => 1 } ]

  def params(design, factors:, decimals:, subjects: 40, sites: 3, reps: 30, seed: 20_261_221, check_reps: 1)
    { format: "edc-rand-sim/1", study: { id: 1, oid: "SIM-TEST", name: "テスト" }, version: { id: 1, label: "u1" }, rand: { id: "R1", label: nil },
      design_digest: "d" * 64, design_text: JSON.generate(design), decimals:,
      names: { arms: design["arms"].to_h { [ _1["code"], _1["code"] ] }, factors: factors.map { { label: _1["item"], levels: {} } } },
      assumptions: { subjects:, sites:, reps:, seed:, factors: },
      run: { id: 1, by: "test", at: "2026-12-21T00:00:00Z", script_sha256: "x", check_reps: },
      verify: { script: Randomization::Verify::SCRIPT.to_s, sha256: "y", reviewed: true, version: "0.2" } }
  end

  # => [終了コード, 出力, result.json]
  def simulate(params)
    Dir.mktmpdir("r-sim-spec-") do |dir|
      File.write(File.join(dir, "params.json"), JSON.generate(params))
      output, status = Randomization::Verify.run_process([ Randomization::Verify.rscript, Randomization::Simulate::SCRIPT.to_s,
                                                           File.join(dir, "params.json"), dir ], timeout: 300)
      result = File.exist?(File.join(dir, "result.json")) ? JSON.parse(File.read(File.join(dir, "result.json"))) : nil
      [ status, output, result ]
    end
  end

  def permuted(sizes, **) = params({ "method" => "permuted_block", "arms" => arms2, "block_sizes" => sizes }, factors: [],
                                   decimals: { p_best: nil, weights: [] }, **)

  it "3 つの方式（最小化法の 3 つの不均衡の指標・置換ブロック法・層別ブロック法）で、すべてのくり返しの割付がレビュー済みの R と一致する",
     urs: %w[URS-RND-011] do
    mz_range = { "method" => "minimization", "arms" => arms2,
                 "factors" => [ { "item" => "ECOG.ECOG101", "weight" => 1, "levels" => [ { "code" => "0" }, { "code" => "1-2" } ] },
                                { "item" => "DM.SEX", "weight" => 1 } ],
                 "minimization" => { "imbalance" => "range", "p_best" => 0.8 } }
    arms3 = [ { "code" => "A", "ratio" => 2 }, { "code" => "B", "ratio" => 1 }, { "code" => "C", "ratio" => 1 } ]
    mz_var = { "method" => "minimization", "arms" => arms3, "factors" => [ { "item" => "DM.SEX", "weight" => 1.5 }, { "item" => "ECOG.ECOG101", "weight" => 1 } ],
               "minimization" => { "imbalance" => "variance", "p_best" => 0.75 } }
    mz_site = { "method" => "minimization", "arms" => arms3, "factors" => [ { "item" => "SYS.SITE" }, { "item" => "DM.SEX" } ],
                "minimization" => { "imbalance" => "marginal_sum", "p_best" => 1 } }
    sb = { "method" => "stratified_block", "arms" => [ { "code" => "A", "ratio" => 2 }, { "code" => "B", "ratio" => 1 } ], "block_sizes" => [ 3, 6 ],
           "factors" => [ { "item" => "DM.SEX" }, { "item" => "SYS.SITE", "levels" => [ { "code" => "E" }, { "code" => "W" } ] } ] }
    sex = { "item" => "DM.SEX", "levels" => %w[M F], "percents" => [ 40, 60 ] }
    cases = {
      "最小化法・範囲" => params(mz_range, factors: [ { "item" => "ECOG.ECOG101", "levels" => %w[0 1-2], "percents" => [ 70, 30 ] }, sex ],
                                     decimals: { p_best: "0.8", weights: %w[1 1] }),
      "最小化法・分散・3 群・重み" => params(mz_var, factors: [ sex, { "item" => "ECOG.ECOG101", "levels" => %w[0 1 2], "percents" => [ 50, 30, 20 ] } ],
                                             decimals: { p_best: "0.75", weights: %w[1.5 1] }),
      "最小化法・差の和・施設" => params(mz_site, factors: [ { "item" => "SYS.SITE", "levels" => nil, "percents" => nil }, sex ],
                                         decimals: { p_best: "1", weights: %w[1 1] }, sites: 4),
      "置換ブロック法・可変のブロック" => permuted([ 2, 4, 6 ]),
      "層別ブロック法・施設のまとまり" => params(sb, factors: [ sex, { "item" => "SYS.SITE", "levels" => %w[E W], "percents" => [ 30, 70 ] } ],
                                                 decimals: { p_best: nil, weights: %w[1 1] }, sites: 6)
    }
    cases.each do |name, p|
      status, output, result = simulate(p.deep_merge(run: { check_reps: 30 }))
      expect(status).to eq(0), "#{name}: #{output}"
      expect(result["check"]).to eq("result" => "match", "status" => 0, "allocations" => 30 * 40), "#{name}: #{output}"
      expect(result["self_test"]).to be > 0
      expect(result["arms"].sum { _1["mean"] }).to eq(40)
    end
  end

  it "答えの分かる場合: ブロックの大きさ 2 は当てた割合 75%、4 は 17/24。症例数がブロックの倍数なら全体の群の差は 0", urs: %w[URS-RND-011] do
    _, output, two = simulate(permuted([ 2 ], subjects: 100, sites: 1, reps: 2000))
    expect(two).to be_present, output
    expect(two["predictability"]["convergence"]).to be_within(0.01).of(0.75)
    expect(two["predictability"]["rule"]).to be_within(0.01).of(0.75)
    expect(two["predictability"]["chance"]).to eq(0.5)
    expect(two["overall"]["max"]).to eq(0)

    _, _, four = simulate(permuted([ 4 ], subjects: 100, sites: 1, reps: 2000))
    expect(four["predictability"]["convergence"]).to be_within(0.01).of(17.0 / 24)
    expect(four["overall"]["max"]).to eq(0)

    # 層別ブロック法（大きさ 4）: 層の中の差は 2 を超えない
    sb = { "method" => "stratified_block", "arms" => arms2, "block_sizes" => [ 4 ], "factors" => [ { "item" => "DM.SEX" }, { "item" => "SYS.SITE" } ] }
    _, output, strat = simulate(params(sb, factors: [ { "item" => "DM.SEX", "levels" => %w[M F], "percents" => [ 50, 50 ] },
                                                      { "item" => "SYS.SITE", "levels" => nil, "percents" => nil } ],
                                           decimals: { p_best: nil, weights: %w[1 1] }, subjects: 100, sites: 5, reps: 500))
    expect(strat).to be_present, output
    expect(strat["strata_max"]["max"]).to be <= 2
    expect(strat["overall"]["max"]).to be <= 20 # 層の数（2 × 5）× 層の中の差の最大 2
  end

  it "同じシード値なら同じ結果、違うシード値なら違う結果になる", urs: %w[URS-RND-011] do
    run = ->(seed) { simulate(permuted([ 2, 4 ], subjects: 30, reps: 200, seed:))[2].except("elapsed_sec") }
    expect(run.call(7)).to eq(run.call(7))
    expect(run.call(7)).not_to eq(run.call(8))
  end
end
