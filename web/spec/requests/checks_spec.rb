# frozen_string_literal: true

require "rails_helper"

# エディットチェックの画面（DS-06 9 章）: フォーム入力の警告と入力完了でのクエリ、チェックの実行状況（一覧・手動の実行・集計）、
# UAT 展開の直後の全例バッチ（7 章）
RSpec.describe "エディットチェックの画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm_staff) { staff!(study, "DM") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def vs(values) = { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }

  it "保存後の fail の判定を項目の警告として返し、入力完了でクエリにしたことを知らせる", urs: %w[URS-EC-003 URS-EC-004] do
    subject = register!(web_ctx(crc), study, site)
    scr = open_event!(web_ctx(crc), study, subject, "SCR")
    sign_in(crc)
    path = form_entry_path(study.id, subject.id, scr.id, "VS")
    post path, params: { lock_version: nil, rows: vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("230")) }
    follow_redirect!
    expect(inertia.props[:checks][:warnings]).to eq([ { "key" => "VS_MAIN.1.SYSBP", "check" => "EC.VS.001",
                                                        "message" => "収縮期血圧が想定範囲（80-200 mmHg）外です。ご確認ください。", "query" => nil } ])

    post path, params: { lock_version: inertia.props[:form_instance][:lock_version], complete: true }
    expect(flash[:notice]).to include(I18n.t("data_capture.queries_issued", n: 1, locale: :ja))
    follow_redirect!
    expect(inertia.props[:checks][:warnings].map { _1["query"] }).to eq(%w[open])
  end

  it "実行状況は施設を限らない study.read で見られ、check.run で手動の実行を依頼する", urs: %w[URS-EC-003] do
    sign_in(crc)
    get study_check_runs_path(study.id)
    expect(response).to have_http_status(:forbidden) # 施設を限った付与

    sign_in(dm_staff)
    get study_path(study.id)
    expect(inertia.props[:links].map { _1["url"] }).to include(study_check_runs_path(study.id))
    get study_check_runs_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("CheckRuns/Index")
    expect(inertia.props[:request][:checks].map { _1["label"] }).to include("EC.VS.001（VS.SYSBP）")
    expect(inertia.props[:summary]).to eq([]) # query.read があれば集計を出す（まだ判定がない）

    post study_check_runs_path(study.id), params: { sites: "11", checks: %w[EC.VS.001], subjects: "" }
    expect(response).to redirect_to(study_check_runs_path(study.id))
    follow_redirect!
    run = inertia.props[:runs].first
    expect(run).to include("kind" => I18n.t("checks.runs.kinds.manual", locale: :ja), "status_code" => "queued")
    expect(run["scope"]).to include("EC.VS.001", "11")

    post study_check_runs_path(study.id), params: { sites: "", subjects: "" }
    expect(response).to redirect_to(study_check_runs_path(study.id)) # 失敗は元の画面へ
    expect(flash[:alert]).to eq(I18n.t("checks.errors.running", locale: :ja))
  end

  it "UAT の試行を画面から流せる（uat.test だけ。テスト症例だけを評価し、公開の申請の前提条件を満たす）", urs: %w[URS-EC-005] do
    sign_in(crc)
    post study_check_trial_path(study.id)
    expect(response).to have_http_status(:forbidden)

    register!(web_ctx(crc), study, site) # テスト症例でない症例は評価しない
    sign_in(dm_staff)
    get study_check_runs_path(study.id)
    expect(inertia.props[:trial]).to eq({ "url" => study_check_trial_path(study.id), "subjects" => 0 })
    post study_check_trial_path(study.id)
    expect(flash[:notice]).to include("評価 0 件・期待との不一致 0 件")
    follow_redirect!
    expect(inertia.props[:runs].first).to include("kind" => "UAT の試行", "status_code" => "done", "requester" => "#{dm_staff.login}（画面）")

    allow(Mcp::Settings).to receive(:env).and_return("production")
    get study_check_runs_path(study.id)
    expect(inertia.props[:trial]).to be_nil
    post study_check_trial_path(study.id)
    expect(response).to have_http_status(:not_found)
  end

  it "判定が変わり得る変更の UAT 展開の直後に全例バッチを依頼する（表示だけの変更では依頼しない）", urs: %w[URS-EC-003] do
    deploy = lambda do |&mutate|
      yaml = mutate_yaml(read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").order(:seq).last.spec_yaml }, &mutate)
      base = read_scope(study) { StudyVersion.latest_draft(study.id).seq }
      deploy_uat!(dm, study, apply_spec!(web_ctx(dm), study, yaml, base:, reason: "UAT で見つけた点を直す"))
    end
    expect { deploy.call { |spec| spec["events"].find { _1["oid"] == "SCR" }["name"]["ja"] = "スクリーニング期" } }
      .not_to have_enqueued_job(Checks::RequestJob)
    expect { deploy.call { |spec| spec["edit_checks"].find { _1["oid"] == "EC.VS.001" }["assert"] = "VS.SYSBP >= 90 and VS.SYSBP <= 200" } }
      .to have_enqueued_job(Checks::RequestJob).with(study.id, "publish_recheck")
  end
end
