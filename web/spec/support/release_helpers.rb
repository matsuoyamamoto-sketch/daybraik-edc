# frozen_string_literal: true

# 公開（DS-11 5〜11 章）のテストの準備: 前提条件を満たす（AI 支援要素のレビュー・プロトコルの原本・UAT の試行）、受け取り箱を空にする、
# 本番の取り込みと承認。UAT と本番は同じテストの DB の同じ試験で、with_edc_env("production") で環境だけを替えて試す
module ReleaseHelpers
  # 公開の申請の前提条件（DS-11 5.1）を満たす。lead は LEAD_DM（spec.review）
  def release_ready!(study, dm, lead)
    uat = read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").order(seq: :desc).first }
    pending = read_scope(study) { SpecElementReviewStatus.where(study_id: study.id, version_id: uat.based_on_id, needs_review: true).exists? }
    if pending
      draft = read_scope(study) { StudyVersion.find_by!(study_id: study.id, id: uat.based_on_id) }
      call!(StudyBuild::RecordReview, web_ctx(lead), study:, revision: draft.seq, keys: :all)
    end
    pv = uat.spec_json.dig("study", "protocol", "version")
    documented = read_scope(study) do
      ProtocolDocument.where(study_id: study.id, doc_kind: "protocol", protocol_version: pv, scan_status: "clean", withdrawn_at: nil).exists?
    end
    unless documented
      call!(ProtocolDocuments::Upload, web_ctx(dm), study:, doc_kind: "protocol", protocol_version: pv, file_name: "p.pdf", bytes: "%PDF-1.7 x")
    end
    uat_trial!(study, dm)
    uat
  end

  def uat_trial!(study, dm)
    Db::Scope.write(web_ctx(dm), studies: [ study.id ]) do
      index = Checks::Engine.current_index(study.id)
      Checks::Trial.run!(study_id: study.id, subjects: [], checks: index.checks.select(&:active), index:, scope: {})
    end
  end

  def clear_release_inbox! = [ Release::Settings.inbox_root, Release::Settings.results_root ].each { FileUtils.rm_rf(_1) }

  def build_package!(user, study, note: "最初の公開（テスト）")
    result = Release::BuildPackage.call(web_ctx(user), study:, note:)
    raise "申請できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  def package_of(study, no) = read_scope(study) { ReleasePackage.find_by!(study_id: study.id, package_no: no) }

  def import_inbox! = with_edc_env("production") { Release::ImportPackage.run_inbox! }

  # 本番の鍵で署名した結果の知らせ（DS-11 9 章）を置く。同じ DB では本番の承認の後に UAT 側の公開版を作れない（本番の公開版と
  # 二重になる）ため、UAT 側の公開の記録は、本番で承認していないパッケージにこの知らせを置いて試す
  def put_result_notice!(study, no, decided_by:, as: :production, oid: study.oid, **body)
    body = { "format" => "edcres/1", "package" => no, "study" => { "oid" => study.oid }, "result" => "published", "label" => "v1.0",
             "decided_at" => "2026-12-13T09:00:00Z", "decided_by" => decided_by, "source" => "approve" }.merge(body.transform_keys(&:to_s)).compact
    text = EdcSpec::Jcs.dump(body)
    signature, key_id = Release::Signer.sign(text, as:)
    bytes = EdcSpec::Jcs.dump({ "format" => "edcres/1", "body" => text, "signature" => Base64.strict_encode64(signature), "key_id" => key_id })
    Release::ResultBox.put(oid, no, bytes)
  end

  def session_for(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))

  def approve(user, study, cr_id, password: EdcFactory::PASSWORD, login: user.login, comment: nil, session: session_for(user))
    with_edc_env("production") do
      Release::Approve.call(web_ctx(user), session:, study:, request: cr_id, login:, password:, comment:)
    end
  end
end

RSpec.configure do |config|
  config.include ReleaseHelpers
end
