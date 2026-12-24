# frozen_string_literal: true

module StudyBuild
  # AI 生成要素のレビューの承認（DS-03 8.3）。画面・人だけ（DB の検査制約）。電子署名はしない（決定 2）
  #
  #   StudyBuild::RecordReview.call(ctx, study:, revision:, keys: ["check:EC.VS.004"], comment: nil)   # 要素ごと
  #   StudyBuild::RecordReview.call(ctx, study:, revision:, keys: :all)                                # まとめて
  #   # => Result(value: SpecReview)
  #
  # - 権限: 試験の spec.review。対象は最新の下書きの改訂（版の詳細の「AI の変更とレビュー」でレビューする）。
  # - 承認は要素ごと（2026-12-12 のユーザーの決定で決定 1 を変えた）。:all はその改訂の未レビューの要素すべて。キーとハッシュを記録する。
  #   自分が変更した要素も承認できる（決定 12。変更した人は unreviewed_authors に残り、画面に出す）。
  # - 差し戻しは StudyBuild::RejectElement（要素を「前」の内容に戻した改訂を作る。決定 13）
  class RecordReview < ApplicationService
    COMMENT_MAX = 1000

    def initialize(ctx, study:, revision:, keys: :all, comment: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @revision = Integer(revision, exception: false)
      @keys = keys == :all ? :all : Array(keys).map(&:to_s).uniq
      @comment = comment.to_s.strip.presence
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "spec.review", study: @study_id)

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.review.web_only")) unless ctx.channel == "web" && ctx.origin == "human"
      raise ServiceError.new(:NOT_FOUND) unless @revision
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.review.no_keys")) if @keys != :all && @keys.empty?
      return unless @comment.to_s.length > COMMENT_MAX

      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.review.comment_length", max: COMMENT_MAX))
    end

    def perform
      study = Study.find_by(id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      version = ReviewTarget.latest!(@study_id, @revision)
      pending = SpecElementReviewStatus.where(study_id: @study_id, version_id: version.id, needs_review: true).pluck(:element_key)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("study_build.review.nothing")) if pending.empty?

      keys = @keys == :all ? pending : @keys
      unknown = keys - pending
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("study_build.review.not_pending", keys: ListText.join(unknown, :comma))) if unknown.any?

      review = SpecReview.create!(study_id: @study_id, version_id: version.id, result: "approved", comment: @comment)
      ReviewTarget.insert_items!(review, version, keys)
      Audit.record(action: "spec_review.record", study:, target: version, target_ref: "#{study.oid}/r#{version.seq}",
                   new_value: { review_id: review.id, result: "approved", elements: keys, comment: @comment })
      review
    end
  end
end
