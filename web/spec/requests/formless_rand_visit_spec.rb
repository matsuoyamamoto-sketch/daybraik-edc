# frozen_string_literal: true

require "rails_helper"

# フォームのない割付の Visit（DS-03 7.1・DS-05 9 章。2026-12-15 のユーザーの問い「登録・割付（Day 1）にフォームがない場合は、割付したら
# 症例一覧の RAND のバッジは完了になる？」と選択「割付の Visit だけフォームなし可」）: spec の forms: [] は割付の Visit だけ書ける。
# 症例一覧のバッジは割付の前は「割付待ち」、割付の後は「完了」。予定の印も割付で入力完了。ほかの Visit で入力するフォームがない
# （この Visit でフォームがすべて使用終了）ときは、開けば「完了」（予定の印の入力完了と同じ）
RSpec.describe "フォームのない割付の Visit", type: :request do
  # 例の spec の割付の Visit（RAND）を forms: [] にして登録日から 8 日の許容範囲を付け、W4 のフォームをこの Visit ですべて使用終了にした試験
  let!(:world) do
    uat_study! do |spec|
      rand = spec["events"].find { _1["oid"] == "RAND" }
      rand["forms"] = []
      rand["window"] = { "anchor" => "SYS.ENRLDT", "target_day" => 1, "plus" => 7 }
      retired = -> { { "protocol_version" => "1.0", "reason" => { "ja" => "テスト", "en" => "Test" } } } # YAML の別名にならないよう別々に作る
      spec["events"].find { _1["oid"] == "W4" }["forms"] = %w[VS ECOG].map { { "form" => _1, "retired" => retired.call } }
    end
  end
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def grid_row(subject)
    get subjects_path(study.id)
    expect(response).to have_http_status(:ok)
    inertia.props[:grid]["subjects"].find { _1["id"] == subject.id }
  end

  def rand_event(subject)
    get subject_path(study.id, subject.id)
    expect(response).to have_http_status(:ok)
    inertia.props[:events].find { _1["oid"] == "RAND" }
  end

  it "割付の前は「割付待ち」、割付で「完了」になり、予定の印も割付で入力完了になる。症例の詳細の回にはフォームがない" do
    subject, = ready_subject!(study, site, crc) # 組み入れて RAND を開く
    sign_in(crc)
    expect(grid_row(subject)["visits"]["RAND"]).to eq("status" => "rand_wait", "repeats" => 1, "counts" => {})
    expect(grid_row(subject)["schedule"]["RAND"]).to include("status" => "open", "opened" => true)
    event = rand_event(subject)
    expect(event["instances"].map { _1["forms"] }).to eq([ [] ])
    expect(event["schedule"].map { _1["status"] }).to eq([ "open" ])

    allocate!(study, subject, pi)
    row = grid_row(subject)
    expect(row["visits"]["RAND"]).to eq("status" => "complete", "repeats" => 1, "counts" => {})
    expect(row["schedule"]).not_to have_key("RAND") # 入力完了の回は印を出さない
    expect(rand_event(subject)["schedule"].map { _1["status"] }).to eq([ "done" ])
  end

  it "割付の Visit でない Visit で入力するフォームがない（この Visit ですべて使用終了）ときは、割付の前でも開けば「完了」" do
    subject, = ready_subject!(study, site, crc)
    open_event!(web_ctx(crc), study, subject_of(study, subject), "W4")
    sign_in(crc)
    row = grid_row(subject)
    expect(row["visits"]["W4"]).to eq("status" => "complete", "repeats" => 1, "counts" => {})
    expect(row["visits"]["RAND"]["status"]).to eq("rand_wait")
    expect(row["visits"]["SCR"]["status"]).to eq("partial") # フォームのある Visit は今までどおり（VS が未入力）
  end
end
