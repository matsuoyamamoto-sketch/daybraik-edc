# frozen_string_literal: true

module Release
  # 公開の申請の却下（DS-11 7.2）。本番の画面・人、試験全体の release.approve、理由 5〜1000 文字。職務分離はかけない
  # （作成者が自分の申請を止めることは妨げない）。申請の決定と監査証跡 release.reject は DB の関数 release_reject。
  # コミットの後に UAT に結果の知らせを送る（Release::SendResult。送れなくても却下はそのまま。申請の画面から送り直す）
  #
  #   Release::Reject.call(ctx, study:, request:, comment:)
  class Reject < ApplicationService
    SQL = "SELECT 1 FROM release_reject($1, $2, $3)" # 戻り値のない関数（void）

    def initialize(ctx, study:, request:, comment:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @request_id = Integer(request.to_s, exception: false)
      @comment = comment.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = Access::Policy.authorize!(ctx, "release.approve", study: @study_id)
    def audited_by_db? = true

    def validate!
      raise ServiceError.new(:NOT_FOUND) unless @request_id
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("change_requests.errors.comment_required")) unless (5..1000).cover?(@comment.length)
    end

    def perform
      ChangeRequest.find_by(study_id: @study_id, id: @request_id, kind: "publish") or raise ServiceError.new(:NOT_FOUND)
      ApplicationRecord.lease_connection.select_value(SQL, "Release", [ @study_id, @request_id, @comment ])
      @request_id
    end

    def after_commit(request_id)
      notice = SendResult.call(ctx, study: @study_id, request: request_id)
      Rails.logger.error("[release] CR-#{request_id} の却下の結果の知らせを送れませんでした: #{notice.message}") unless notice.success?
    end
  end
end
