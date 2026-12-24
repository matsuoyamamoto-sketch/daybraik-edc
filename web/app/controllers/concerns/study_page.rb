# frozen_string_literal: true

# 試験の画面の共通（DS-03 11 章）: URL の試験 ID、権限の確かめ、版の名前（r3・u1・v1.0）からの版の取り出し
module StudyPage
  extend ActiveSupport::Concern

  private

  def study_id = Integer(params[:study_id], exception: false) || 0

  # 権限がなければ 404（試験に付与がない）か 403
  def require_study_permission(permission)
    Access::Policy.authorize!(request_ctx, permission, study: study_id)
    true
  rescue ServiceError => e
    head_denied(e.code)
    false
  end

  def can?(permission) = Access::Policy.allowed?(request_ctx, permission, study: study_id)

  # 施設に限らない付与か（試験のどの施設も見られる。DS-01 5.1）。CRF・試験設定の全体（spec のビューアー・割付と SDV の設定・
  # 書き出し・プレビュー）は、施設に限った付与の人（PI・分担医師・CRC）には見せない（DS-03 11 章。2026-12-14 のユーザーの決定）
  def study_wide?(permission = "study.read")
    @study_wide ||= {}
    return @study_wide[permission] if @study_wide.key?(permission)

    check = proc { Sites::Visibility.all_sites?(request_ctx, study_id, permission) }
    @study_wide[permission] = can?(permission) && (Db::Scope.active? ? check.call : Db::Scope.read(request_ctx, studies: [ study_id ], &check))
  end

  # 施設に限らない付与がなければ 403（付与がなければ require_study_permission と同じく 404 か 403）
  def require_study_wide(permission = "study.read")
    return false unless require_study_permission(permission)
    return true if study_wide?(permission)

    head(:forbidden)
    false
  end

  def find_version(label)
    case label.to_s
    when /\Ar([0-9]+)\z/ then StudyVersion.find_by(study_id:, kind: "draft", seq: Regexp.last_match(1).to_i)
    when /\Au([0-9]+)\z/ then StudyVersion.find_by(study_id:, kind: "uat", seq: Regexp.last_match(1).to_i)
    when /\Av[0-9]+\.[0-9]+\z/ then StudyVersion.find_by(study_id:, kind: "published", version_label: label)
    end
  end
end
