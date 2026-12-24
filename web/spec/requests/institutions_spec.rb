# frozen_string_literal: true

require "rails_helper"

# 医療機関の辞書（DS-04 21 章。2026-12-18）: 管理者権限 institution.manage の画面（取り込み → 増減を確かめて入れ替え・取り消し、記録）と、
# 施設の追加の画面の施設名の補完（site.manage）。データはすべて架空（コードの形だけ本物と同じ）
RSpec.describe "医療機関の辞書", type: :request do
  let!(:roles) { sync_global_roles! }
  let(:keeper) { create_user!.tap { grant!(_1, roles.fetch("INSTITUTION_MGR"), study: nil) } }
  let(:other_keeper) { create_user!.tap { grant!(_1, roles.fetch("INSTITUTION_MGR"), study: nil) } }
  let!(:study) { create_study! }

  before { https! }

  def sign_in(user)
    enroll_totp!(user)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def nav_keys = inertia.props[:nav].flat_map { _1[:links] }.map { _1[:key] }

  # 定数にしない（describe の中の定数は最上位に入り、ほかの spec とぶつかる）
  def base_row = { code: "1311234567", name_ja: "架空大学病院", name_en: "Fictional University Hospital", name_kana: "カクウダイガクビョウイン",
          kind: "hospital", pref: "13", postal: "1000001", address: "架空区架空町1-1" }

  def csv(rows, as_of: "2026-12-01")
    lines = rows.map { |r| r = base_row.merge(r); [ r[:code], r[:name_ja], r[:name_en], r[:name_kana], r[:kind], r[:code][0, 2], r[:postal], r[:address], as_of, "2026-06-01" ].join(",") }
    "\u{FEFF}#{Institutions::CsvFile::COLUMNS.join(',')}\r\n#{lines.join("\r\n")}\r\n"
  end

  def upload(body, name = "institutions.csv") = Rack::Test::UploadedFile.new(StringIO.new(body), "text/csv", original_filename: name)
  def imports = Db::Scope.read(RequestContext.system, studies: []) { InstitutionImport.order(:id).to_a }
  def row_counts = Db::Scope.read(RequestContext.system, studies: []) { ApplicationRecord.lease_connection.select_rows("SELECT import_id, count(*) FROM institutions GROUP BY 1 ORDER BY 1") }

  def first_rows = [
    { code: "1311234567" },
    { code: "1311234568", name_ja: "架空クリニック", name_en: "", name_kana: "", kind: "clinic" },
    { code: "2711234560", name_ja: "架空記念病院", name_en: "Fictional Memorial Hospital", name_kana: "カクウキネンビョウイン", address: "架空市1" }
  ]
  # 2 つ目: 1 つ減り（クリニック）、2 つ変わり（大学病院の所在地だけ・記念病院の名称）、1 つ増える（北海道の病院）
  def second_rows = [
    { code: "1311234567", address: "架空区架空町2-2" },
    { code: "2711234560", name_ja: "架空記念医療センター", name_en: "Fictional Memorial Medical Center", name_kana: "カクウキネンイリョウセンター", address: "架空市1" },
    { code: "0111234567", name_ja: "架空北病院", name_en: "Fictional North Hospital", name_kana: "カクウキタビョウイン", address: "架空町2" }
  ]

  it "institution.manage がなければ画面も操作もできず、サイドバーに出ない", urs: "URS-SITE-005" do
    user = create_user!
    sign_in(user)
    get root_path
    expect(nav_keys).not_to include("institutions")
    get admin_institutions_path
    expect(response).to have_http_status(:forbidden)
    post admin_institutions_path, params: { institution_file: upload(csv(first_rows)) }
    expect(response).to have_http_status(:forbidden)
    expect(imports).to eq([])
  end

  it "取り込み → 増減を確かめて入れ替え → 次の辞書は増減を見て取り消し・入れ替え。記録と監査証跡が残り、前の辞書の行は消える",
     urs: %w[URS-SITE-005 URS-USR-009 URS-AUD-001] do
    sign_in(keeper)
    get admin_institutions_path
    expect(inertia.component).to eq("Admin/Institutions")
    expect(nav_keys).to include("institutions")
    expect(inertia.props.slice(:current, :staged, :history)).to eq({ "current" => nil, "staged" => nil, "history" => [] })
    expect(inertia.props[:sources].map { _1[:url] }).to eq(Institutions::Directory::SOURCES.map { _1[:url] })

    body = csv(first_rows)
    post admin_institutions_path, params: { institution_file: upload(body) }
    expect(response).to redirect_to(admin_institutions_path)
    expect(flash[:notice]).to eq("辞書を取り込みました（3 件）。今の辞書との増減を確かめて、入れ替えるか取り消してください。")
    staged = imports.sole
    expect(staged).to have_attributes(status: "staged", staged_by: keeper.id, row_count: 3, hospital_count: 2, name_en_count: 2,
                                      code_as_of: Date.new(2026, 12, 1), name_en_as_of: Date.new(2026, 6, 1), file_name: "institutions.csv",
                                      file_sha256_hex: Digest::SHA256.hexdigest(body.b))
    ev = audit_events(Study::GLOBAL_ID).find { _1.action == "institution_import.stage" }
    expect(ev.new_value).to include("row_count" => 3, "file_sha256" => Digest::SHA256.hexdigest(body.b), "code_as_of" => "2026-12-01")

    # 入れ替え待ちがある間は取り込めない（DB の一意の索引が断り、画面に戻る）
    post admin_institutions_path, params: { institution_file: upload(csv(second_rows)) }
    expect(response).to redirect_to(admin_institutions_path)
    expect(flash[:alert]).to eq("入れ替え待ちの辞書があります。先に入れ替えるか取り消してください。")
    expect(imports.size).to eq(1)

    get admin_institutions_path
    expect(inertia.props[:staged][:diff].transform_values { _1[:count] }).to eq({ "added" => 3, "removed" => 0, "changed" => 0 })
    post inertia.props[:staged][:urls][:apply]
    expect(flash[:notice]).to eq("医療機関の辞書を入れ替えました（3 件）。")
    expect(imports.sole).to have_attributes(status: "applied", decided_by: keeper.id)

    # 2 つ目はほかの人が取り込み、増減を見て取り消す（今の辞書は変わらない）
    sign_in(other_keeper)
    post admin_institutions_path, params: { institution_file: upload(csv(second_rows), "institutions_v2.csv") }
    get admin_institutions_path
    diff = inertia.props[:staged][:diff]
    expect(diff.transform_values { _1[:count] }).to eq({ "added" => 1, "removed" => 1, "changed" => 2 })
    expect(diff[:added][:samples].sole).to include("code" => "0111234567", "name_ja" => "架空北病院", "prefecture" => "北海道")
    expect(diff[:removed][:samples].sole).to include("code" => "1311234568", "kind" => "clinic")
    expect(diff[:changed][:samples].map { _1[:code] }).to eq(%w[1311234567 2711234560]) # 所在地だけ変わった行も
    expect(diff[:changed][:samples].last).to include("name_ja" => "架空記念医療センター", "old_name_ja" => "架空記念病院")
    expect(inertia.props[:current]).to include("row_count" => 3, "status" => "applied")
    second = imports.last
    post admin_discard_institution_path(second)
    expect(flash[:notice]).to eq("取り込んだ辞書を取り消しました。")
    expect(imports.map(&:status)).to eq(%w[applied discarded])
    expect(row_counts).to eq([ [ imports.first.id, 3 ] ])
    post admin_apply_institution_path(second)
    expect(flash[:alert]).to eq("この辞書は入れ替え待ちではありません（ほかの人が入れ替えたか取り消した可能性があります）。")
    post admin_discard_institution_path(second)
    expect(flash[:alert]).to eq("この辞書は入れ替え待ちではありません（ほかの人が入れ替えたか取り消した可能性があります）。")

    # 取り込み直して入れ替えると、前の辞書は入れ替わり済み（行は消える）
    post admin_institutions_path, params: { institution_file: upload(csv(second_rows), "institutions_v2.csv") }
    third = imports.last
    post admin_apply_institution_path(third)
    expect(imports.map(&:status)).to eq(%w[superseded discarded applied])
    expect(imports.first.superseded_at).to be_present
    expect(row_counts).to eq([ [ third.id, 3 ] ])
    apply_ev = audit_events(Study::GLOBAL_ID).select { _1.action == "institution_import.apply" }.last
    expect(apply_ev).to have_attributes(actor_id: other_keeper.id, target_ref: "institutions_v2.csv")
    expect(apply_ev.new_value).to include("previous_import_id" => imports.first.id, "added" => 1, "removed" => 1, "changed" => 2, "row_count" => 3)
    expect(audit_events(Study::GLOBAL_ID).map(&:action).grep(/\Ainstitution_import/))
      .to eq(%w[institution_import.stage institution_import.apply institution_import.stage institution_import.discard
                institution_import.stage institution_import.apply])

    get admin_institutions_path
    expect(inertia.props[:history].map { [ _1[:status], _1[:status_label] ] })
      .to eq([ %w[applied 今の辞書], %w[discarded 取り消し], %w[superseded 前の辞書] ])
    expect(inertia.props[:history].first[:decided]).to start_with(other_keeper.display_name)
  end

  it "誤りのあるファイルは取り込まず、行番号付きの誤りの一覧を同じ画面に出す", urs: "URS-SITE-005" do
    sign_in(keeper)
    post admin_institutions_path, params: { institution_file: upload(csv([ { code: "1321234567" }, { kind: "pharmacy", code: "1311234568" } ])) }
    expect(response).to have_http_status(:unprocessable_content)
    expect(inertia.component).to eq("Admin/Institutions")
    expect(inertia.props[:file_errors].map { _1[:line] }).to eq([ 2, 3 ])
    expect(inertia.props[:file_errors].last[:message]).to eq("種類 pharmacy は hospital（病院）か clinic（診療所）にしてください。")
    post admin_institutions_path
    expect(flash[:alert]).to eq("CSV ファイルを選んでください。")
    expect(imports).to eq([])
  end

  it "DB が断る行（CSV の検査をすり抜けたもの）は取り込みごと取り消し、画面の誤りにする" do
    bad = Institutions::CsvFile::Row.new(code: "1311234567", name_ja: "架空", name_en: " ", name_kana: nil, kind: "hospital",
                                         prefecture_code: 13, postal_code: nil, address: "架空")
    allow(Institutions::CsvFile).to receive(:read).and_return(
      Institutions::CsvFile::Result.new(rows: [ bad ], errors: [], code_as_of: Date.new(2026, 12, 1), name_en_as_of: nil)
    )
    result = Institutions::Stage.call(web_ctx(keeper), file_name: "x.csv", bytes: "x")
    expect(result).to have_attributes(code: :INVALID_INPUT)
    expect(result.message).to include("inst_name")
    expect(imports).to eq([])
  end

  it "サービスも institution.manage を確かめる（ファイルを読む前・辞書を探す前に断る）", urs: "URS-SITE-005" do
    ctx = web_ctx(create_user!)
    expect(Institutions::Stage.call(ctx, file_name: "x.csv", bytes: "x").code).to eq(:PERMISSION_DENIED)
    expect(Institutions::Apply.call(ctx, import_id: 1).code).to eq(:PERMISSION_DENIED)
    expect(Institutions::Discard.call(ctx, import_id: 1).code).to eq(:PERMISSION_DENIED)
  end

  describe "施設の追加の画面の施設名の補完" do
    let(:manager) { site_manager!(study) }

    def apply_dictionary!(rows)
      ctx = web_ctx(keeper)
      staged = Institutions::Stage.call(ctx, file_name: "institutions.csv", bytes: csv(rows)).value
      Institutions::Apply.call(ctx, import_id: staged.id)
    end

    def search(q)
      get study_site_institutions_path(study.id), params: { q: }
      expect(response).to have_http_status(:ok)
      response.parsed_body["items"].map { _1["code"] }
    end

    it "辞書がなければ候補を出さず、入れ替えると基準日と出典を渡す", urs: "URS-SITE-005" do
      sign_in(manager)
      get new_study_site_path(study.id)
      expect(inertia.props[:directory]).to be_nil
      expect(search("架空")).to eq([])

      apply_dictionary!(first_rows)
      # 入れ替え待ちの辞書は、入れ替えるまで基準日にも候補にも使わない
      Institutions::Stage.call(web_ctx(other_keeper), file_name: "next.csv",
                                                       bytes: csv([ { code: "1311299999", name_ja: "架空未入替病院" } ], as_of: "2027-01-01"))
      get new_study_site_path(study.id)
      expect(inertia.props[:directory]).to include("code_as_of" => "2026-12-01", "name_en_as_of" => "2026-06-01")
      expect(inertia.props[:directory][:sources].size).to eq(2)
      expect(inertia.props[:urls][:institutions]).to eq(study_site_institutions_path(study.id))
      expect(search("架空未入替")).to eq([])
      expect(search("架空記念")).to eq(%w[2711234560])
    end

    it "名称・フリガナ（ひらがなでも）・英語名・コード・都道府県・所在地の語をすべて含む行を、名称の前方一致 → 病院 → 短い名称の順に",
       urs: "URS-SITE-005" do
      apply_dictionary!(first_rows + [ { code: "1311234569", name_ja: "医療法人 架空会 架空大学前クリニック", kind: "clinic", name_en: "", name_kana: "" },
                                  { code: "1311234570", name_ja: "架空大学附属第二病院", name_en: "", name_kana: "" },
                                  { code: "1311234571", name_ja: "架空大学クリニック", kind: "clinic", name_en: "", name_kana: "" },
                                  { code: "1311234572", name_ja: "医療法人 架空会 架空大学東病院", name_en: "", name_kana: "" } ])
      sign_in(manager)
      # 名称が「架空大学」で始まるもの（病院 → 診療所、それぞれ短い順）→ 名称の途中に含むもの（病院 → 診療所）
      expect(search("架空大学")).to eq(%w[1311234567 1311234570 1311234571 1311234572 1311234569])
      expect(search("かくう きねん")).to eq(%w[2711234560])
      expect(search("FICTIONAL memorial")).to eq(%w[2711234560])
      expect(search("2711234560")).to eq(%w[2711234560])
      expect(search("東京 クリニック")).to eq(%w[1311234568 1311234571 1311234569])
      expect(search("架空市")).to eq(%w[2711234560])
      expect(search("架")).to eq([])                             # 2 文字から
      expect(search("架空 大阪")).to eq(%w[2711234560])           # 都道府県の名前（大阪府）でも探せる
      expect(search("架空 北海道")).to eq([])                      # 語はすべて含む
      expect(search("架空大学病院#{' ' * 94}北海道")).to eq(%w[1311234567]) # 100 文字より後は読まない
      get study_site_institutions_path(study.id), params: { q: "架空大学病院" }
      expect(response.parsed_body["items"].first).to eq(
        "code" => "1311234567", "name_ja" => "架空大学病院", "name_en" => "Fictional University Hospital", "kind" => "hospital",
        "prefecture" => "東京都", "postal_code" => "1000001", "address" => "架空区架空町1-1"
      )
    end

    it "候補は 20 件まで。site.manage がなければ候補を読めない。選んだ 10 桁の医療機関コードで施設を追加できる", urs: %w[URS-SITE-001 URS-SITE-005] do
      apply_dictionary!(Array.new(25) { { code: format("13%08d", 11_000_000 + _1), name_ja: "架空病院#{_1}", name_en: "", name_kana: "" } })
      sign_in(site_manager!(study, permissions: %w[study.read]))
      get study_site_institutions_path(study.id), params: { q: "架空病院" }
      expect(response).to have_http_status(:forbidden)

      sign_in(manager)
      expect(search("架空病院").size).to eq(20)
      post study_sites_path(study.id), params: { name_ja: "架空病院3", name_en: "", institution_code: "1311000003", timezone: "Asia/Tokyo" }
      expect(flash[:notice]).to start_with("施設 001 を追加しました")
      added = Db::Scope.read(RequestContext.system, studies: [ study.id ]) { StudySite.find_by!(study_id: study.id, site_code: "001") }
      expect(added).to have_attributes(institution_code: "1311000003", name_ja: "架空病院3")
    end
  end
end
