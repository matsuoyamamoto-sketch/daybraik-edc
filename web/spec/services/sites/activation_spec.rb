# frozen_string_literal: true

require "rails_helper"

# 施設の登録開始の手続き（DS-04 4.1・4.2・4.4。2026-12-15・16 のユーザーの決定）: 登録開始の条件の確認の印（審査委員会の承認・
# 実施医療機関の長の許可・契約。日付は持たない）、GCP でない研究の責任医師、変更理由は登録再開・終了・中止だけ、
# 登録開始・登録終了・登録再開のメール（宛先は Visit のまとめメールと同じ。終了では送らない）
RSpec.describe "施設の登録開始の手続き" do
  let!(:study) { create_study! }
  let(:manager) { site_manager!(study) }
  let(:ctx) { web_ctx(manager) }

  def messages(plan, kind = :errors) = plan.public_send(kind).map { "#{_1.path} #{_1.message}" }

  def change_status(study, ss, to, ctx: self.ctx, reason: "架空の登録の手続き")
    ss = study_site(study, ss.site_code)
    Sites::ChangeStatus.call(ctx, study:, study_site: ss.id, lock_version: ss.lock_version, to:, reason:)
  end

  def update_site(study, ss, ctx: self.ctx, **attrs)
    ss = study_site(study, ss.site_code)
    Sites::UpdateStudySite.call(ctx, study:, study_site: ss.id, lock_version: ss.lock_version, attrs:)
  end

  def add_site!(study, code, ctx: self.ctx, **checks)
    apply_bulk!(ctx, study, [ { "site" => code, "name" => { "ja" => "架空病院 #{code}" }, **checks.transform_keys(&:to_s) } ],
                reason: nil)
    study_site(study, code)
  end

  ALL = { irb_approved: true, head_approved: true, contract_signed: true }.freeze

  describe "登録中にする条件（4.2）" do
    it "GCP は審査委員会の承認・実施医療機関の長の許可・契約の確認と責任医師が要る", urs: %w[URS-SITE-002 URS-SITE-004] do
      ss = add_site!(study, "01")
      expect(ss).to have_attributes(irb_approved: false, head_approved: false, contract_signed: false)
      result = change_status(study, ss, "enrolling")
      expect(result.code).to eq(:STATE_CONFLICT)
      expect(result.message).to include("審査委員会の承認の確認", "実施医療機関の長の許可の確認", "契約の確認", "責任医師")

      apply_bulk!(ctx, study, [ { "site" => "01", "irb_approved" => true, "contract_signed" => true } ], reason: nil)
      result = change_status(study, ss, "enrolling")
      expect(result.message).to include("実施医療機関の長の許可の確認", "責任医師")
      expect(result.message).not_to include("審査委員会の承認の確認", "契約の確認")

      expect(update_site(study, ss, head_approved: "true")).to be_success # 詳細の画面の値（文字列）も受け付ける
      pi!(study, ss.site_id)
      expect(change_status(study, ss, "enrolling", reason: nil)).to be_success
      expect(study_site(study, "01")).to have_attributes(status: "enrolling", head_approved: true)
    end

    it "GCP 非適用も承認・許可の確認と責任医師が要る。契約は要らない（2026-12-16 の決定）", urs: %w[URS-SITE-002 URS-SITE-004] do
      registry = create_study!(category: "non_gcp")
      mgr = web_ctx(site_manager!(registry))
      ss = add_site!(registry, "R01", ctx: mgr)
      result = change_status(registry, ss, "enrolling", ctx: mgr)
      expect(result.code).to eq(:STATE_CONFLICT)
      expect(result.message).to include("審査委員会の承認の確認", "実施医療機関の長の許可の確認", "責任医師")
      expect(result.message).not_to include("契約の確認")

      apply_bulk!(mgr, registry, [ { "site" => "R01", "irb_approved" => true, "head_approved" => true } ], reason: nil)
      result = change_status(registry, ss, "enrolling", ctx: mgr)
      expect(result.message).to include("責任医師", "ユーザーの一括登録")
      pi!(registry, ss.site_id)
      expect(change_status(registry, ss, "enrolling", ctx: mgr)).to be_success
      expect(study_site(registry, "R01")).to have_attributes(status: "enrolling", contract_signed: false)
    end

    it "登録中・登録終了の間は確認を外せない。準備中なら外せる。印は真偽値だけ", urs: %w[URS-SITE-002 URS-SITE-004] do
      ss = add_site!(study, "02", **ALL)
      expect(update_site(study, ss, contract_signed: false)).to be_success # 準備中は外せる
      expect(update_site(study, ss, contract_signed: true)).to be_success
      pi!(study, ss.site_id)
      expect(change_status(study, ss, "enrolling")).to be_success

      result = update_site(study, ss, head_approved: false)
      expect(result.code).to eq(:STATE_CONFLICT)
      expect(result.message).to include("実施医療機関の長の許可の確認を外せません")
      expect(update_site(study, ss, timezone: "Asia/Seoul")).to be_success # ほかの属性は変えられる

      plan = bulk_plan(ctx, study, [ { "site" => "02", "irb_approved" => false } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/irb_approved", "審査委員会の承認の確認を外せません"))
      plan = bulk_plan(ctx, study, [ { "site" => "02", "status" => "enrollment_closed", "contract_signed" => false } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/contract_signed", "契約の確認を外せません"))
      plan = bulk_plan(ctx, study, [ { "site" => "02", "head_approved" => "2026-11-02" } ])
      expect(messages(plan)).to contain_exactly(a_string_including("rows/0/head_approved", "true・false"))
      expect(update_site(study, ss, head_approved: "済")).to have_attributes(code: :INVALID_INPUT, message: include("true・false"))

      expect(change_status(study, ss, "enrollment_closed")).to be_success
      expect(update_site(study, ss, irb_approved: false).code).to eq(:STATE_CONFLICT) # 登録終了も外せない
    end

    it "GCP 非適用の登録中の施設は、契約の確認を外せる", urs: "URS-SITE-004" do
      registry = create_study!(category: "non_gcp")
      mgr = web_ctx(site_manager!(registry))
      ss = add_site!(registry, "R02", ctx: mgr, **ALL)
      pi!(registry, ss.site_id)
      expect(change_status(registry, ss, "enrolling", ctx: mgr)).to be_success
      expect(update_site(registry, ss, ctx: mgr, contract_signed: false)).to be_success
      expect(bulk_plan(mgr, registry, [ { "site" => "R02", "contract_signed" => true } ]).errors).to be_empty
    end
  end

  describe "中止と、中止から準備中に戻す（4.1。2026-12-16 の決定）" do
    it "準備中から終了へは行けず中止にする。中止の間は読み取りだけで、一括でも準備中に戻す行だけ受け付ける。" \
       "戻すと元の属性のまま準備中になり、変えられる。施設番号・医療機関コードは中止の間も使ったまま", urs: %w[URS-SITE-002 URS-SITE-003] do
      ss = add_site!(study, "13", irb_approved: true, institution_code: "1310000013")
      expect(change_status(study, ss, "closed").code).to eq(:STATE_CONFLICT) # 準備中から終了へは行けない
      expect(change_status(study, ss, "cancelled")).to be_success
      result = update_site(study, ss, name_ja: "架空の別名")
      expect([ result.code, result.message ]).to eq([ :STATE_CONFLICT, I18n.t("sites.plan.cancelled", site: "13") ])
      expect(change_status(study, ss, "enrolling").code).to eq(:STATE_CONFLICT) # 戻す先は準備中だけ

      plan = bulk_plan(ctx, study, [ { "site" => "13", "name" => { "ja" => "架空の別名" }, "status" => "pending" } ])
      expect(plan.errors.map(&:message)).to eq([ I18n.t("sites.plan.cancelled", site: "13") ])
      code = study_site(study, "13").institution_code
      plan = bulk_plan(ctx, study, [ { "name" => { "ja" => "架空の新しい病院" }, "institution_code" => code } ])
      expect(plan.errors.map(&:message)).to eq([ I18n.t("sites.plan.institution_taken", value: code, site: "13") ])
      expect(bulk_plan(ctx, study, [ { "name" => { "ja" => "架空の新しい病院" } } ]).changes.first["site"]).to eq("014")

      rows = [ { "site" => "13", "status" => "pending" } ]
      plan = bulk_plan(ctx, study, rows)
      expect([ plan.errors, plan.reason_required? ]).to eq([ [], true ])
      expect(apply_bulk(ctx, study, rows, reason: "誤って中止にした")).to be_success
      expect(study_site(study, "13")).to have_attributes(status: "pending", irb_approved: true, name_ja: "架空病院 13")
      expect(update_site(study, ss, name_ja: "架空の別名")).to be_success
    end
  end

  describe "変更理由（4.1。2026-12-16 の決定: 登録再開・終了・中止だけ）" do
    it "追加・登録開始・登録終了・確認の印は理由なしで変えられ、登録再開・終了・中止は理由が要る", urs: %w[URS-SITE-002 URS-AUD-002] do
      ss = add_site!(study, "05", **ALL)
      pi!(study, ss.site_id)
      expect(audit_events(study.id).find { _1.action == "study_site.add" && _1.target_ref == "05" }.reason).to be_nil
      expect(update_site(study, ss, irb_approved: false)).to be_success
      expect(update_site(study, ss, irb_approved: true)).to be_success
      expect(change_status(study, ss, "enrolling", reason: nil)).to be_success
      expect(change_status(study, ss, "enrollment_closed", reason: "")).to be_success

      expect(change_status(study, ss, "enrolling", reason: nil).code).to eq(:REASON_REQUIRED) # 登録再開
      expect(change_status(study, ss, "enrolling", reason: "四文字だ").code).to eq(:REASON_REQUIRED)
      expect(change_status(study, ss, "enrolling", reason: "登録の再開の依頼")).to be_success
      expect(change_status(study, ss, "enrollment_closed", reason: nil)).to be_success
      expect(change_status(study, ss, "closed", reason: nil).code).to eq(:REASON_REQUIRED) # 終了
      expect(change_status(study, ss, "closed", reason: "試験の終了の手続き")).to be_success

      cancel = add_site!(study, "06")
      expect(change_status(study, cancel, "cancelled", reason: nil).code).to eq(:REASON_REQUIRED) # 中止
      expect(change_status(study, cancel, "cancelled", reason: "施設の参加の取りやめ")).to be_success
      expect(change_status(study, cancel, "pending", reason: nil).code).to eq(:REASON_REQUIRED) # 中止から戻す（2026-12-16）
      expect(change_status(study, cancel, "pending", reason: "誤って中止にした")).to be_success

      events = audit_events(study.id).select { _1.action == "study_site.status_change" }.map { [ _1.target_ref, _1.new_value["status"], _1.reason ] }
      expect(events).to eq([ [ "05", "enrolling", nil ], [ "05", "enrollment_closed", nil ], [ "05", "enrolling", "登録の再開の依頼" ],
                             [ "05", "enrollment_closed", nil ], [ "05", "closed", "試験の終了の手続き" ], [ "06", "cancelled", "施設の参加の取りやめ" ],
                             [ "06", "pending", "誤って中止にした" ] ])
      expect(audit_events(study.id).select { _1.action == "study_site.update" }.map(&:reason)).to all(be_nil)
    end

    it "条件が足りないときは、理由がなくても足りないものを示す", urs: "URS-SITE-002" do
      ss = add_site!(study, "07")
      expect(change_status(study, ss, "enrolling", reason: nil).code).to eq(:STATE_CONFLICT)
    end

    it "一括の取り込みは、登録再開・終了・中止の行があるときだけ理由が要る", urs: %w[URS-SITE-002 URS-SITE-003] do
      add_site!(study, "08", **ALL).then { pi!(study, _1.site_id) }
      add_site!(study, "09")
      rows = [ { "site" => "08", "status" => "enrolling" }, { "site" => "10", "name" => { "ja" => "架空病院 10" } } ]
      expect(bulk_plan(ctx, study, rows).reason_required?).to be(false)
      expect(apply_bulk(ctx, study, rows, reason: nil)).to be_success

      rows = [ { "site" => "08", "status" => "enrollment_closed" }, { "site" => "09", "status" => "cancelled" } ]
      plan = bulk_plan(ctx, study, rows)
      expect(plan.reason_required?).to be(true)
      expect(apply_bulk(ctx, study, rows, reason: nil).code).to eq(:REASON_REQUIRED)
      expect(study_site(study, "09").status).to eq("pending") # 何も書かない
      expect(apply_bulk(ctx, study, rows, reason: "中止と登録終了の連絡")).to be_success
      expect(audit_events(study.id).find { _1.action == "study_site.status_change" && _1.target_ref == "09" }.reason).to eq("中止と登録終了の連絡")

      expect(bulk_plan(ctx, study, [ { "site" => "08", "status" => "enrolling" } ]).reason_required?).to be(true) # 登録再開
    end
  end

  describe "登録開始・登録終了・登録再開のメール（4.4）" do
    let(:ss) { add_site!(study, "11", **ALL) }
    let(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.entry], site_scoped: true) }
    let!(:crc) do
      user = create_user!(locale: "en")
      grant!(user, crc_role, site_id: ss.site_id)
      user
    end
    let!(:pi) do # ロール PI（data.entry なし）。責任医師の条件も満たす
      user = create_user!
      grant!(user, create_role!(study, code: "PI", permissions: %w[study.read form.sign], site_scoped: true), site_id: ss.site_id)
      user
    end

    before do
      # 宛先にしない人: 全施設の付与で data.entry を持つ人、施設に限った付与で data.entry も PI のロールもない人、ほかの施設の人
      grant!(create_user!, create_role!(study, code: "CENTRAL", permissions: %w[study.read data.entry]))
      grant!(create_user!, create_role!(study, code: "MON", permissions: %w[study.read query.read], site_scoped: true), site_id: ss.site_id)
      other = add_site!(study, "12")
      grant!(create_user!, crc_role, site_id: other.site_id)
      sent_mails
      ActionMailer::Base.deliveries.clear
    end

    def mails!
      list = sent_mails
      ActionMailer::Base.deliveries.clear
      list
    end

    it "登録中・登録終了・登録再開で、その施設の data.entry の人と責任医師（ロール PI）にだけ、試験・施設・日時・リンクを送る", urs: "URS-SITE-002" do
      expect(change_status(study, ss, "enrolling")).to be_success
      mails = mails!
      expect(mails.map { _1[:to] }).to contain_exactly(crc.email, pi.email)
      ja = mails.find { _1[:to] == pi.email }
      expect(ja[:subject]).to eq("[EDC] 施設の登録開始のお知らせ（#{study.oid} 11 架空病院 11）")
      link = "#{Rails.application.routes.url_helpers.subjects_path(study.id)}?site=#{ss.id}"
      expect(ja[:body]).to include("試験 #{study.oid} の 11 架空病院 11 が登録中になりました", "Asia/Tokyo", link)
      expect(ja[:body]).not_to include("架空の登録の手続き") # 変更理由は書かない
      expect(mails.find { _1[:to] == crc.email }[:subject]).to eq("[EDC] Enrollment started at a site (#{study.oid} 11 架空病院 11)")

      # 一括の取り込み（Sites::Writer）でも送る
      apply_bulk!(ctx, study, [ { "site" => "11", "status" => "enrollment_closed" } ])
      mails = mails!
      expect(mails.map { _1[:to] }).to contain_exactly(crc.email, pi.email)
      expect(mails.find { _1[:to] == pi.email }[:body]).to include("症例の登録を終了しました", "入力・クエリへの回答・署名は続けられます")

      expect(change_status(study, ss, "enrolling")).to be_success
      reopened = mails!.find { _1[:to] == pi.email }
      expect(reopened[:subject]).to eq("[EDC] 施設の登録再開のお知らせ（#{study.oid} 11 架空病院 11）")
      expect(reopened[:body]).not_to include("架空の登録の手続き") # 理由のある登録再開でも、理由は書かない
    end

    it "終了・中止・中止から戻す（準備中へ）では送らない", urs: "URS-SITE-002" do
      expect(change_status(study, ss, "enrolling")).to be_success
      expect(change_status(study, ss, "enrollment_closed")).to be_success
      mails!
      expect(change_status(study, ss, "closed")).to be_success
      expect(change_status(study, study_site(study, "12"), "cancelled")).to be_success
      expect(change_status(study, study_site(study, "12"), "pending")).to be_success
      expect(mails!).to be_empty
    end

    it "取り消された処理のメールは送らない（コミットの後に送る）", urs: "URS-SITE-002" do
      ss # 施設を作ってから
      expect do
        Db::Scope.write(ctx, studies: [ study.id ]) do
          s = StudySite.lock.find_by!(study_id: study.id, site_code: "11")
          s.update!(status: "enrolling")
          Sites::Notice.queue_status(study, s, from: "pending", to: "enrolling")
          raise "架空の失敗"
        end
      end.to raise_error(RuntimeError, "架空の失敗")
      expect(mails!).to be_empty
      expect(study_site(study, "11").status).to eq("pending")
    end
  end
end
