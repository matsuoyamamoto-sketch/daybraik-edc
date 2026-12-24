# frozen_string_literal: true

require "rails_helper"

# 施設に限った付与の人（PI・分担医師・CRC）の「CRF・試験設定」（DS-03 11 章。2026-12-14 のユーザーの決定「CRF・試験設定は施設権限の人は
# 見れなくていい」「CRF 見本だけ見せる」「概要は見れてよい」）: 今使っている版の概要と CRF 見本（blank）だけ。版の一覧・詳細・書き出し・
# CRF 仕様書・aCRF・プレビュー・チェックの実行状況は開けない（割付の方式と因子・SDV の対象を施設に見せない）
RSpec.describe "施設に限った付与の人の CRF・試験設定", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:monitor) { staff!(study, "MONITOR") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def versions_link = inertia.props[:nav].flat_map { _1[:links] }.find { _1[:key] == "versions" }

  it "サイドバーと試験の画面は概要の画面を指し、概要の画面は今の版の概要と CRF 見本だけを渡す", urs: %w[URS-USR-003 URS-CRF-011] do
    sign_in(crc)
    get study_path(study.id)
    expect(versions_link).to include(href: study_crf_overview_path(study.id))
    expect(inertia.props[:links].find { _1["key"] == "versions" }).to include("url" => study_crf_overview_path(study.id))
    expect(inertia.props[:latest_draft]).to eq("label" => "r1", "url" => nil) # 版の名前だけ（詳細は開けない）

    get study_crf_overview_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("StudyVersions/Overview")
    expect(inertia.props[:version]).to include("label" => "u1")
    viewer = inertia.props[:viewer]
    expect(viewer.keys.map(&:to_s)).to contain_exactly("study", "events", "forms")
    expect(viewer["forms"].map(&:keys).flatten.uniq.map(&:to_s)).to contain_exactly("oid", "name", "retired") # 項目・SDV の印は渡さない
    expect(viewer["events"].map { _1["oid"] }).to include("SCR", "EOS")
    expect(inertia.props[:crf_forms].keys.map(&:to_s)).to eq(%w[blank])
    expect(inertia.props[:urls]).to include("crf_sample" => crf_sample_study_version_path(study.id, "u1"))

    get crf_sample_study_version_path(study.id, "u1", kind: "blank", lang: "ja", out: "html")
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("StudyVersions/CrfSample")
  end

  it "版の一覧・詳細・書き出し・CRF 仕様書・aCRF・ほかの版の見本・プレビュー・チェックの実行状況は 403", urs: "URS-USR-003" do
    sign_in(crc)
    [ study_versions_path(study.id), study_version_path(study.id, "u1"), export_study_version_path(study.id, "u1"),
      crf_spec_study_version_path(study.id, "u1"),
      crf_sample_study_version_path(study.id, "u1", kind: "cdash", lang: "ja", out: "html"),
      crf_sample_study_version_path(study.id, "r1", kind: "blank", lang: "ja", out: "html"),
      form_preview_path(study.id, "u1", "VS"), study_check_runs_path(study.id) ].each do |path|
      get path
      expect(response).to have_http_status(:forbidden), path
    end
  end

  it "施設に限らない付与の人（モニター）は今までどおり版の一覧と詳細を開き、概要の画面は一覧へ移す", urs: "URS-USR-003" do
    sign_in(monitor)
    get study_versions_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(versions_link).to include(href: study_versions_path(study.id))
    get study_version_path(study.id, "u1")
    expect(response).to have_http_status(:ok)
    expect(inertia.component).to eq("StudyVersions/Show")
    get crf_sample_study_version_path(study.id, "r1", kind: "cdash", lang: "ja", out: "html")
    expect(response).to have_http_status(:ok)
    get study_crf_overview_path(study.id)
    expect(response).to redirect_to(study_versions_path(study.id))
  end
end
