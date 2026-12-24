# frozen_string_literal: true

module Queries
  module Drafts
    # 下書きの却下（DS-07 7.2）。画面・人・試験の query.approve_draft。理由（2 文字以上）は採用率の集計で見る（7.3）。
    # 経路と権限は DB のトリガも確かめ、監査証跡 query_draft.rejected を書く
    #
    #   Queries::Drafts::Reject.call(ctx, study:, draft:, reason: "根拠の読み違い")   # => Result(value: QueryDraft)
    class Reject < ApplicationService
      REASON_MIN = 2
      REASON_MAX = 2000
      UPDATE_SQL = <<~SQL.squish
        UPDATE query_drafts SET status = 'rejected', reject_reason = $3 WHERE study_id = $1 AND id = $2 AND status = 'pending' RETURNING id
      SQL

      def initialize(ctx, study:, draft:, reason:)
        super(ctx)
        @study_id = Integer(study.respond_to?(:id) ? study.id : study)
        @draft_id = Integer(draft.respond_to?(:id) ? draft.id : draft.to_s, exception: false)
        @reason = reason.to_s.strip
      end

      private

      def target_study_ids = [ @study_id ]
      def authorize! = ::Access::Policy.authorize!(ctx, "query.approve_draft", study: @study_id)
      def audited_by_db? = true

      def validate!
        raise ServiceError.new(:NOT_FOUND) if @draft_id.nil?
        return if @reason.length.between?(REASON_MIN, REASON_MAX)

        raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.drafts.errors.reject_reason", min: REASON_MIN, max: REASON_MAX))
      end

      def perform
        draft = QueryDraft.find_by(study_id: @study_id, id: @draft_id) or raise ServiceError.new(:NOT_FOUND)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("queries.drafts.errors.decided")) unless draft.pending?

        ApplicationRecord.lease_connection.select_value(UPDATE_SQL, "Queries::Drafts", [ @study_id, draft.id, @reason ])
        draft.reload
      end
    end
  end
end
