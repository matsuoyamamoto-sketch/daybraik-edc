# frozen_string_literal: true

require "rails_helper"

# 施設の一括登録（DS-04 6 章）: 行の照合（6.3 の表の全行。施設は試験ごとに持ち、施設番号を省けば自動の連番）、適用の順序、GCP 非適用の登録開始（2026-12-16 から責任医師が要る）、
# lock_version の不一致で STALE_OBJECT、監査証跡
RSpec.describe "施設の一括登録（Sites::BulkPlan・ApplyBulk）" do
  let!(:study) { create_study! }
  let(:manager) { site_manager!(study) }
  let(:ctx) { web_ctx(manager) }

  def messages(plan, kind = :errors) = plan.public_send(kind).map { "#{_1.path} #{_1.message}" }
  def kinds(plan) = plan.changes.map { _1["kind"] }

  describe "行の照合（6.3）" do
    it "施設番号が試験にあれば更新。施設名・英語名・医療機関コードも変えられる（施設は試験ごとに持つ。2026-12-16）", urs: "URS-SITE-003" do
      apply_bulk!(ctx, study, [ { "site" => "01", "institution_code" => "1310000001", "name" => { "ja" => "架空病院 A" } } ])
      plan = bulk_plan(ctx, study, [ { "site" => "01", "irb_approved" => true } ])
      expect(plan.errors).to be_empty
      expect(plan.changes).to contain_exactly(include("kind" => "change", "site" => "01", "before" => { "irb_approved" => false },
                                                      "after" => { "irb_approved" => true }))

      rows = [ { "site" => "01", "institution_code" => "1310000099", "name" => { "ja" => "架空病院 A（改称）", "en" => "Hospital A" } } ]
      plan = bulk_plan(ctx, study, rows)
      expect(plan.errors + plan.warnings).to be_empty
      expect(plan.changes.sole).to include("kind" => "change",
                                           "before" => { "institution_code" => "1310000001", "name_ja" => "架空病院 A", "name_en" => nil },
                                           "after" => { "institution_code" => "1310000099", "name_ja" => "架空病院 A（改称）", "name_en" => "Hospital A" })
      apply_bulk!(ctx, study, rows)
      expect(study_site(study, "01")).to have_attributes(institution_code: "1310000099", name_ja: "架空病院 A（改称）", name_en: "Hospital A")
    end

    it "施設番号を省いた行は新しい施設で、試験とファイルの施設番号の最大の次から 3 桁の連番を付ける。医療機関コードを省けば S＋6 桁",
       urs: "URS-SITE-001" do
      apply_bulk!(ctx, study, [ { "site" => "002", "name" => { "ja" => "架空病院 2" } }, { "site" => "TKY-1", "name" => { "ja" => "架空東京病院" } } ])
      rows = [ { "name" => { "ja" => "架空記念病院" } }, { "site" => "004", "name" => { "ja" => "架空病院 4" } },
               { "name" => { "ja" => "架空中央病院" }, "institution_code" => "1320000001" }, { "name" => { "ja" => "架空西病院" } } ]
      plan = bulk_plan(ctx, study, rows)
      expect(plan.errors).to be_empty
      expect(plan.changes.map { _1.values_at("kind", "site") }).to eq([ %w[add 005], %w[add 004], %w[add 006], %w[add 007] ])
      expect(plan.change_rows.first).to include("op" => "add", "path" => "sites/005", "summary" => a_string_including("005", "架空記念病院"))

      apply_bulk!(ctx, study, rows)
      ss = study_site(study, "005")
      expect(ss).to have_attributes(name_ja: "架空記念病院", institution_code: format("S%06d", ss.id), site_id: ss.id)
      expect(study_site(study, "006").institution_code).to eq("1320000001")
      expect(StudySite.next_site_code(Set["001", "009", "A10"])).to eq("010")
      expect(StudySite.next_site_code(Set["001", "002"].add("003"))).to eq("004")
    end

    it "新しい施設には施設名が要る。S で始まる数字の医療機関コードは書けない（その施設に付いたコードのままなら可）。同じ名称の施設があれば警告",
       urs: "URS-SITE-001" do
      apply_bulk!(ctx, study, [ { "site" => "07", "name" => { "ja" => "架空南病院" } } ])
      auto = study_site(study, "07").institution_code
      plan = bulk_plan(ctx, study, [ { "institution_code" => "1320000003" }, { "name" => { "ja" => "架空病院" }, "institution_code" => "S000001" },
                                     { "site" => "07", "institution_code" => "s999999" } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/name", "施設名"), a_string_including("rows/1/institution_code", "S000001"),
                                                a_string_including("rows/2/institution_code", "s999999"))

      plan = bulk_plan(ctx, study, [ { "site" => "07", "institution_code" => auto }, { "name" => { "ja" => "架空南病院" } } ])
      expect(plan.errors).to be_empty
      expect(plan.summary).to include("add" => 1, "unchanged" => 1)
      expect(messages(plan, :warnings)).to contain_exactly(a_string_including("rows/1/name", "架空南病院", "07"))
    end

    it "医療機関コードは試験の中で一意（別の試験では使える）。ファイルの中の施設番号・医療機関コードの重複はエラー", urs: "URS-SITE-001" do
      apply_bulk!(ctx, study, [ { "site" => "08", "institution_code" => "1330000001", "name" => { "ja" => "架空北病院" } } ])
      plan = bulk_plan(ctx, study, [ { "site" => "09", "institution_code" => "1330000001", "name" => { "ja" => "架空北病院 別館" } } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/institution_code", "1330000001", "08"))
      other = create_study!
      expect(bulk_plan(web_ctx(site_manager!(other)), other, [ { "institution_code" => "1330000001", "name" => { "ja" => "架空北病院" } } ]).errors)
        .to be_empty

      plan = bulk_plan(ctx, study, [ { "site" => "10", "name" => { "ja" => "A" } }, { "site" => "10", "name" => { "ja" => "B" } },
                                     { "site" => "13", "institution_code" => "1330000003", "name" => { "ja" => "C" } },
                                     { "institution_code" => "1330000003", "name" => { "ja" => "D" } } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/1/site"), a_string_including("rows/3/institution_code"))
    end

    it "状態の変更は遷移と条件を確かめる。新しい施設は同じ取り込みで登録中にできない（責任医師を先に）", urs: %w[URS-SITE-002 URS-SITE-004] do
      plan = bulk_plan(ctx, study, [ { "site" => "15", "name" => { "ja" => "架空病院 15" }, "status" => "enrolling",
                                       "irb_approved" => true, "head_approved" => true, "contract_signed" => true } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/status", "責任医師", "ユーザーの一括登録"))
      plan = bulk_plan(ctx, study, [ { "site" => "15", "name" => { "ja" => "架空病院 15" }, "status" => "enrollment_closed" } ])
      expect(messages(plan)).to contain_exactly(a_string_including("準備中 から 登録終了"))

      apply_bulk!(ctx, study, [ { "site" => "15", "name" => { "ja" => "架空病院 15" } } ])
      ss = study_site(study, "15")
      plan = bulk_plan(ctx, study, [ { "site" => "15", "status" => "enrolling" } ])
      expect(messages(plan)).to contain_exactly(a_string_including("審査委員会の承認の確認", "実施医療機関の長の許可の確認", "契約の確認",
                                                                   "責任医師"))

      pi!(study, ss.site_id)
      rows = [ { "site" => "15", "status" => "enrolling", "irb_approved" => true, "head_approved" => true, "contract_signed" => true } ]
      expect(kinds(bulk_plan(ctx, study, rows))).to eq(%w[change status])
      apply_bulk!(ctx, study, rows)
      expect(study_site(study, "15")).to have_attributes(status: "enrolling", irb_approved: true, head_approved: true, contract_signed: true)
    end

    it "GCP 非適用も新しい施設は同じ取り込みで登録中にできない（責任医師を先に。2026-12-16 の決定）。責任医師の後は契約日なしで登録中にでき、" \
       "順は追加 → 属性 → 状態", urs: %w[URS-SITE-002 URS-SITE-004] do
      registry = create_study!(category: "non_gcp")
      mgr = web_ctx(site_manager!(registry))
      rows = [ { "site" => "R01", "name" => { "ja" => "架空クリニック" }, "status" => "enrolling", "irb_approved" => true },
               { "site" => "R02", "name" => { "ja" => "架空医院" } } ]
      plan = bulk_plan(mgr, registry, rows)
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/status", "責任医師", "ユーザーの一括登録"))
      expect(messages(plan).first).not_to include("契約の確認")

      apply_bulk!(mgr, registry, rows.map { _1.except("status") })
      pi!(registry, study_site(registry, "R01").site_id)
      rows = [ { "site" => "R03", "name" => { "ja" => "架空診療所" } },
               { "site" => "R01", "status" => "enrolling", "head_approved" => true } ]
      plan = bulk_plan(mgr, registry, rows)
      expect(kinds(plan)).to eq(%w[add change status])
      expect(plan.summary).to eq("add" => 1, "change" => 1, "status" => 1, "unchanged" => 0)
      apply_bulk!(mgr, registry, rows)
      expect(study_site(registry, "R01")).to have_attributes(status: "enrolling", contract_signed: false, head_approved: true)
      expect(study_site(registry, "R02").status).to eq("pending")
    end

    it "空欄は変えない・変わらない行は unchanged・終了と中止した施設は変えられない・形式の誤りはエラー", urs: "URS-SITE-003" do
      apply_bulk!(ctx, study, [ { "site" => "16", "name" => { "ja" => "架空病院 16" }, "irb_approved" => true } ])
      plan = bulk_plan(ctx, study, [ { "site" => "16", "irb_approved" => "", "head_approved" => nil, "contract_signed" => false,
                                       "timezone" => "Asia/Tokyo" } ])
      expect(plan.errors).to be_empty
      expect(plan.changes).to be_empty
      expect(plan.summary["unchanged"]).to eq(1)
      expect(plan).not_to be_applicable

      apply_bulk!(ctx, study, [ { "site" => "16", "status" => "cancelled" } ], reason: "中止の連絡（テスト）")
      plan = bulk_plan(ctx, study, [ { "site" => "16", "head_approved" => true } ])
      expect(messages(plan)).to contain_exactly(a_string_including("中止", "準備中に戻して"))

      checks = { "irb_approved" => true, "head_approved" => true, "contract_signed" => true }
      apply_bulk!(ctx, study, [ { "site" => "22", "name" => { "ja" => "架空病院 22" }, **checks } ])
      pi!(study, study_site(study, "22").site_id)
      %w[enrolling enrollment_closed closed].each { apply_bulk!(ctx, study, [ { "site" => "22", "status" => _1 } ], reason: "終了の連絡（テスト）") }
      plan = bulk_plan(ctx, study, [ { "site" => "22", "timezone" => "UTC" } ])
      expect(messages(plan)).to contain_exactly(a_string_including("終了"))

      plan = bulk_plan(ctx, study, [ { "site" => "17", "name" => { "ja" => "X" }, "irb_approved" => "TRUE" },
                                     { "site" => "s-1", "name" => { "ja" => "Y" } }, { "site" => "18", "status" => "open" },
                                     { "site" => "19", "name" => { "ja" => "Z" }, "timezone" => "Mars/Base" },
                                     { "site" => "20", "contract_signed" => 1 }, { "site" => "21", "colour" => "red" } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/irb_approved", "TRUE"), a_string_including("rows/1/site"),
                                                a_string_including("rows/2/status"), a_string_including("rows/3/timezone"),
                                                a_string_including("rows/4/contract_signed"), a_string_including("rows/5", "colour"))
    end

    it "行は 1〜500 行", urs: "URS-SITE-003" do
      expect(messages(bulk_plan(ctx, study, []))).to contain_exactly(a_string_including("rows"))
      rows = Array.new(501) { { "site" => format("%03d", _1) } }
      expect(messages(bulk_plan(ctx, study, rows))).to contain_exactly(a_string_including("500"))
    end
  end

  describe "適用" do
    it "確かめた後に他の人が施設を変えていれば（lock_version の不一致）STALE_OBJECT で全体を取り消す", urs: "URS-SITE-003" do
      apply_bulk!(ctx, study, [ { "site" => "30", "name" => { "ja" => "架空病院 30" } } ])
      rows = [ { "site" => "30", "irb_approved" => true }, { "site" => "31", "name" => { "ja" => "架空病院 31" } } ]
      digest = bulk_plan(ctx, study, rows).digest
      ss = study_site(study, "30")
      other = Sites::UpdateStudySite.call(web_ctx(site_manager!(study)), study: study.id, study_site: ss.id, lock_version: ss.lock_version,
                                                                        attrs: { site_code: "30", irb_approved: false, contract_signed: false,
                                                                                 timezone: "Asia/Seoul" })
      expect(other).to be_success

      result = apply_bulk(ctx, study, rows, digest:)
      expect(result.code).to eq(:STALE_OBJECT)
      expect(study_site(study, "31")).to be_nil
      expect(study_site(study, "30").irb_approved).to be(false)
    end

    it "Writer は計算したときの lock_version と違えば STALE_OBJECT（普段は lock_study! で計算と書き込みを直列にしている）", urs: "URS-SITE-003" do
      apply_bulk!(ctx, study, [ { "site" => "32", "name" => { "ja" => "架空病院 32" } } ])
      plan = bulk_plan(ctx, study, [ { "site" => "32", "irb_approved" => true } ])
      ss = study_site(study, "32")
      expect(Sites::UpdateStudySite.call(web_ctx(site_manager!(study)), study: study.id, study_site: ss.id, lock_version: ss.lock_version,
                                                                       attrs: { site_code: "32", head_approved: true, timezone: "Asia/Tokyo" }))
        .to be_success
      expect do
        Db::Scope.write(ctx, studies: [ study.id ]) { Sites::Writer.apply!(plan, reason: SiteHelpers::REASON) }
      end.to raise_error(ServiceError) { expect(_1.code).to eq(:STALE_OBJECT) }
      expect(study_site(study, "32")).to have_attributes(irb_approved: false, head_approved: true)
    end

    it "エラー・変更なしは適用できない。site.manage がなければ PERMISSION_DENIED", urs: "URS-SITE-003" do
      expect(apply_bulk(ctx, study, [ { "site" => "40" } ]).code).to eq(:INVALID_INPUT)
      reader = site_manager!(study, permissions: %w[study.read])
      expect(apply_bulk(web_ctx(reader), study, [ { "site" => "40", "name" => { "ja" => "架空" } } ], digest: "sha256:#{'0' * 64}").code)
        .to eq(:PERMISSION_DENIED)
    end

    it "行ごとの記録と site_bulk.apply を同じトランザクションで残す。追加の記録に施設名と医療機関コード", urs: "URS-SITE-003" do
      ctx2 = web_ctx(manager)
      apply_bulk!(ctx2, study, [ { "site" => "50", "institution_code" => "1350000001", "name" => { "ja" => "架空病院 50" } } ],
                  source: { "kind" => "xlsx", "file_name" => "sites.xlsx", "file_sha256" => "ab" * 32 })
      events = audit_events(study.id, request_id: ctx2.request_id)
      expect(events.map(&:action)).to eq(%w[study_site.add site_bulk.apply])
      expect(events.first.new_value).to include("site_code" => "50", "institution_code" => "1350000001", "name_ja" => "架空病院 50")
      expect(events.last.new_value).to include("summary" => include("add" => 1), "kind" => "xlsx",
                                               "file_name" => "sites.xlsx", "file_sha256" => "ab" * 32)
      expect(audit_events(Study::GLOBAL_ID, request_id: ctx2.request_id)).to be_empty
    end
  end
end
