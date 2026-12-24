# frozen_string_literal: true

require "rails_helper"

# リリースの画面と公開の承認の画面（DS-11。ユーザーの決定 2026-12-11）: UAT の「リリース」（前提条件・申請して送付・本番の結果の知らせの記録・届かないときの記録・
# 版の履歴）、本番の「申請」の画面の公開の申請（内容・影響・電子署名での承認・却下）、ホームの承認待ちの件数、サイドバー
RSpec.describe "リリースの画面と公開の承認", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let(:lead) { staff!(study, "LEAD_DM") }
  let(:stat) { staff!(study, "STAT") }

  before do
    https!
    clear_release_inbox!
  end

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  it "UAT: 前提条件と変更の数を見せ、申請して送付し、本番の結果を記録する。STAT には見せない", urs: %w[URS-REL-002 URS-REL-006] do
    sign_in(dm)
    get release_path(study.id)
    expect(inertia.component).to eq("Releases/Show")
    expect(nav_keys.each_cons(2)).to include(%w[versions release])
    plan = inertia.props[:plan]
    expect(plan).to include(uat: "u1", expected_label: "v1.0", applicable: false)
    expect(plan[:preconditions].find { _1[:name] == "protocol_document" }).to include(ok: false)
    expect(inertia.props).to include(production: false, can_request: true, package: nil)

    post release_packages_path(study.id), params: { note: "最初の公開（画面）" }
    follow_redirect!
    expect(flash[:alert]).to include(I18n.t("release.preconditions.protocol_document.name", locale: :ja))

    release_ready!(study, dm, lead)
    get release_path(study.id)
    expect(inertia.props[:plan][:preconditions]).to all(include(ok: true))
    post release_packages_path(study.id), params: { note: "最初の公開（画面）" }
    follow_redirect!
    pkg = inertia.props[:package]
    expect(flash[:notice]).to include(pkg[:package_no])
    expect(pkg).to include(sent: true, expected_label: "v1.0", requested_by: dm.login, note: "最初の公開（画面）")

    post pkg[:urls][:record], params: { result: "published", confirm_package: "pkg_wrong", confirmed: "true", label: "v1.0" }
    follow_redirect!
    expect(flash[:alert]).to eq(I18n.t("release.errors.confirm_package", locale: :ja))
    post pkg[:urls][:record], params: { result: "published", confirm_package: pkg[:package_no], label: "v1.0" } # 確かめの印なし
    follow_redirect!
    expect(flash[:alert]).to eq(I18n.t("release.errors.not_confirmed", locale: :ja))
    post pkg[:urls][:record], params: { result: "published", confirm_package: pkg[:package_no], confirmed: "true", label: "v1.0" }
    follow_redirect!
    expect(inertia.props[:package]).to be_nil
    expect(inertia.props[:packages].first).to include(package_no: pkg[:package_no], result_code: "published", source_code: "manual",
                                                      source: include(dm.login))
    expect(inertia.props[:versions]).to include(published: "v1.0")
    expect(inertia.props[:history].map { _1[:label] }).to include("v1.0", "u1")

    sign_in(stat)
    get release_path(study.id)
    expect(response).to have_http_status(:forbidden)
    post release_packages_path(study.id), params: { note: "権限のない人の申請" }
    expect(response).to have_http_status(:forbidden)
  end

  it "本番: 承認待ちの公開の申請をホームと申請の画面に出し、内容を見て電子署名で承認する（申請者は承認できない）",
     urs: %w[URS-REL-004 URS-ESG-001 URS-ESG-003] do
    lead
    release_ready!(study, dm, lead)
    build_package!(dm, study)
    cr_id = import_inbox!.sole.change_request_id

    with_edc_env("production") do
      sign_in(dm)
      get change_request_path(study.id, cr_id)
      publish = inertia.props[:publish]
      expect(publish).to include(version_label: "v1.0", requested_by: dm.login, sign: nil)
      expect(inertia.props[:actions]).to eq({})
      post publish_approve_change_request_path(study.id, cr_id), params: { password: EdcFactory::PASSWORD }, as: :json
      expect(response).to have_http_status(:forbidden)

      sign_in(lead)
      get root_path
      count = inertia.props[:studies].find { _1[:id] == study.id }[:review].find { _1[:key] == "publish" }
      expect(count).to include(count: 1, url: change_requests_path(study.id))

      get change_requests_path(study.id)
      expect(nav_keys).to include("requests", "release")
      row = inertia.props[:requests].first
      expect(row[:summary]).to include("v1.0")
      expect(row[:requester]).to include(dm.login)

      get change_request_path(study.id, cr_id)
      publish = inertia.props[:publish]
      expect(publish).to include(sod: false, authors: dm.login)
      expect(publish[:sign]).to include(url: publish_approve_change_request_path(study.id, cr_id), first_reauth: true)
      expect(publish[:changes]).not_to be_empty
      expect(inertia.props[:actions].keys).to eq(%w[reject])

      post publish[:sign][:url], params: { login: lead.login, password: "Wrong-Pass-123" }, as: :json
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body).to include("ok" => false, "code" => "REAUTH_REQUIRED", "first_reauth" => true)
      post publish[:sign][:url], params: { login: lead.login, password: EdcFactory::PASSWORD, comment: "影響を確かめた" }, as: :json
      expect(response.parsed_body).to include("ok" => true, "message" => include("v1.0"))

      perform_enqueued_jobs
      get change_request_path(study.id, cr_id)
      publish = inertia.props[:publish]
      expect(publish[:approval]).to include(signer: include(lead.login), comment: "影響を確かめた")
      expect(publish[:sign]).to be_nil
      expect(publish[:result_notice]).to include(sent: true, storage_key: start_with("incoming/#{study.oid}/"), resend_url: nil)
      get release_path(study.id)
      expect(inertia.props).to include(production: true, plan: nil)
      expect(inertia.props[:requests].first).to include(version_label: "v1.0", status_code: "approved")
      expect(inertia.props[:history].first).to include(label: "v1.0", approver: include(lead.login))
    end
  end

  it "本番: 却下は理由が要り、元の申請の画面にエラーを出す" do
    lead
    release_ready!(study, dm, lead)
    build_package!(dm, study)
    cr_id = import_inbox!.sole.change_request_id
    with_edc_env("production") do
      sign_in(lead)
      post decide_change_request_path(study.id, cr_id, "reject"), params: { comment: "x" }
      follow_redirect!
      expect(flash[:alert]).to be_present
      post decide_change_request_path(study.id, cr_id, "reject"), params: { comment: "本番の施設の準備が終わっていない" }
      follow_redirect!
      expect(inertia.props[:request]).to include(status_code: "rejected")
      post decide_change_request_path(study.id, cr_id, "approve"), params: { comment: "承認の経路は署名だけ" }
      expect(response).to have_http_status(:not_found)
    end
  end

  it "本番: 結果の知らせを置けなかったら申請の画面に送り直しのボタンを出し、押すと置く" do
    lead
    release_ready!(study, dm, lead)
    build_package!(dm, study)
    cr_id = import_inbox!.sole.change_request_id
    with_edc_env("production") do
      sign_in(lead)
      allow(Release::ResultBox).to receive(:put).and_raise(Errno::ENOSPC)
      post decide_change_request_path(study.id, cr_id, "reject"), params: { comment: "本番の施設の準備が終わっていない" }
      follow_redirect!
      notice = inertia.props[:publish][:result_notice]
      expect(notice).to include(sent: false, resend_url: publish_result_change_request_path(study.id, cr_id))
      post notice[:resend_url]
      follow_redirect!
      expect(flash[:alert]).to eq(I18n.t("release.errors.result_send_failed", locale: :ja))

      allow(Release::ResultBox).to receive(:put).and_call_original
      post notice[:resend_url]
      follow_redirect!
      expect(flash[:notice]).to eq(I18n.t("release.result_notice.sent", locale: :ja))
      expect(inertia.props[:publish][:result_notice]).to include(sent: true, resend_url: nil)
    end
  end

  it "UAT: 送付の後は結果を待ち、画面を開くと本番の結果の知らせを記録する（記録の方法は本番の知らせ）", urs: %w[URS-REL-006] do
    sign_in(dm)
    release_ready!(study, dm, lead)
    no = build_package!(dm, study)[:package_no]
    cr_id = import_inbox!.sole.change_request_id
    with_edc_env("production") { call!(Release::Reject, web_ctx(lead), study:, request: cr_id, comment: "本番の施設の準備が終わっていない") }

    get release_path(study.id)
    expect(inertia.props[:package]).to be_nil
    expect(inertia.props[:packages].first).to include(package_no: no, result_code: "rejected", source_code: "receipt",
                                                      source: include(lead.login), comment: "本番の施設の準備が終わっていない")
    expect(inertia.props[:plan][:preconditions].find { _1[:name] == "no_pending_package" }).to include(ok: true)
  end
end
