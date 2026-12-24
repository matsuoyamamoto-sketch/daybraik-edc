# frozen_string_literal: true

require "rails_helper"

# 画面での症例の閲覧の記録（DS-01 8 章。ViewLog）: 1 例ずつ開く画面とクエリの CSV を data_read（web）に残す。開くたびに残し、
# 操作の直後に同じ画面を表示し直すときだけ省く。値は残さない。アクセスログの画面で症例から探せる
RSpec.describe "画面での閲覧の記録", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let!(:site) { enrolling_site!(study, world[1], "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:json) { { "Accept" => "application/json" } }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def views = access_logs(study_id: study.id).select { _1.event == "data_read" }
  def tools = views.map(&:tool)

  # CRC が症例を登録し、SCR の VS に値を入れる。[症例, Visit, フォームの画面の URL]
  def subject_with_vs!
    ctx = web_ctx(crc)
    subject = register!(ctx, study, site)
    ei = open_event!(ctx, study, subject, "SCR")
    save_form!(ctx, study, ei, "VS", { "VS_MAIN" => [ { "row_no" => 1, "values" => { "SYSBP" => v("123") } } ] }, complete: false)
    [ subject, ei, form_entry_path(study.id, subject.id, ei.id, "VS") ]
  end

  it "症例の詳細・フォーム・値の履歴を開くたびに、だれが・どの症例の・どのフォームを見たかを残す。値と一覧は残さない", urs: "URS-AUD-007" do
    subject, _ei, path = subject_with_vs!
    sign_in(dm)
    get subjects_path(study.id)
    expect(views).to be_empty

    get subject_path(study.id, subject.id)
    2.times { get path }
    get "#{path}/history", params: { group: "VS_MAIN", row: 1, item: "SYSBP" }, headers: json
    expect(response.parsed_body["events"]).not_to be_empty

    expect(tools).to eq(%w[subject_view form_view form_view form_history])
    expect(views.map(&:actor_id).uniq).to eq([ dm.id ])
    expect(views.map(&:channel).uniq).to eq([ "web" ])
    expect(views.first.returned).to eq("subject_ids" => [ subject.id ], "forms" => [])
    expect(views.second).to have_attributes(filters: { "event" => "SCR", "repeat_no" => 1, "form" => "VS" },
                                            returned: { "subject_ids" => [ subject.id ], "forms" => [ "SCR/VS" ] })
    expect(views.last.filters).to include("item" => "VS_MAIN.1.SYSBP")
    expect(views.map { [ _1.filters, _1.returned ].to_json }.join).not_to include("123")
  end

  it "見られない症例・ないフォームは残さない" do
    subject, _ei, path = subject_with_vs!
    other = enrolling_site!(study, world[1], "12")
    sign_in(staff!(study, "CRC", other.site_id))
    get subject_path(study.id, subject.id)
    expect(response).to have_http_status(:not_found)
    get path
    expect(response).to have_http_status(:not_found)
    expect(views).to be_empty
  end

  it "保存の直後の表示し直しは残さず、その後に開き直せば残す" do
    _subject, ei, path = subject_with_vs!
    fi = form_instance(study, ei, "VS")
    sign_in(crc)
    get path
    post path, params: { lock_version: fi.lock_version, rows: { "VS_MAIN" => [ { "row_no" => 1, "values" => { "SYSBP" => v("130") } } ] } }, as: :json
    expect(response).to redirect_to(path)
    follow_redirect!
    expect(inertia.component).to eq("Forms/Entry")
    expect(tools).to eq(%w[form_view])
    get path
    expect(tools).to eq(%w[form_view form_view])
  end

  it "開いていないフォームに操作を送った後の表示と、操作を挟んで別の症例を開くことは、省かずに残す" do
    _s1, _e1, path1 = subject_with_vs!
    s2, _e2, path2 = subject_with_vs!
    sign_in(crc)
    post path1, params: { lock_version: 999, rows: {} }, as: :json
    follow_redirect!
    expect(tools).to eq(%w[form_view])
    post path1, params: { lock_version: 999, rows: {} }, as: :json
    get path2
    expect(views.last.returned["subject_ids"]).to eq([ s2.id ])
    expect(tools).to eq(%w[form_view form_view])
  end

  it "記録を書けなければ、値を返さない" do
    _subject, _ei, path = subject_with_vs!
    sign_in(dm)
    allow(AccessLog).to receive(:write).and_call_original
    allow(AccessLog).to receive(:write).with(anything, hash_including(event: "data_read")).and_raise(ActiveRecord::StatementInvalid, "書けない")
    expect { get path }.to raise_error(ActiveRecord::StatementInvalid)
  end

  it "クエリのやりとりと CSV を残す。発行の直後の読み直しは残さない" do
    subject, ei, path = subject_with_vs!
    fi = form_instance(study, ei, "VS")
    target = { form_instance_id: fi.id, group: "VS_MAIN", row: 1, item: "SYSBP" }
    sign_in(dm)
    get query_threads_path(study.id, **target), headers: json
    expect(views).to be_empty # クエリがまだない
    post queries_path(study.id), params: { **target, text: "値をご確認ください。", return_to: path }
    get query_threads_path(study.id, **target), headers: json
    expect(response.parsed_body["threads"].size).to eq(1)
    expect(views).to be_empty
    get query_threads_path(study.id, **target), headers: json
    expect(views.sole).to have_attributes(tool: "query_view", returned: { "subject_ids" => [ subject.id ], "forms" => [ "SCR/VS" ] })

    get queries_path(study.id, format: :csv, status: "open")
    expect(response.media_type).to eq("text/csv")
    expect(views.last).to have_attributes(tool: "query_csv", returned: { "subject_ids" => [ subject.id ], "forms" => [] })
    expect(views.last.filters).to eq("conditions" => { "status" => [ "open" ] }, "rows" => 1)
  end

  it "アクセスログの画面で症例番号から「だれが見たか」を探せ、行に症例番号とフォームが出る", urs: %w[URS-AUD-006 URS-AUD-007] do
    s1, _e1, path1 = subject_with_vs!
    _s2, _e2, path2 = subject_with_vs!
    sign_in(crc)
    get path1
    get path2
    sign_in(dm)
    get audit_access_logs_path(study.id, subject: s1.subject_no)
    row = inertia.props[:page][:rows].sole
    expect(row).to include(actor: crc.login, event: "data_read", tool: "form_view", subjects: [ s1.subject_no ], forms: [ "SCR/VS" ],
                           tool_label: I18n.t("audit.tools.form_view", locale: :ja))
    get audit_access_logs_path(study.id, subject: "99-999")
    expect(inertia.props[:page][:rows]).to eq([])
  end
end
