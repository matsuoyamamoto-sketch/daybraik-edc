# frozen_string_literal: true

require "rails_helper"

# サイドバーの区切りと試験の欄（段階 24-2。2026-12-21 のユーザーの選択「5 つの見出しで区切る」「利用者のメニューにまとめる」）:
# 試験の画面は 5 つの見出し（試験とデータ・確認と承認・割付・準備と運用・出力と監査）の下に前と同じ順で並べ、項目のない見出しは出さない。
# 一番上に試験 ID・試験名・状態。アカウントと MCP の接続はサイドバーではなくヘッダーの利用者のメニュー
RSpec.describe "サイドバーの区切りと試験の欄", type: :request do
  let!(:study) { create_study! }
  let(:user) { builder!(study, permissions: %w[study.read data.view query.read form.lock user.manage audit.read], code: "NAV") }

  before do
    https!
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def sections = inertia.props[:nav].map { [ _1[:key], _1[:links].map { |l| l[:key] } ] }

  it "試験の画面は見出しごとに前と同じ順で並べ、項目のない見出し（割付）は出さず、一番上に試験の欄を渡す", urs: "URS-USR-003" do
    get study_path(study.id)
    expect(sections).to eq([
      [ "study_data", %w[study subjects queries] ],
      [ "study_review", %w[locks] ],
      [ "study_setup", %w[versions sites requests protocols members] ],
      [ "study_reports", %w[exports audit] ], # 出力は監査証跡の記録の出力（audit.read。15-6）
      [ "general", %w[home] ]
    ])
    expect(inertia.props[:nav].map { _1[:label] }).to eq(%w[試験とデータ 確認と承認 準備と運用 出力と監査 全体])
    expect(inertia.props[:nav_study]).to eq("oid" => study.oid, "name" => study.name_ja, "status" => "setup", "status_label" => "準備中",
                                             "url" => study_path(study.id))
  end

  it "試験の画面でないところでは試験の欄を渡さず、サイドバーは「全体」だけ" do
    get root_path
    expect(inertia.props[:nav_study]).to be_nil
    expect(sections).to eq([ [ "general", %w[home] ] ])
    expect(inertia.props[:current_user]["menu"]).to eq("account" => account_path, "connections" => nil)
  end
end
