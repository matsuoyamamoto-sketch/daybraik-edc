# frozen_string_literal: true

require "rails_helper"

# 割付のシミュレーション（DS-09 11 章、URS-RND-011。段階 22。2026-12-21 のユーザーの選択「別の速い計算＋毎回突き合わせ」「EDC の画面から」
# 「2 つの当て方」「表と図」）: 割付責任者が割付（非盲検）の「シミュレーション」タブで版と想定を入れて依頼し、ジョブが R（r_simulate.R）で
# 割付をくり返して妥当性レポートを作る。1 回目のくり返しの割付はレビュー済みの r_verify.R 0.2 が再計算して突き合わせる。
# 見本の spec の割付は最小化法（範囲、p_best 0.8。因子は ECOG・性別・年齢）
RSpec.describe "割付のシミュレーション", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }
  let(:version_id) { read_scope(study) { DataCapture::Definition.current_version(study.id).id } }
  let(:percents) { { "ECOG.ECOG101" => { "0" => "60", "1" => "40" }, "DM.SEX" => { "M" => "50", "F" => "50" }, "DM.AGE" => { "<65" => "62.5", ">=65" => "37.5" } } }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def assumptions(**over) = { subjects: "40", sites: "3", reps: "100", seed: "20261221", percents: }.merge(over)
  def simulate!(**over) = post(randomization_simulations_path(study.id), params: { version_id:, assumptions: assumptions(**over) })
  def sim_rows = read_scope(study) { ApplicationRecord.lease_connection.select_all("SELECT * FROM rand_simulations WHERE study_id = $1 ORDER BY id", "spec", [ study.id ]).to_a }
  def request!
    result = Randomization::Simulate.request(web_ctx(rand_mgr), study_id: study.id, rand_id: "R1", version_id:, assumptions:)
    expect(result).to be_success
    result.value
  end

  def sim_jobs = enqueued_jobs.select { _1["job_class"] == "Randomization::SimulateJob" }.map { _1["arguments"] }

  it "割付責任者が版と想定を入れて依頼し、ジョブが R で報告を作る。1 回目の割付はレビュー済みの R と一致し、報告は CSP つきで開く",
     urs: %w[URS-RND-011] do
    sign_in(rand_mgr)
    get randomization_simulations_path(study.id)
    expect(inertia.component).to eq("Randomization/Simulations")
    expect(inertia.props[:tabs][:items].map { _1[:key] }).to eq(%w[allocations lists verifications simulations exports])
    expect(inertia.props[:versions].map { _1[:label] }).to eq(%w[u1 r1]) # 割付のある版（下書きも。新しい順）
    version = inertia.props[:versions].first.deep_symbolize_keys
    expect(version).to include(id: version_id, label: "u1", list: false)
    expect(version[:factors].map { _1.slice(:item, :site) }).to eq([ { item: "ECOG.ECOG101", site: false }, { item: "DM.SEX", site: false },
                                                                     { item: "DM.AGE", site: false } ])
    expect(version[:factors][1][:levels].map { _1[:code] }).to eq(%w[M F]) # levels のない因子は選択肢のコード
    expect(inertia.props).to include(current_version_id: version_id, simulations: [], poll: false)
    expect(inertia.props[:defaults]).to include(subjects: 100, sites: 10, reps: 10_000, seed: be_between(1, 2_147_483_647))
    views = access_logs(study_id: study.id).count { _1.event == "unblinded_view" }
    expect(views).to eq(0) # 実際の割付・群を読まないため、アクセスログは残さない

    simulate!
    expect(response).to redirect_to(randomization_simulations_path(study.id))
    row = sim_rows.sole
    expect(row).to include("rand_id" => "R1", "status" => "queued", "requested_by" => rand_mgr.id, "study_version_id" => version_id)
    expect(JSON.parse(row["assumptions"])).to eq(
      "subjects" => 40, "sites" => 3, "reps" => 100, "seed" => 20_261_221,
      "factors" => [ { "item" => "ECOG.ECOG101", "levels" => %w[0 1], "percents" => [ 60, 40 ] },
                     { "item" => "DM.SEX", "levels" => %w[M F], "percents" => [ 50, 50 ] },
                     { "item" => "DM.AGE", "levels" => [ "<65", ">=65" ], "percents" => [ 62.5, 37.5 ] } ]
    )
    expect(audit_events(study.id).select { _1.action == "rand.simulation_request" }.map(&:target_id)).to eq([ row["id"] ])
    expect(sim_jobs).to eq([ [ study.id, row["id"] ] ])
    get randomization_simulations_path(study.id)
    expect(inertia.props).to include(poll: true)
    expect(inertia.props[:simulations].sole).to include(status: "queued", subjects: 40, sites: 3, reps: 100, seed: 20_261_221, version: "u1")

    perform_enqueued_jobs
    row = sim_rows.sole
    expect(row).to include("status" => "done", "rule_check" => "match", "error" => nil)
    expect(audit_events(study.id).select { _1.action == "rand.simulation_finish" }.map { _1.new_value["rule_check"] }).to eq([ "match" ])
    get randomization_simulations_path(study.id)
    sim = inertia.props[:simulations].sole
    expect(sim).to include(status: "done", rule_check: "match", report: true, report_url: randomization_simulation_path(study.id, row["id"]))

    get sim[:report_url]
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/html")
    expect(response.headers["Content-Security-Policy"]).to include("default-src 'none'", "frame-ancestors 'none'")
    expect(response.headers["Content-Security-Policy"]).not_to include("script-src")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    expect(response.headers["Cache-Control"]).to include("no-store")
    html = response.body.force_encoding(Encoding::UTF_8)
    expect(Digest::SHA256.hexdigest(html.b)).to eq(row["report_sha256"])
    expect(html).to include(study.oid, "u1", "最小化法", "40", "100", "20261221", "62.5", "XY-123 群", "プラセボ群", "<svg")
    expect(html).to include("群間のバランス", "予測可能性", "収束戦略", "規則の確かめ", "割付 40 件", "一致（違い 0）", "レビュー済みの 0.2")
    expect(html).not_to include("<script")
    expect(access_logs(study_id: study.id).count { _1.event == "unblinded_view" }).to eq(views)
  end

  it "rand.unblinded_view のない人は画面も報告も開けず、依頼もできない", urs: %w[URS-RND-011] do
    sign_in(rand_mgr)
    simulate!
    id = sim_rows.sole["id"]
    perform_enqueued_jobs

    sign_in(dm)
    get randomization_simulations_path(study.id)
    expect(response).to have_http_status(:forbidden)
    get randomization_simulation_path(study.id, id)
    expect(response).to have_http_status(:forbidden)
    simulate!
    expect(response).to have_http_status(:forbidden)
    expect(sim_rows.size).to eq(1)
    expect { Randomization::Simulate.report(web_ctx(dm), study_id: study.id, id:) }.to raise_error(ServiceError)
  end

  it "想定の誤り（割合の合計・範囲・症例数 × 回数・版）は分かる文で断り、記録も監査証跡も残さない", urs: %w[URS-RND-011] do
    sign_in(rand_mgr)
    cases = {
      { percents: percents.merge("DM.SEX" => { "M" => "50", "F" => "40" }) } => "「性別」の割合の合計を 100 にしてください",
      { percents: percents.merge("DM.AGE" => { "<65" => "33.33", ">=65" => "66.67" }) } => "「年齢（同意取得時）」の割合は 0〜100（小数第 1 位まで）",
      { reps: "99" } => "くり返しの回数は 100〜20,000 の整数",
      { subjects: "2000", reps: "5001" } => "症例数 × くり返しの回数は 10,000,000 以下",
      { seed: "0" } => "シード値は 1〜2,147,483,647 の整数"
    }
    cases.each do |over, message|
      simulate!(**over)
      expect(flash[:alert]).to include(message), over.inspect
    end
    post randomization_simulations_path(study.id), params: { version_id: 999_999, assumptions: assumptions }
    expect(flash[:alert]).to eq(I18n.t("randomization.simulations.errors.version"))
    expect(sim_rows).to eq([])
    expect(audit_events(study.id).select { _1.action.start_with?("rand.simulation") }).to eq([])
    expect(sim_jobs).to eq([])
  end

  it "設計の小数（p_best）を設計と違えて R に渡すと、レビュー済みの R の再計算が一致しない（突き合わせが規則の違いを見つける）",
     urs: %w[URS-RND-011] do
    id = request!
    original = Randomization::Simulate.method(:params)
    allow(Randomization::Simulate).to receive(:params) do |input|
      original.call(input).tap { _1[:decimals][:p_best] = "0.7" } # 設計（spec）は 0.8
    end
    Randomization::Simulate.run(study.id, id)
    row = sim_rows.sole
    expect(row).to include("status" => "done", "rule_check" => "mismatch")
    html = read_scope(study) { FileStore.read(row["report_ref"]) }.force_encoding(Encoding::UTF_8)
    expect(html).to include("不一致", "p_best", "0.7")
  end

  it "R が報告を作れなければ失敗として残し、R の NG の行を記録する", urs: %w[URS-RND-011] do
    id = request!
    original = Randomization::Simulate.method(:params)
    allow(Randomization::Simulate).to receive(:params) { |input| original.call(input).merge(format: "edc-rand-sim/9") }
    Randomization::Simulate.run(study.id, id)
    row = sim_rows.sole
    expect(row).to include("status" => "failed", "rule_check" => nil, "report_ref" => nil)
    expect(row["error"]).to start_with("NG  [R]").and include("edc-rand-sim/9")
    expect(audit_events(study.id).select { _1.action == "rand.simulation_finish" }.map { _1.new_value["status"] }).to eq([ "failed" ])
  end
end
