# frozen_string_literal: true

require "rails_helper"

# 割付の画面（DS-09 12 章）: 症例の詳細の割付のパネル・割付・緊急キーオープン（JSON）、層別因子の不一致（一覧・CSV）、
# 非盲検の画面（割付の一覧・割付表・リプレイ検証。rand.unblinded_view。帯と「非盲検」・アクセスログ）
RSpec.describe "割付の画面", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }
  let(:dm_staff) { staff!(study, "DM") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  it "症例の詳細の割付の Visit に前提と因子を出し、責任医師が割り付ける。群は画面に出さない", urs: %w[URS-RND-001 URS-RND-002] do
    subject, = ready_subject!(study, site, crc)
    sign_in(pi)
    get subject_path(study.id, subject.id)
    rand = inertia.props[:randomizations].first
    expect(rand).to include(trigger_event: "RAND", allocation: nil, arm: nil)
    expect(rand[:readiness][:ready]).to be(true)
    expect(rand[:can]).to include(allocate: true)
    expect(inertia.props[:reauth]).to eq("first" => true)

    post randomize_subject_path(study.id, subject.id)
    expect(response).to redirect_to(subject_path(study.id, subject.id))
    follow_redirect!
    expect(flash[:notice]).to include(subject.subject_no)
    rand = inertia.props[:randomizations].first
    expect(rand[:allocation]).to include(seq: 1)
    expect(rand[:arm]).to be_nil
    expect(response.body).not_to include("XY-123", "プラセボ") # 群の名前はページのどこにも出さない（二重盲検）

    post randomize_subject_path(study.id, subject.id)
    follow_redirect!
    expect(inertia.props[:errors][:randomize]).to eq(I18n.t("randomization.errors.ALREADY_RANDOMIZED", locale: :ja))
  end

  it "CRC は割り付けられず、キーオープンも 403", urs: %w[URS-RND-002 URS-RND-004] do
    subject, = ready_subject!(study, site, crc)
    sign_in(crc)
    post randomize_subject_path(study.id, subject.id)
    follow_redirect!
    expect(inertia.props[:errors][:randomize]).to be_present
    expect(subject_of(study, subject).status).to eq("enrolled")
    post emergency_unblind_subject_path(study.id, subject.id), params: { reason: "重篤な有害事象のため", password: "x" }, as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it "緊急キーオープンは JSON で群を返し（no-store）、パスワードの誤りは群なし。ページの値には群を残さない", urs: %w[URS-RND-004] do
    subject, = ready_subject!(study, site, crc)
    allocate!(study, subject, pi)
    sign_in(pi)
    path = emergency_unblind_subject_path(study.id, subject.id)
    post path, params: { reason: "重篤な有害事象の治療方針を決めるため", login: pi.login, password: "Wrong-Pass-123" }, as: :json
    expect(response.parsed_body).to include("ok" => false, "locked" => false)
    expect(response.parsed_body.keys).not_to include("arm", "arms")

    post path, params: { reason: "重篤な有害事象の治療方針を決めるため", login: pi.login, password: EdcFactory::PASSWORD }, as: :json
    expect(response.headers["Cache-Control"]).to include("no-store")
    body = response.parsed_body
    expect(body).to include("ok" => true)
    expect(body["arms"].map { _1.slice("stage", "code") }).to eq([ { "stage" => 1, "code" => arm_of(study, subject) } ])

    get subject_path(study.id, subject.id)
    expect(inertia.props[:randomizations].first[:arm]).to be_nil
    expect(inertia.props[:randomizations].first[:unblindings].size).to eq(1)
  end

  it "層別因子の不一致は施設を限らない data.view が一覧と CSV で見る。群は出さない", urs: %w[URS-RND-006] do
    subject, scr = ready_subject!(study, site, crc, ecog: "0")
    allocate!(study, subject, pi)
    scr_ei = read_scope(study) { EventInstance.where(study_id: study.id, subject_id: subject.id, event_oid: "SCR").first }
    fi = form_instance(study, scr_ei, "ECOG")
    save_form!(web_ctx(crc), study, scr_ei, "ECOG",
               one_row("ECOG_MAIN", "RSDAT" => v(site_today(site)), "ECOG101" => v("1", reason: "原資料の転記の誤り")),
               lock_version: fi.lock_version, complete: true)
    expect(scr).to be_present

    sign_in(dm_staff)
    get study_path(study.id)
    expect(nav_keys).to include("rand_mismatches")
    expect(nav_keys).not_to include("rand_unblinded")
    get randomization_mismatches_path(study.id)
    rows = inertia.props[:rows]
    expect(rows.size).to eq(1)
    expect(rows.first).to include(item: "ECOG.ECOG101", rand_level: "0", current_level: "1", level_changed: true)
    get randomization_mismatches_path(study.id, format: :csv)
    expect(response.media_type).to eq("text/csv")
    expect(response.body).to include(subject.subject_no, "ECOG.ECOG101")
    expect(response.body).not_to match(/XY-123|プラセボ/)

    sign_in(crc)
    get randomization_mismatches_path(study.id)
    expect(response).to have_http_status(:forbidden)
  end

  describe "非盲検の画面" do
    before do
      subject, = ready_subject!(study, site, crc)
      allocate!(study, subject, pi)
    end

    it "割付責任者だけが群を見る。帯の印（unblinded）を渡し、開いたことをアクセスログに残す", urs: %w[URS-RND-005 URS-AUD-003] do
      sign_in(rand_mgr)
      get study_path(study.id)
      expect(nav_keys).to include("rand_unblinded")
      get randomization_allocations_path(study.id)
      expect(inertia.component).to eq("Randomization/Allocations")
      expect(inertia.props).to include(unblinded: true)
      expect(inertia.props[:rows].first[:arm]).to be_in(%w[A B])
      expect(inertia.props[:totals].values.sum).to eq(1)
      logs = access_logs(study_id: study.id).select { _1.event == "unblinded_view" }
      expect(logs.map { _1.filters["view"] }).to eq(%w[allocations])

      get randomization_lists_path(study.id)
      expect(inertia.props).to include(list_method: false, unblinded: true)
      get randomization_verifications_path(study.id)
      expect(inertia.component).to eq("Randomization/Verifications")
      expect(access_logs(study_id: study.id).count { _1.event == "unblinded_view" }).to eq(3)

      post randomization_verifications_path(study.id)
      expect(response).to redirect_to(randomization_verifications_path(study.id))
      follow_redirect!
      verification = inertia.props[:verifications].first
      expect(verification).to include(result: "match", kind: "manual", allocations: 1)
      get randomization_verification_path(study.id, verification[:id])
      expect(inertia.props[:verification][:report]).to include("r_verify.R")
    end

    it "責任医師・DM は非盲検の画面を開けない（403）", urs: %w[URS-RND-005] do
      [ pi, dm_staff ].each do |user|
        sign_in(user)
        get randomization_allocations_path(study.id)
        expect(response).to have_http_status(:forbidden)
        post randomization_verifications_path(study.id)
        expect(response).to have_http_status(:forbidden)
      end
      sign_in(pi)
      get study_path(study.id)
      expect(nav_keys).not_to include("rand_unblinded")
      expect(access_logs(study_id: study.id).count { _1.event == "unblinded_view" }).to eq(0)
    end
  end

  describe "割付表の画面" do
    let!(:world) do
      uat_study! do |spec|
        spec["randomization"] = { "method" => "list", "trigger_event" => "RAND", "eligibility_form" => "IE",
                                  "arms" => [ { "code" => "A", "name" => { "ja" => "A 群", "en" => "A" }, "ratio" => 1 },
                                              { "code" => "B", "name" => { "ja" => "B 群", "en" => "B" }, "ratio" => 1 } ],
                                  "factors" => [ { "item" => "DM.SEX" } ] }
      end
    end
    let(:bytes) { "stratum,seq,arm\nDM.SEX=M,1,A\nDM.SEX=F,1,B\n" }

    def upload_file(content = bytes, name: "list.csv") = Rack::Test::UploadedFile.new(StringIO.new(content), "text/csv", original_filename: name)

    it "確認（JSON）で層ごとの行数を見てから、同じファイルを登録し、使用中止にする", urs: %w[URS-RND-003] do
      sign_in(rand_mgr)
      post preview_randomization_list_path(study.id), params: { file: upload_file, reason: "初版の割付表" }
      expect(response.headers["Cache-Control"]).to include("no-store")
      preview = response.parsed_body["preview"]
      expect(preview).to include("rows" => 2, "sha256" => Digest::SHA256.hexdigest(bytes))

      post preview_randomization_list_path(study.id), params: { file: upload_file("stratum,seq,arm\nDM.SEX=X,1,A\n"), reason: "初版の割付表" }
      expect(response.parsed_body).to include("ok" => false)
      expect(response.parsed_body["errors"]).to eq([ { "path" => "DM.SEX=X", "message" => I18n.t("randomization.lists.unknown_level", item: "DM.SEX", level: "X", locale: :ja) } ])

      post randomization_lists_path(study.id), params: { file: upload_file, reason: "初版の割付表", expected_sha256: preview["sha256"] }
      expect(response).to redirect_to(randomization_lists_path(study.id))
      follow_redirect!
      list = inertia.props[:lists].first
      expect(list).to include(rows: 2, used: 0, retired_at: nil)
      expect(inertia.props[:remaining].size).to eq(2)

      post retire_randomization_list_path(study.id, list[:id]), params: { reason: "差し替えのため" }
      follow_redirect!
      expect(flash[:notice]).to eq(I18n.t("randomization.lists.retired", id: list[:id], locale: :ja))
      expect(inertia.props[:lists].first[:retired_at]).to be_present
    end

    it "割付表の登録は rand.list_upload と rand.unblinded_view の両方が要る", urs: %w[URS-RND-003] do
      sign_in(pi)
      post preview_randomization_list_path(study.id), params: { file: upload_file, reason: "初版の割付表" }
      expect(response).to have_http_status(:forbidden)
      post randomization_lists_path(study.id), params: { file: upload_file, reason: "初版の割付表", expected_sha256: "0" * 64 }
      expect(response).to have_http_status(:forbidden)
    end
  end
end
