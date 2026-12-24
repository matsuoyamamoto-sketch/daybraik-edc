# frozen_string_literal: true

require "rails_helper"

# 公開（DS-11 5〜11 章）の Rails 側: 公開の申請（前提条件・パッケージの作成と署名・送付）、UAT での本番の結果の記録（本番の結果の
# 知らせの受け取りと、届かないときの手での記録）、本番の取り込み（署名の確認・重複・失敗）、承認（職務分離・再認証）と却下、
# 結果の知らせの送付、既存フォームの移行、自動計算のやり直し（移行の後・解除の後）、メール。
# UAT と本番は同じテストの DB の同じ試験で、with_edc_env("production") で環境だけを替える
RSpec.describe "公開（DS-11）" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] } # 定義の作成者・公開の申請者
  let(:lead) { staff!(study, "LEAD_DM") }
  let(:admin) { create_user!.tap { grant!(_1, create_global_role!(code: "UADM", permissions: %w[user.admin])) } }

  before { clear_release_inbox! }

  # 積まれたジョブを、積まれなくなるまで流す（移行のジョブが積む自動計算・チェック・メールも）
  def drain_jobs!(env: "production")
    with_edc_env(env) { 5.times { break if perform_enqueued_jobs.zero? } }
  end

  def versions(kind) = read_scope(study) { StudyVersion.where(study_id: study.id, kind:).order(:seq).to_a }

  def publish_request(cr_id) = read_scope(study) { ChangeRequest.find_by!(study_id: study.id, id: cr_id) }

  def migrations(version) = read_scope(study) { ReleaseMigration.where(study_id: study.id, version_id: version.id).order(:form_oid).to_a }

  def scr(subject) = read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: subject.id, event_oid: "SCR") }

  # 申請して送付し、本番に取り込む。[パッケージの値, 取り込みの Outcome]
  def request_and_import!(note: "最初の公開（テスト）")
    release_ready!(study, dm, lead)
    pkg = build_package!(dm, study, note:)
    outcome = import_inbox!.sole
    raise "取り込めません: #{outcome.message}" unless outcome.status == :imported

    [ pkg, outcome ]
  end

  # 公開する（申請・取り込み・承認・移行）。同じ DB の UAT 側には公開版を作らない（本番の公開版を UAT 側の基準にもする）ため、
  # 本番の結果の知らせは使わずに消し、UAT の結果は「却下・届かなかった」で閉じる（次のパッケージを作れるように）
  def publish!(note: "最初の公開（テスト）")
    pkg, outcome = request_and_import!(note:)
    result = approve(lead, study, outcome.change_request_id, comment: "内容を確かめた")
    raise "承認できません: #{result.code} #{result.message}" unless result.success?

    drain_jobs!
    FileUtils.rm_rf(Release::Settings.results_root)
    call!(Release::RecordResult, web_ctx(dm), study:, package_no: pkg[:package_no], confirm_package: pkg[:package_no], confirmed: true, result: "rejected",
                                              comment: "同じ DB で試すため UAT 側の公開版は作らない")
    result.value
  end

  describe "公開の申請（UAT）", urs: %w[URS-REL-002 URS-REL-004] do
    it "前提条件を満たさなければ申請できない。満たせば申請・署名・送付し、パッケージが受け取り箱に置かれる" do
      plan = read_scope(study) { Release::PlanProduction.build(study_id: study.id) }
      expect(plan.applicable?).to be(false)
      # AI 支援要素のレビューは UAT 展開の前提（DS-03 決定 14）なので、UAT 版のもとの下書きはいつもレビュー済み
      expect(plan.failed).to contain_exactly("protocol_document", "uat_trial")
      blocked = Release::BuildPackage.call(web_ctx(dm), study:, note: "最初の公開（テスト）")
      expect(blocked).to have_attributes(code: :STATE_CONFLICT)
      expect(blocked.details[:reason_code]).to eq("RELEASE_PRECONDITION")

      release_ready!(study, dm, lead)
      # テスト症例がなく評価 0 件の試行は、満たしているが注意を出す（申請は止めない。2026-12-23）
      ready = read_scope(study) { Release::PlanProduction.build(study_id: study.id) }
      expect(ready.applicable?).to be(true)
      expect(ready.cautions.map { [ _1["name"], ready.detail_text(_1) ] }).to match([ [ "uat_trial", a_string_starting_with("注意: ") ] ])
      expect(Release::BuildPackage.call(web_ctx(dm), study:, note: "短い").code).to eq(:INVALID_INPUT)
      expect(Release::BuildPackage.call(web_ctx(lead), study:, note: "最初の公開（テスト）").code).to eq(:PERMISSION_DENIED)
      stale = Release::BuildPackage.call(web_ctx(dm), study:, note: "最初の公開（テスト）", plan_digest: "0" * 64)
      expect(stale.code).to eq(:STALE_OBJECT)

      value = build_package!(dm, study)
      expect(value).to include(sent: true, expected_label: "v1.0")
      pkg = package_of(study, value[:package_no])
      expect(pkg).to be_sent
      expect(pkg.storage_key).to eq("incoming/#{study.oid}/#{value[:package_no]}.edcpkg")
      expect(Release::Inbox.pending).to eq([ pkg.storage_key ])

      files = Release::Package.parse(Release::Inbox.read(pkg.storage_key))
      expect(Release::Signer.verify(files.manifest_text, files.signature)).to eq(pkg.key_id)
      manifest = JSON.parse(files.manifest_text)
      expect(manifest).to include("package" => value[:package_no], "requested_by" => dm.login, "format" => "edcpkg/1")
      expect(manifest.dig("study", "oid")).to eq(study.oid)
      expect(Digest::SHA256.hexdigest(files.spec_yaml)).to eq(versions("uat").last.yaml_sha256.unpack1("H*"))
      expect(audit_events(study.id).map(&:action)).to include("release.package_build", "release.package_send")

      again = Release::BuildPackage.call(web_ctx(dm), study:, note: "もう一度の申請")
      expect(again.code).to eq(:STATE_CONFLICT) # 結果を記録していないパッケージがある
    end

    it "spec の study.protocol.sha256 と同じ使用可の原本がなければ前提条件を満たさない（protocol_get で渡した原本。2026-12-14）", urs: "URS-PRT-007" do
      bytes = "%PDF-1.7 渡した原本".b
      sha = Digest::SHA256.hexdigest(bytes)
      other, owner, = uat_study! { _1["study"]["protocol"]["sha256"] = sha }
      call!(ProtocolDocuments::Upload, web_ctx(owner), study: other, doc_kind: "protocol", protocol_version: "1.0", file_name: "p.pdf",
                                                       bytes: "%PDF-1.7 別の原本".b)
      plan = read_scope(other) { Release::PlanProduction.build(study_id: other.id) }
      pre = plan.preconditions.find { _1["name"] == "protocol_document" }
      expect(pre).to include("ok" => false, "detail" => include("registered" => true, "sha256" => sha))
      expect(plan.detail_text(pre)).to include(sha[0, 12])

      call!(ProtocolDocuments::Upload, web_ctx(owner), study: other, doc_kind: "protocol", protocol_version: "1.0", file_name: "p.docx",
                                                       bytes: "PK\x03\x04".b + "[Content_Types].xml word/document.xml".b)
      plan = read_scope(other) { Release::PlanProduction.build(study_id: other.id) }
      expect(plan.preconditions.find { _1["name"] == "protocol_document" }["ok"]).to be(false) # 同じ SHA-256 の原本はまだない
    end

    it "置けなかったら送付していないままにし、送付し直すと置く（同じ内容のファイルは置き直さない）" do
      release_ready!(study, dm, lead)
      allow(Release::Inbox).to receive(:put).and_raise(Release::Inbox::Error, "書けない")
      value = build_package!(dm, study)
      expect(value[:sent]).to be(false)
      expect(package_of(study, value[:package_no])).not_to be_sent

      allow(Release::Inbox).to receive(:put).and_call_original
      expect(Release::SendPackage.call(web_ctx(dm), study:, package_no: value[:package_no])).to be_success
      expect(package_of(study, value[:package_no])).to be_sent
      expect(Release::SendPackage.call(web_ctx(dm), study:, package_no: value[:package_no]).code).to eq(:STATE_CONFLICT)
    end

    it "本番の結果を UAT に記録する（確かめのパッケージ ID・版の番号・却下の理由）。公開なら UAT にも公開版ができる", urs: %w[URS-REL-006] do
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      record = ->(**args) { Release::RecordResult.call(web_ctx(dm), study:, package_no: no, confirm_package: no, confirmed: true, **args) }
      expect(record.call(result: "published").message).to include("版の番号")
      expect(Release::RecordResult.call(web_ctx(dm), study:, package_no: no, confirm_package: "pkg_x", confirmed: true, result: "published",
                                        label: "v1.0").code).to eq(:INVALID_INPUT)
      # 本番の申請の画面で確かめた印がなければ記録しない（段階 13 の確かめで、本番の承認の前に記録してしまうことが続いた）
      %w[0 false].push(nil).each do |confirmed|
        expect(record.call(result: "published", label: "v1.0", confirmed:))
          .to have_attributes(code: :INVALID_INPUT, message: I18n.t("release.errors.not_confirmed", locale: :ja))
      end
      expect(record.call(result: "rejected", comment: "x").code).to eq(:INVALID_INPUT)
      # UAT の画面の「v1.0（u1）」をそのまま写したとき（2026-12-11 の試行）
      mismatch = record.call(result: "published", label: "v1.0（u1）")
      expect(mismatch).to have_attributes(code: :INVALID_INPUT, message: include("「v1.0（u1）」", "公開版の番号"))
      expect(package_of(study, no).result).to be_nil

      published = record.call(result: "published", label: "v1.0")
      expect(published).to be_success
      expect(published.value).to have_attributes(kind: "published", version_label: "v1.0")
      expect(package_of(study, no)).to have_attributes(result: "published", result_label: "v1.0")
      expect(record.call(result: "rejected", comment: "二重の記録").code).to eq(:STATE_CONFLICT)
      plan = read_scope(study) { Release::PlanProduction.build(study_id: study.id) }
      expect(plan.published&.label).to eq("v1.0")
      expect(plan.expected_label).not_to eq("v1.0")
    end
  end

  describe "本番の結果の知らせ（9 章。2026-12-13）", urs: %w[URS-REL-004 URS-REL-006] do
    def notice_key(no) = Release::ResultBox.key_for(study.oid, no)
    def receive! = Release::ReceiveResults.run!
    def import_of(cr_id) = read_scope(study) { ReleaseImport.find_by!(study_id: study.id, change_request_id: cr_id) }

    def put_notice!(no, **) = put_result_notice!(study, no, decided_by: lead.login, **)

    it "却下すると本番が知らせを署名して置き、UAT のシステムが確かめて記録し、パッケージを送った人に知らせる" do
      pkg, outcome = request_and_import!
      cr_id = outcome.change_request_id
      with_edc_env("production") { call!(Release::Reject, web_ctx(lead), study:, request: cr_id, comment: "本番の施設の準備が終わっていない") }
      key = notice_key(pkg[:package_no])
      expect(Release::ResultBox.exist?(key)).to be(true)
      parsed = Release::ResultNotice.parse(Release::ResultBox.read(key))
      expect(Release::ResultNotice.verify(parsed)).to start_with("local:ecdsa-p256:")
      expect(Release::Signer.verify(parsed.body_text, parsed.signature)).to be_nil # UAT の鍵では確かめられない
      expect(parsed.body).to include("result" => "rejected", "source" => "reject", "decided_by" => lead.login,
                                     "comment" => "本番の施設の準備が終わっていない")
      import = import_of(cr_id)
      expect(import).to have_attributes(result_storage_key: key, result_sent_by: lead.id,
                                        result_sha256: Digest::SHA256.digest(parsed.body_text))
      expect(audit_events(study.id).map(&:action)).to include("release.result_send")
      again = with_edc_env("production") { Release::SendResult.call(web_ctx(lead), study:, request: cr_id) }
      expect(again).to be_success # 送付済みは何もしない
      expect(again.value).to be_nil

      ActionMailer::Base.deliveries.clear
      outcome = receive!.sole
      expect(outcome).to have_attributes(status: :recorded, result: "rejected", key: key.sub("incoming/", "processed/"))
      expect(package_of(study, pkg[:package_no])).to have_attributes(
        result: "rejected", result_source: "receipt", result_decided_by: lead.login, result_comment: "本番の施設の準備が終わっていない",
        result_receipt_sha256: Digest::SHA256.digest(parsed.body_text), result_key_id: Release::ResultNotice.verify(parsed)
      )
      audit = audit_events(study.id).select { _1.action == "release.package_result" }.last
      expect(audit.new_value).to include("source" => "receipt", "decided_by" => lead.login)
      drain_jobs!(env: "dev")
      mail = sent_mails.find { _1[:to] == dm.email }
      expect(mail[:subject]).to include("本番の結果", "却下")
      expect(mail[:body]).to include(pkg[:package_no], lead.login, "/release")
      expect(receive!).to eq([]) # 使ったものは processed にある

      # 次のパッケージを作れる（公開版がないため変更の有無は問わない）
      expect(build_package!(dm, study, note: "作り直し（テスト）")[:package_no]).not_to eq(pkg[:package_no])
    end

    it "承認すると公開の結果を知らせる。届いた公開の知らせで UAT 側の公開版を作る（版の番号は DB が照合する）" do
      pkg, outcome = request_and_import!
      result = approve(lead, study, outcome.change_request_id, comment: "内容を確かめた")
      expect(result).to be_success
      parsed = Release::ResultNotice.parse(Release::ResultBox.read(notice_key(pkg[:package_no])))
      expect(parsed.body).to include("result" => "published", "label" => "v1.0", "source" => "approve", "decided_by" => lead.login)
      expect(import_of(outcome.change_request_id).result_sent_at).to be_present
      FileUtils.rm_rf(Release::Settings.results_root) # 同じ DB では本番の公開版があるため、UAT 側は別のパッケージで試す
      drain_jobs!
      call!(Release::RecordResult, web_ctx(dm), study:, package_no: pkg[:package_no], confirm_package: pkg[:package_no], confirmed: true,
                                                result: "rejected", comment: "同じ DB で試すため UAT 側の公開版は作らない")

      clear_release_inbox!
      expect(read_scope(study) { StudyVersion.where(study_id: study.id, kind: "published").pluck(:version_label) }).to eq([ "v1.0" ])
      expect { build_package!(dm, study, note: "変更のない申請") }.to raise_error(/has_changes|公開版からの変更/) # 変更がなければ申請できない
    end

    it "UAT のパッケージに公開の知らせが届けば、UAT 側の公開版を作る" do
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      put_notice!(no, label: "v9.9")
      expect(receive!.sole).to have_attributes(status: :failed, message: include("v9.9"))
      expect(package_of(study, no).result).to be_nil

      Release::ResultBox.root.join("processed").then { FileUtils.rm_rf(_1) }
      FileUtils.rm_rf(Release::ResultBox.root.join("failed"))
      put_notice!(no)
      expect(receive!.sole).to have_attributes(status: :recorded, result: "published")
      expect(package_of(study, no)).to have_attributes(result: "published", result_label: "v1.0", result_source: "receipt")
      expect(read_scope(study) { StudyVersion.where(study_id: study.id, kind: "published").pluck(:version_label) }).to eq([ "v1.0" ])
      # 手での記録は記録済みのため拒む
      expect(Release::RecordResult.call(web_ctx(dm), study:, package_no: no, confirm_package: no, confirmed: true, result: "published",
                                        label: "v1.0").code).to eq(:STATE_CONFLICT)
    end

    it "本番の鍵でない署名・形の違い・置き場所の違い・ないパッケージは記録せず、failed に理由を置いて全体の管理者に知らせる" do
      admin
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      put_notice!(no, as: :uat) # UAT の鍵で署名した（本番が作ったものでない）
      expect(receive!.sole).to have_attributes(status: :failed, message: include("署名"))
      expect(File.read(Release::ResultBox.root.join("failed", study.oid, "#{no}.error.txt"))).to include("署名")
      expect(sent_mails.find { _1[:to] == admin.email }[:subject]).to include("本番の結果の知らせを記録できませんでした")

      Release::ResultBox.put(study.oid, no, "{\"format\":\"edcres/1\"}")
      FileUtils.rm_rf(Release::ResultBox.root.join("failed"))
      expect(receive!.sole).to have_attributes(status: :failed, message: include("形"))

      other = "pkg_#{ULID.generate}"
      put_notice!(other)
      expect(receive!.sole).to have_attributes(status: :failed, message: include(other))
      put_notice!("pkg_#{ULID.generate}", oid: "OTHER-1") # 本文の試験と置き場所が違う
      expect(receive!.sole).to have_attributes(status: :failed, message: include("置き場所"))
      expect(package_of(study, no).result).to be_nil

      # 却下の理由のない却下・取り込めなかったのに決めた人がある知らせは、作るときにも拒む
      expect { Release::ResultNotice.check_body!({ "format" => "edcres/1", "package" => no, "study" => { "oid" => study.oid }, "result" => "rejected",
                                                   "decided_at" => "2026-12-13T09:00:00Z", "decided_by" => lead.login, "source" => "reject" }) }
        .to raise_error(Release::ResultNotice::Invalid, /comment/)
      expect { Release::ResultNotice.check_body!({ "format" => "edcres/1", "package" => no, "study" => { "oid" => study.oid }, "result" => "rejected",
                                                   "comment" => "取り込めなかった", "decided_at" => "2026-12-13T09:00:00Z", "decided_by" => lead.login,
                                                   "source" => "import_failed" }) }
        .to raise_error(Release::ResultNotice::Invalid, /decided_by/)
    end

    it "届かないときに手で記録したものは、同じ結果の知らせなら何もせず、違えば知らせる。本番では受け取らない" do
      admin
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      call!(Release::RecordResult, web_ctx(dm), study:, package_no: no, confirm_package: no, confirmed: true, result: "rejected", comment: "本番に届かなかった")
      expect(package_of(study, no)).to have_attributes(result_source: "manual", result_decided_by: nil)
      put_notice!(no, result: "rejected", label: nil, comment: "本番で却下した", source: "reject")
      expect(receive!.sole).to have_attributes(status: :already)
      FileUtils.rm_rf(Release::ResultBox.root.join("processed"))
      put_notice!(no)
      expect(receive!.sole).to have_attributes(status: :failed, message: include("記録済み"))
      expect(package_of(study, no)).to have_attributes(result: "rejected", result_source: "manual")

      expect { with_edc_env("production") { Release::ReceiveResults.run! } }.to raise_error(ServiceError) { expect(_1.code).to eq(:PERMISSION_DENIED) }
    end

    it "署名を確かめたパッケージを取り込めなかったら、却下の知らせを送る（申請は作らない。決めた人はない）" do
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      expect(Release::ImportPackage.run_inbox!.sole.status).to eq(:failed) # UAT の DB は取り込みを拒む
      outcome = receive!.sole
      expect(outcome).to have_attributes(status: :recorded, result: "rejected")
      expect(package_of(study, no)).to have_attributes(result: "rejected", result_source: "receipt", result_decided_by: nil,
                                                       result_comment: include("本番で取り込めませんでした"))
    end

    it "結果の知らせを置けなくても決定はそのまま。送り直すと置いて記録し、置いてあれば置き直さない" do
      pkg, outcome = request_and_import!
      cr_id = outcome.change_request_id
      send = ->(user) { with_edc_env("production") { Release::SendResult.call(web_ctx(user), study:, request: cr_id) } }
      expect(send.call(lead)).to have_attributes(code: :STATE_CONFLICT, message: I18n.t("release.errors.not_decided", locale: :ja)) # 決まる前
      expect(Release::ResultBox.exist?(notice_key(pkg[:package_no]))).to be(false)
      allow(Release::ResultBox).to receive(:put).and_raise(Errno::EACCES)
      expect(with_edc_env("production") { Release::Reject.call(web_ctx(lead), study:, request: cr_id, comment: "本番の施設の準備が終わっていない") })
        .to be_success
      expect(import_of(cr_id).result_sent_at).to be_nil
      expect(send.call(lead)).to have_attributes(code: :STATE_CONFLICT, message: I18n.t("release.errors.result_send_failed", locale: :ja))
      allow(Release::ResultBox).to receive(:put).and_call_original
      # release.approve のない人は置けない（置いた知らせを UAT が記録してしまうため、置く前に断る）
      expect(send.call(dm).code).to eq(:PERMISSION_DENIED)
      expect(Release::ResultBox.exist?(notice_key(pkg[:package_no]))).to be(false)

      # 置いた後、記録の前に止まった（置いてあるものの値を記録する）
      cr = publish_request(cr_id)
      bytes, body_text, = Release::ResultNotice.build(Release::SendResult.body_for(cr, import_of(cr_id), study.oid))
      Release::ResultBox.put(study.oid, pkg[:package_no], bytes)
      expect(with_edc_env("production") { Release::SendResult.call(web_ctx(dm), study:, request: cr_id) }.code).to eq(:PERMISSION_DENIED)
      sent = with_edc_env("production") { Release::SendResult.call(web_ctx(lead), study:, request: cr_id) }
      expect(sent.value).to eq(notice_key(pkg[:package_no]))
      expect(import_of(cr_id).result_sha256).to eq(Digest::SHA256.digest(body_text))
    end
  end

  describe "移行できない変更", urs: %w[URS-REL-005] do
    # 不可の変更は、公開版がある試験では下書きにも入れられない（DS-03）。公開の承認の前に UAT に展開した改訂だけが該当する
    it "公開の承認の前に UAT に展開した不可の変更は、公開の後に申請させない（DB は取り込みで止める）" do
      pkg, outcome = request_and_import! # u1 の申請（本番で承認待ち）
      yaml = mutate_yaml(sample_yaml(study.oid)) { find_item(_1, "DM", "AGE")["unit"] = { "ja" => "か月", "en" => "months" } }
      base = read_scope(study) { StudyVersion.latest_draft(study.id) }
      draft = apply_spec!(web_ctx(dm), study, yaml, base: base.seq, reason: "年齢の単位の変更")
      deploy_uat!(dm, study, draft, note: "年齢の単位を変えた版") # 公開前なので展開できる（u2）
      expect(approve(lead, study, outcome.change_request_id)).to be_success # v1.0（u1）
      drain_jobs!
      call!(Release::RecordResult, web_ctx(dm), study:, package_no: pkg[:package_no], confirm_package: pkg[:package_no], confirmed: true, result: "rejected",
                                                comment: "同じ DB で試すため UAT 側の公開版は作らない")
      release_ready!(study, dm, lead)

      plan = read_scope(study) { Release::PlanProduction.build(study_id: study.id) }
      expect(plan).to have_attributes(applicable?: true, breaking?: true)
      result = Release::BuildPackage.call(web_ctx(dm), study:, note: "年齢の単位を変えた公開")
      expect(result.code).to eq(:STATE_CONFLICT)
      expect(result.details[:reason_code]).to eq("RELEASE_NOT_MIGRATABLE")
    end
  end

  describe "本番の取り込み", urs: %w[URS-REL-004 URS-REL-005] do
    it "署名を確かめて公開の申請を作り、承認する人にメールで知らせる。同じパッケージは 2 度取り込まない" do
      lead
      pkg, outcome = request_and_import!
      cr = publish_request(outcome.change_request_id)
      expect(cr).to have_attributes(kind: "publish", status: "pending")
      expect(outcome.key).to eq("processed/#{study.oid}/#{pkg[:package_no]}.edcpkg")
      mail = sent_mails.find { _1[:to] == lead.email }
      expect(mail[:subject]).to include("承認待ちの公開の申請", study.oid, "v1.0")
      expect(mail[:body]).to include(pkg[:package_no], dm.login, "/requests/#{cr.id}")
      expect(sent_mails.map { _1[:to] }).not_to include(dm.email) # 申請者は release.approve を持たない

      # 同じファイルをもう一度置いても取り込まない（processed に置いたまま）
      FileUtils.cp(Release::Inbox.path(outcome.key), Release::Inbox.root.join("incoming", study.oid, File.basename(outcome.key)))
      expect(import_inbox!.map(&:status)).to eq([ :duplicate ])
      expect(read_scope(study) { ChangeRequest.where(study_id: study.id, kind: "publish").count }).to eq(1)
    end

    it "署名が合わない・中身を変えた・試験のフォルダが違うものは取り込まず、failed に理由を置いて全体の管理者に知らせる" do
      admin
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      key = package_of(study, no).storage_key
      files = Release::Package.parse(Release::Inbox.read(key))
      tampered = files.manifest_text.sub(dm.login, "someone.else")
      FileUtils.rm(Release::Inbox.path(key))
      Release::Inbox.put(study.oid, no, Release::Package.build(**files.to_h, manifest_text: tampered))

      outcome = import_inbox!.sole
      expect(outcome).to have_attributes(status: :failed, key: "failed/#{study.oid}/#{no}.edcpkg")
      expect(outcome.message).to include("署名")
      expect(File.read(Release::Inbox.root.join("failed", study.oid, "#{no}.error.txt"))).to include("署名")
      mail = sent_mails.find { _1[:to] == admin.email }
      expect(mail[:subject]).to include("取り込めませんでした")
      expect(read_scope(study) { ChangeRequest.where(study_id: study.id, kind: "publish").count }).to eq(0)
      expect(Release::ResultBox.pending).to eq([]) # 署名を確かめられないものは、UAT に知らせない

      # 別の試験のフォルダに置かれた（OID が合わない）もの
      signature, _key_id = Release::Signer.sign(files.manifest_text)
      Release::Inbox.put("OTHER-1", "pkg_#{ULID.generate}", Release::Package.build(**files.to_h, signature:))
      expect(import_inbox!.sole).to have_attributes(status: :failed, message: include("置き場所", study.oid))
      expect(Release::ResultBox.pending).to eq([]) # 置き場所の違うものも知らせない
    end

    it "パッケージに本文の原本を入れ、本番の取り込みで登録する。違う原本は取り下げてから登録し、同じ原本は登録し直さない（2026-12-14）",
       urs: %w[URS-PRT-001 URS-REL-004 URS-PRT-007] do
      release_ready!(study, dm, lead)
      original = read_scope(study) { ProtocolDocument.current.find_by!(study_id: study.id, doc_kind: "protocol") }
      no = build_package!(dm, study)[:package_no]
      files = Release::Package.parse(Release::Inbox.read(package_of(study, no).storage_key))
      docs = JSON.parse(files.manifest_text).dig("protocol_document", "documents")
      expect(docs).to eq([ { "file_name" => original.file_name, "content_type" => original.content_type, "sha256" => original.sha256_hex,
                             "document_date" => nil } ])
      expect(files.protocols).to eq(original.sha256_hex => FileStore.read(original.storage_key))

      # 本番にある同じ版の違う原本（同じ DB で試すため、UAT の原本を取り下げて別のファイルを登録しておく）
      call!(ProtocolDocuments::Withdraw, web_ctx(dm), study:, document: original, reason: "本番の古い原本に見立てる")
      stale = call!(ProtocolDocuments::Upload, web_ctx(dm), study:, doc_kind: "protocol", protocol_version: original.protocol_version,
                                                            file_name: "old.pdf", bytes: "%PDF-1.7 本番の古い原本")
      expect(import_inbox!.sole.status).to eq(:imported)
      current = read_scope(study) { ProtocolDocument.current.where(study_id: study.id, doc_kind: "protocol").to_a }
      expect(current.map { [ _1.sha256_hex, _1.file_name, _1.scan_status, _1.uploaded_by ] })
        .to eq([ [ original.sha256_hex, original.file_name, "clean", User::SYSTEM_ID ] ])
      expect(FileStore.read(current.first.storage_key)).to eq(FileStore.read(original.storage_key))
      expect(read_scope(study) { ProtocolDocument.find(stale.id) }.withdraw_reason).to include(no)
      events = audit_events(study.id).last(3)
      expect(events.map(&:action)).to eq(%w[protocol_document.withdraw protocol_document.receive protocol_document.scan])
      expect(events[1].new_value).to include("package" => no, "sha256" => original.sha256_hex)
      expect(events[1].reason).to eq(no)

      # 同じ原本がもうあれば何もしない（次の公開で同じ版の原本を受け取ったとき）
      manifest = JSON.parse(files.manifest_text)
      received = Db::Scope.write(RequestContext.system, studies: [ study.id ]) do
        ProtocolDocuments::Receive.register(study_id: study.id, manifest:, protocols: files.protocols)
      end
      expect(received).to eq([])
    end

    it "原本が manifest と合わないパッケージは取り込まない（足りない・余分・形の違い）。原本も公開の申請も残さない", urs: "URS-PRT-007" do
      admin
      release_ready!(study, dm, lead)
      no = build_package!(dm, study)[:package_no]
      key = package_of(study, no).storage_key
      files = Release::Package.parse(Release::Inbox.read(key))
      original = read_scope(study) { ProtocolDocument.current.find_by!(study_id: study.id, doc_kind: "protocol") }
      call!(ProtocolDocuments::Withdraw, web_ctx(dm), study:, document: original, reason: "本番にない原本に見立てる")
      count = -> { read_scope(study) { ProtocolDocument.where(study_id: study.id).count } }
      before = count.call
      FileUtils.rm(Release::Inbox.path(key))
      Release::Inbox.put(study.oid, no, Release::Package.build(**files.to_h, protocols: {}))

      outcome = import_inbox!.sole
      expect(outcome).to have_attributes(status: :failed, message: include("原本", "missing"))
      expect(count.call).to eq(before)
      expect(read_scope(study) { ChangeRequest.where(study_id: study.id, kind: "publish").count }).to eq(0)

      extra = "%PDF-1.7 余分".b
      expect do
        ProtocolDocuments::Receive.check!("1.0", [], { Digest::SHA256.hexdigest(extra) => extra })
      end.to raise_error(Release::Package::Invalid, /extra/)
      doc = { "file_name" => "p.pdf", "content_type" => "application/pdf", "sha256" => original.sha256_hex, "document_date" => nil }
      bytes = { original.sha256_hex => "x" }
      [ [ "1.0", [ doc.merge("content_type" => "text/plain") ] ], [ "1.0", [ doc.merge("document_date" => "2026-02-30") ] ],
        [ "1.0", [ doc.merge("file_name" => "") ] ], [ "../1", [ doc ] ], [ "1.0", [ doc, doc ] ] ].each do |version, list|
        expect { ProtocolDocuments::Receive.check!(version, list, bytes) }.to raise_error(Release::Package::Invalid), list.inspect
      end
      expect { ProtocolDocuments::Receive.check!("1.0", [ doc.merge("document_date" => "2026-11-01") ], bytes) }.not_to raise_error
    end

    it "本番でだけ取り込める（UAT の DB は拒否する）" do
      release_ready!(study, dm, lead)
      build_package!(dm, study)
      outcome = Release::ImportPackage.run_inbox!.sole # 環境は dev（UAT と同じ側）
      expect(outcome.status).to eq(:failed)
    end

    # 段階 18（2026-12-19 のユーザーの決定）: 本番環境の試験は、本番環境の試験の作成の画面（STUDY_CREATOR）で作る
    describe "本番環境で作った試験（段階 18）" do
      # パッケージの manifest・spec.json を書き換え、UAT の鍵で署名し直して置き直す（取り込みの確かめの前の形を作る）
      def repack!(no, oid: study.oid)
        key = package_of(study, no).storage_key
        files = Release::Package.parse(Release::Inbox.read(key))
        manifest = JSON.parse(files.manifest_text)
        spec = JSON.parse(files.spec_json)
        yield manifest, spec
        json = EdcSpec::Jcs.dump(spec)
        manifest["files"]["spec.json"] = Digest::SHA256.hexdigest(json)
        text = EdcSpec::Jcs.dump(manifest)
        signature, _key_id = Release::Signer.sign(text)
        FileUtils.rm(Release::Inbox.path(key))
        Release::Inbox.put(oid, no, Release::Package.build(**files.to_h, manifest_text: text, signature:, spec_json: json))
      end

      it "本番環境にない試験は取り込まず、本番環境で作ってから申請し直すよう UAT にも知らせる", urs: "URS-REL-004" do
        admin
        release_ready!(study, dm, lead)
        no = build_package!(dm, study)[:package_no]
        repack!(no, oid: "NEWSTUDY-1") { |manifest, _spec| manifest["study"]["oid"] = "NEWSTUDY-1" }

        outcome = import_inbox!.sole
        expect(outcome).to have_attributes(status: :failed, key: "failed/NEWSTUDY-1/#{no}.edcpkg",
                                           message: I18n.t("release.import.no_study", oid: "NEWSTUDY-1"))
        expect(outcome.message).to include("本番環境で試験を作って", "試験の作成（本番環境）", "UAT で申請し直して")
        expect(Release::ResultBox.pending.size).to eq(1) # 署名を確かめたパッケージなので、取り込めなかった理由を UAT に返す
      end

      it "spec の規制の区分・盲検化が本番環境の試験と違えば取り込まない（公開の申請も取り込みの記録も残さない）", urs: "URS-REL-004" do
        admin
        release_ready!(study, dm, lead)
        no = build_package!(dm, study)[:package_no]
        repack!(no) { |_manifest, spec| spec["study"]["blinding"] = "open" }

        outcome = import_inbox!.sole
        expect(outcome).to have_attributes(status: :failed, key: "failed/#{study.oid}/#{no}.edcpkg")
        expect(outcome.message).to eq(I18n.t("release.import.attribute_mismatch", oid: study.oid, name: "盲検化",
                                                                                  spec: I18n.t("studies.blindings.open"),
                                                                                  study: I18n.t("studies.blindings.double")))
        expect(read_scope(study) { [ ChangeRequest.where(study_id: study.id, kind: "publish").count, ReleaseImport.where(study_id: study.id).count ] })
          .to eq([ 0, 0 ])
        expect(Release::ResultBox.pending.size).to eq(1)
        expect(sent_mails.find { _1[:to] == admin.email }[:subject]).to include("取り込めませんでした")

        # 規制の区分も確かめる。同じ値なら通す
        check = ->(changes) { read_scope(study) { Release::ImportPackage.check_study!(study.id, JSON.generate({ "study" => changes })) } }
        expect { check.call({ "regulatory_category" => "non_gcp", "blinding" => "double_blind" }) }
          .to raise_error(Release::ImportPackage::Rejected, I18n.t("release.import.attribute_mismatch", oid: study.oid, name: "規制の区分",
                                                                                                         spec: I18n.t("studies.categories.non_gcp"),
                                                                                                         study: I18n.t("studies.categories.gcp")))
        expect { check.call({ "regulatory_category" => "gcp", "blinding" => "double_blind" }) }.not_to raise_error
      end
    end
  end

  describe "承認と却下（本番）", urs: %w[URS-REL-004 URS-ESG-001 URS-ESG-003] do
    it "申請者・作成者は承認できない。再認証が要る。承認すると公開版ができ、既存のフォームを付け替えて承認者に知らせる" do
      _pkg, outcome = request_and_import!
      cr_id = outcome.change_request_id
      dm_session = session_for(dm)
      expect(approve(dm, study, cr_id, session: dm_session).code).to eq(:PERMISSION_DENIED) # DM は release.approve を持たない
      expect(approve(lead, study, cr_id, password: "wrong-password").code).to eq(:REAUTH_REQUIRED)
      expect(versions("published")).to be_empty

      result = approve(lead, study, cr_id, comment: "影響を確かめた")
      expect(result).to be_success
      version = result.value
      expect(version).to have_attributes(kind: "published", version_label: "v1.0")
      expect(publish_request(cr_id).status).to eq("approved")
      approval = read_scope(study) { ReleaseApproval.find_by!(study_id: study.id, version_id: version.id) }
      expect(approval).to have_attributes(signer_id: lead.id, comment: "影響を確かめた")
      expect(enqueued_jobs.map { _1[:job] }).to include(Release::MigrateJob)

      drain_jobs!
      expect(migrations(version)).to all(have_attributes(status: "done"))
      mail = sent_mails.find { _1[:subject].include?("切り替えが終わりました") }
      expect(mail).to include(to: lead.email)
      expect(audit_events(study.id).map(&:action)).to include("release.import", "release.approve")
      expect(approve(lead, study, cr_id).code).to eq(:STATE_CONFLICT) # 決定済み
    end

    it "作成者を職務分離で拒む（作成者に release.approve があっても）" do
      _pkg, outcome = request_and_import!
      author_lead = dm
      grant!(author_lead, spec_role(study, "LEAD_DM"))
      result = approve(author_lead, study, outcome.change_request_id)
      expect(result.code).to eq(:SOD_VIOLATION)
    end

    it "却下には理由が要る。却下した申請は承認できない" do
      _pkg, outcome = request_and_import!
      cr_id = outcome.change_request_id
      reject = ->(comment) { with_edc_env("production") { Release::Reject.call(web_ctx(lead), study:, request: cr_id, comment:) } }
      expect(reject.call("x").code).to eq(:REASON_REQUIRED)
      expect(reject.call("本番の施設の準備が終わっていない")).to be_success
      expect(publish_request(cr_id).status).to eq("rejected")
      expect(approve(lead, study, cr_id).code).to eq(:STATE_CONFLICT)
      expect(audit_events(study.id).map(&:action)).to include("release.reject")
    end
  end

  describe "移行の後の自動計算のやり直し", urs: %w[URS-REL-005 URS-LCK-003] do
    let(:site) { enrolling_site!(study, dm, "11") }
    let(:crc) { staff!(study, "CRC", site.site_id) }
    let(:dm_staff) { staff!(study, "DM") }

    # 自動計算の式を変えた（recheck）下書きを UAT に展開する
    def deploy_recheck!
      yaml = mutate_yaml(sample_yaml(study.oid)) { find_item(_1, "DM", "AGE")["derivation"] = "age(DM.BRTHDAT, IC.DSSTDAT) + 1" }
      base = read_scope(study) { StudyVersion.latest_draft(study.id) }
      draft = apply_spec!(web_ctx(dm), study, yaml, base: base.seq, reason: "年齢の式の修正")
      deploy_uat!(dm, study, draft, note: "年齢の式を直した版")
    end

    def age(subject) = stored_values(study, scr(subject), "DM")["DM_MAIN.1.AGE"]

    it "recheck のフォームの自動計算をやり直し、フリーズ・ロック中のフォームは解除の承認の後にシステムがやり直す" do
      v1 = publish!
      deploy_recheck!
      s1, s2 = with_edc_env("production") { Array.new(2) { ready_subject!(study, site, crc, rand_event: false).first } }
      before = age(s1)
      expect(before[1..]).to eq(%w[value derived])
      fi2 = form_instance(study, scr(s2), "DM")
      expect(fi2.study_version_id).to eq(v1.id)
      lock_id = with_edc_env("production") do
        call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "form", target_id: fi2.id, level: "lock", reason: "固定する")
      end

      v2 = publish!(note: "年齢の式を直した公開")
      expect(form_instance(study, scr(s1), "DM").study_version_id).to eq(v2.id)
      expect(age(s1)).to eq([ (before[0].to_i + 1).to_s, "value", "derived" ])
      expect(age(s2)[0]).to eq(before[0]) # ロック中は書かない
      dm_migration = migrations(v2).find { _1.form_oid == "DM" }
      expect(dm_migration).to have_attributes(migration: "recheck", held_form_ids: [ fi2.id ])
      migrated = sent_mails.find { _1[:subject].include?("切り替えが終わりました") && _1[:subject].include?(v2.label) }
      expect(migrated[:body]).to include("フォーム: 1 件")
      change = audit_events(study.id).find { _1.action == "data.update" && _1.channel == "system" }
      expect(change&.reason).to include(v2.label) if change

      request_id = with_edc_env("production") do
        call!(Locks::Release, web_ctx(dm_staff), study:, lock: lock_id, reason: "年齢の式の修正を反映する", kind: :request)
      end
      with_edc_env("production") { call!(Locks::Decide, web_ctx(lead), study:, request: request_id, approve: true, comment: "反映してよい") }
      expect(enqueued_jobs.map { _1[:job] }).to include(Release::RecomputeJob)
      drain_jobs!
      expect(age(s2)).to eq([ (before[0].to_i + 1).to_s, "value", "derived" ])
    end

    it "解除の後のやり直しのジョブが消えても、毎晩の処理が拾い直す。済んでいれば何も書かない（OI-B29）" do
      publish!
      deploy_recheck!
      subject = with_edc_env("production") { ready_subject!(study, site, crc, rand_event: false).first }
      before = age(subject)[0].to_i
      form = form_instance(study, scr(subject), "DM")
      lock_id = with_edc_env("production") do
        call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "form", target_id: form.id, level: "freeze", reason: "固定する")
      end
      publish!(note: "年齢の式を直した公開")
      with_edc_env("production") do
        expect(Release::RecomputeJob.nightly!).to include(studies: 0, failed: 0) # 解除がまだない
        call!(Locks::Release, web_ctx(dm_staff), study:, lock: lock_id, reason: "式の修正を反映する", kind: :release)
        clear_enqueued_jobs # 再起動でジョブが消えた
        expect(age(subject)[0].to_i).to eq(before)
        expect(Release::RecomputeJob.nightly!).to eq(studies: 1, forms: 1, failed: 0)
        expect(age(subject)[0].to_i).to eq(before + 1)
        expect(Release::RecomputeJob.nightly!).to eq(studies: 1, forms: 0, failed: 0)
        expect(Release::RecomputeJob.nightly!(now: 8.days.from_now)).to include(studies: 0) # 7 日より前の解除は見ない
      end
    end

    it "移行のジョブが消えても、定期処理が続きを行う（OI-B22）" do
      publish!
      deploy_recheck!
      subject = with_edc_env("production") { ready_subject!(study, site, crc, rand_event: false).first }
      before = age(subject)[0].to_i
      _pkg, outcome = request_and_import!(note: "年齢の式を直した公開")
      version = approve(lead, study, outcome.change_request_id, comment: "内容を確かめた").value
      clear_enqueued_jobs # 再起動でジョブが消えた
      expect(migrations(version)).to include(have_attributes(form_oid: "DM", status: "pending"))
      with_edc_env("production") { expect(StalledWork.resume!).to include(migrations: 1, failed: 0) }
      expect(migrations(version)).to all(have_attributes(status: "done"))
      expect(age(subject)[0].to_i).to eq(before + 1)
    end

    it "付け替えの後、自動計算のやり直しの前に止まった移行を、定期処理が終わらせる（OI-B22）" do
      publish!
      deploy_recheck!
      subject = with_edc_env("production") { ready_subject!(study, site, crc, rand_event: false).first }
      before = age(subject)[0].to_i
      _pkg, outcome = request_and_import!(note: "年齢の式を直した公開")
      version = approve(lead, study, outcome.change_request_id, comment: "内容を確かめた").value
      clear_enqueued_jobs
      with_edc_env("production") do
        migrations(version).each { Release::Migrate.migrate_form(RequestContext.system, study.id, version.id, _1.form_oid) }
        expect(StalledWork.resume!).to include(migrations: 0) # 終わったばかりのものには手を出さない
        expect(age(subject)[0].to_i).to eq(before)
        expect(StalledWork.resume!(now: 1.hour.from_now)).to include(migrations: 1, failed: 0)
      end
      expect(age(subject)).to eq([ (before + 1).to_s, "value", "derived" ])
      kinds = read_scope(study) { ApplicationRecord.lease_connection.select_values("SELECT kind FROM check_runs WHERE study_version_id = $1", "spec", [ version.id ]) }
      expect(kinds).to eq(%w[publish_recheck])
      with_edc_env("production") { expect(StalledWork.resume!(now: 1.hour.from_now)).to include(migrations: 0) }
    end

    it "UAT 展開の後も、前の UAT 版から recheck のフォームをやり直す。2 回目は同じ値を書かない" do
      subject = ready_subject!(study, site, crc, rand_event: false).first
      before = age(subject)
      deploy_recheck!
      drain_jobs!(env: "dev")
      expect(age(subject)).to eq([ (before[0].to_i + 1).to_s, "value", "derived" ])

      summary = Release::Recompute.forms(study_id: study.id, form_instance_ids: [ form_instance(study, scr(subject), "DM").id ], reason: "やり直し")
      expect(summary).to have_attributes(forms: 1, changed_forms: 0, cells: 0) # 同じ値は書かない
    end

    # 移行はフリーズ・ロック中のフォームを除いてから呼ぶ。一覧を作った後にロックされたときのために、Recompute もその場で確かめる
    it "フリーズ・ロック中のフォームは、直接やり直しを呼んでも書かずに held に返す" do
      subject = ready_subject!(study, site, crc, rand_event: false).first
      before = age(subject)
      deploy_recheck! # 積まれたジョブは流さない
      fi = form_instance(study, scr(subject), "DM")
      call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "form", target_id: fi.id, level: "lock", reason: "固定する")

      summary = Release::Recompute.forms(study_id: study.id, form_instance_ids: [ fi.id ], reason: "やり直し")
      expect(summary).to have_attributes(forms: 1, changed_forms: 0, cells: 0, held: [ fi.id ])
      expect(age(subject)).to eq(before)
    end

    # 自動計算を後から足した項目には、前の版で人が入れた値（source が entry）が残る。次に画面で保存したときに計算される
    it "保存済みの値が入力（source が entry）の自動計算の項目は、書く値に入れずに数える" do
      subject = ready_subject!(study, site, crc, rand_event: false).first
      deploy_recheck! # 積まれたジョブは流さない（式が変わり、やり直せば値が変わる状態）
      ei = scr(subject)
      state = read_scope(study) { DataCapture::FormState.load(study_id: study.id, event_instance_id: ei.id, form_oid: "DM") }
      writes, skipped = read_scope(study) { Release::Recompute.changes(state) }
      expect([ writes.size, skipped ]).to eq([ 1, 0 ])

      state.rows["DM_MAIN"].first[:values]["AGE"][:source] = "entry"
      writes, skipped = read_scope(study) { Release::Recompute.changes(state) }
      expect([ writes, skipped ]).to eq([ [], 1 ])
    end

    it "経路 system は自動計算の項目のほかの値を書けない（DB が拒否する）" do
      subject = ready_subject!(study, site, crc, rand_event: false).first
      fi = form_instance(study, scr(subject), "DM")
      expect do
        Db::Scope.write(RequestContext.system, studies: [ study.id ]) do
          ApplicationRecord.lease_connection.select_value(
            "UPDATE item_data SET value = 'F', source = 'derived' WHERE study_id = $1 AND form_instance_id = $2 AND item_oid = 'SEX' RETURNING id",
            "spec", [ study.id, fi.id ]
          )
        end
      end.to raise_error(ActiveRecord::StatementInvalid)
    end
  end
end
