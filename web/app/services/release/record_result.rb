# frozen_string_literal: true

module Release
  # 本番の結果の記録（DS-11 9 章、決定 10）。本番の承認画面に出るパッケージ ID と版の番号を、UAT の画面で人が記録する。
  # 権限 release.request、画面・人だけ（DB が確かめる）。published なら UAT 側の公開版を作り、rejected（却下・不着）は
  # コメント 5 文字以上。記録は 1 回だけで取り消せないため、画面はパッケージ ID を打ち込ませて照合する（DB は番号を照合する）。
  # 本番で決まる前に記録してしまうことが段階 13 の確かめで続いたため、本番の申請の画面で結果を確かめたことの印（confirmed）も要る
  # （2026-12-13 のユーザーの選択）
  #
  #   Release::RecordResult.call(ctx, study:, package_no:, confirm_package:, confirmed: true, result: "published", label: "v1.0", comment: nil)
  #   # => Result(value: UAT 側の公開版（StudyVersion）か nil)
  class RecordResult < ApplicationService
    RESULTS = %w[published rejected].freeze
    SQL = "SELECT release_package_record_result($1, $2, $3, $4, $5)"

    def initialize(ctx, study:, package_no:, confirm_package:, confirmed:, result:, label: nil, comment: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @package_no = package_no.to_s
      @confirm = confirm_package.to_s.strip
      @confirmed = ActiveModel::Type::Boolean.new.cast(confirmed) == true
      @result = result.to_s
      @label = label.to_s.strip.presence
      @comment = comment.to_s.strip.presence
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = Access::Policy.authorize!(ctx, "release.request", study: @study_id)
    def audited_by_db? = true

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.result")) unless RESULTS.include?(@result)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.confirm_package")) unless @confirm == @package_no
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.not_confirmed")) unless @confirmed
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.label_required")) if @result == "published" && @label.nil?
      if @result == "rejected" && @comment.to_s.length < 5
        raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.reject_comment"))
      end
    end

    def perform
      pkg = ReleasePackage.find_by(study_id: @study_id, package_no: @package_no) or raise ServiceError.new(:NOT_FOUND)
      # DB も RELEASE_LABEL_MISMATCH で拒む。画面には、本番の画面の番号だけを入れることを示す
      if @result == "published" && @label != pkg.expected_label
        raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.label_mismatch", label: @label))
      end
      id = ApplicationRecord.lease_connection.select_value(SQL, "Release", [ @study_id, @package_no, @result, @label, @comment ])
      id && StudyVersion.find_by!(study_id: @study_id, id:)
    end
  end
end
