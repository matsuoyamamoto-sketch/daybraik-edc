# frozen_string_literal: true

# 症例とデータ入力（DS-05）のテストの準備: 例の spec の試験を UAT に展開し、登録中の施設と施設の担当を用意する。
# UAT 展開は spec の roles を写し、試験に spec にないロールがあると拒むため、ロールは spec のもの（DM・CRC・PI など）を使う
module DataCaptureHelpers
  NOTE = "UAT 展開（テストの準備）"

  def spec_role(study, code) = setup_scope([ study.id ]) { Role.find_by!(study_id: study.id, code:) }

  # 展開の前に、未レビューの AI 支援要素（例の spec の AEIRR など）をデータマネジメント責任者がまとめて承認する（DS-03 決定 14）
  def deploy_uat!(user, study, draft, note: NOTE)
    review_all!(study, draft)
    result = Release::DeployUat.call(web_ctx(user), study:, draft:, note:)
    raise "展開できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  # 下書きの未レビューの AI 支援要素を、データマネジメント責任者（spec のロール LEAD_DM）がまとめて承認する。未レビューがなければ何もしない。
  # 承認した人の付与はすぐに取り消す（テストが作るデータマネジメント責任者へのメール・レビューの記録の確かめに混ざらないように）
  def review_all!(study, draft)
    seq = setup_scope([ study.id ]) do
      version = draft.is_a?(StudyVersion) ? draft : StudyVersion.find_by!(study_id: study.id, id: draft)
      version.seq if SpecElementReviewStatus.where(study_id: study.id, version_id: version.id, needs_review: true).exists?
    end
    return unless seq

    role = setup_scope([ study.id ]) { Role.find_by(study_id: study.id, code: "LEAD_DM") } ||
           create_role!(study, code: "LEAD_DM", permissions: %w[study.read spec.review]) # 展開で spec の権限になる
    lead = create_user!
    grant!(lead, role)
    result = StudyBuild::RecordReview.call(web_ctx(lead), study:, revision: seq, keys: :all, comment: "テストの準備")
    raise "レビューできません: #{result.code} #{result.message}" unless result.success?

    setup_scope([ study.id ]) do
      RoleAssignment.where(user_id: lead.id, study_id: study.id, revoked_at: nil)
                    .update_all(revoked_at: Time.current, revoked_by: User::SYSTEM_ID, revoke_reason: "テストの準備のレビューの後")
    end
  end

  # 例の spec の試験を作って UAT に展開する。[試験, DM, 下書き]。ブロックを渡すと spec（Hash）を変えてから取り込む
  def uat_study!(yaml: nil, &mutate)
    study = create_study!
    dm = builder!(study, permissions: %w[study.read spec.define release.request], code: "DM")
    yaml ||= sample_yaml(study.oid)
    yaml = mutate_yaml(yaml, &mutate) if mutate
    draft = apply_spec!(web_ctx(dm), study, yaml)
    deploy_uat!(dm, study, draft)
    [ study, dm, draft ]
  end

  # spec のロールを付与した利用者
  def staff!(study, code, site_id = nil)
    user = create_user!
    grant!(user, spec_role(study, code), site_id:)
    user
  end

  # 登録中の施設（責任医師つき）。試験の施設を返す
  def enrolling_site!(study, dm, code)
    ctx = web_ctx(dm)
    apply_bulk!(ctx, study, [ { "site" => code, "name" => { "ja" => "架空病院 #{code}" } } ])
    staff!(study, "PI", study_site(study, code).site_id)
    apply_bulk!(ctx, study, [ { "site" => code, "status" => "enrolling", "irb_approved" => true, "head_approved" => true,
                                "contract_signed" => true } ])
    drop_site_notices!
    study_site(study, code)
  end

  # 準備で施設を開いたときの知らせ（SitesMailer。DS-04 4.4）は、ほかのメールを数えるテストの邪魔をしないように、積んだジョブから捨てる
  def drop_site_notices!
    queue_adapter.enqueued_jobs.reject! { _1[:job] == MailJob && _1[:args].first == "SitesMailer" }
  end

  def call!(service, ctx, **args)
    result = service.call(ctx, **args)
    raise "#{service}: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  def register!(ctx, study, ss) = call!(Subjects::Register, ctx, study:, study_site: ss)

  def open_event!(ctx, study, subject, event_oid, **) = call!(Subjects::OpenEvent, ctx, study:, subject:, event_oid:, **)

  # 登録で開いた随時記録（種類が log の Visit。Subjects::Register が開く。2026-12-13）
  def log_event(study, subject, event_oid = "LOG")
    read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: subject.id, event_oid:, repeat_no: 1) }
  end

  def save_form(ctx, study, ei, form_oid, rows, lock_version: :current, **)
    lock_version = form_instance(study, ei, form_oid)&.lock_version if lock_version == :current
    DataCapture::SaveForm.call(ctx, study:, event_instance: ei, form_oid:, lock_version:, rows:, **)
  end

  def save_form!(ctx, study, ei, form_oid, rows, **)
    result = save_form(ctx, study, ei, form_oid, rows, **)
    raise "保存できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  def form_instance(study, ei, form_oid) = read_scope(study) { FormInstance.find_by(study_id: study.id, event_instance_id: ei.id, form_oid:) }

  def subject_of(study, subject) = read_scope(study) { Subject.find_by!(study_id: study.id, id: subject.id) }

  # 保存済みの値 { "GROUP.行.項目" => [value, state, source] }
  def stored_values(study, ei, form_oid)
    read_scope(study) do
      fi = FormInstance.find_by(study_id: study.id, event_instance_id: ei.id, form_oid:) or next({})
      ItemDatum.where(study_id: study.id, form_instance_id: fi.id).to_h { [ "#{_1.group_oid}.#{_1.row_no}.#{_1.item_oid}", [ _1.value, _1.state, _1.source ] ] }
    end
  end

  def v(value, reason: nil, not_done: false) = { "value" => value, "not_done" => not_done, "reason" => reason }.compact
end

RSpec.configure do |config|
  config.include DataCaptureHelpers
end
