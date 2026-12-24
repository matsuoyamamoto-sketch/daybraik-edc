# frozen_string_literal: true

require "rails_helper"

# 研究事務局（標準のロール STUDY_OFFICE。2026-12-14 のユーザーの決定。spec ガイド 13.1）: 判断をしない、試験を観察する立場で、
# 進み具合（試験の設定・クエリ・KRI）だけを見る。入力値・監査証跡は見ず、承認・入力・クエリの発行・出力はできない。
# 承認は LEAD_DM（データマネジメント責任者。前の STUDY_LEAD）が受け持ち、承認の判断のために臨床データも見る
RSpec.describe "研究事務局（STUDY_OFFICE）", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:office) { staff!(study, "STUDY_OFFICE") }
  let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  # 出力は種類ごとの権限（15-6。2026-12-16 のユーザーの決定）: クエリの履歴・逸脱の一覧・版の履歴と KRI（15-7）だけを依頼できる
  it "試験・クエリ・CRF と試験設定・施設・プロトコル・KRI・出力（記録の一部）だけを開け、入力値・監査証跡・承認の画面は開けない", urs: %w[URS-USR-003] do
    sign_in(office)
    get study_path(study.id)
    expect(response).to have_http_status(:ok)
    expect(nav_keys).to include("study", "queries", "versions", "sites", "protocols", "kri", "exports")
    expect(nav_keys).not_to include("subjects", "signatures", "sdv", "locks", "release", "requests", "members", "audit",
                                    "rand_mismatches", "rand_unblinded")
    get queries_path(study.id)
    expect(response).to have_http_status(:ok)
    get study_versions_path(study.id)
    expect(response).to have_http_status(:ok)
    get kri_path(study.id)
    expect(response).to have_http_status(:ok)
    get exports_path(study.id)
    expect(inertia.props[:kinds].map { _1[:value] }).to eq(%w[queries deviations release_history kri])
    [ subjects_path(study.id), audit_trails_path(study.id), locks_path(study.id), release_path(study.id) ].each do |path|
      get path
      expect(response).to have_http_status(:forbidden), path
    end
  end

  it "持つのは閲覧の権限だけで、判断（承認・レビュー）・入力・クエリの発行・出力の権限を持たない。承認は LEAD_DM が持つ" do
    ctx = web_ctx(office)
    allowed = ->(perm) { Access::Policy.allowed?(ctx, perm, study:) }
    expect(%w[study.read query.read kri.read].map(&allowed)).to all(be(true))
    expect(%w[data.view data.entry query.raise query.answer spec.review release.approve alert.receive form.unlock_approve
              study.lifecycle_approve export.blinded audit.read rand.unblinded_view].map(&allowed)).to all(be(false))
    lead = staff!(study, "LEAD_DM")
    expect(%w[data.view spec.review release.approve alert.receive form.unlock_approve study.lifecycle_approve]
             .map { Access::Policy.allowed?(web_ctx(lead), _1, study:) }).to all(be(true)) # LEAD_DM は臨床データも見る（2026-12-14）
    expect(read_scope(study) { Role.find_by!(study_id: study.id, code: "STUDY_OFFICE") })
      .to have_attributes(name_ja: "研究事務局", site_scoped: false)
  end
end
