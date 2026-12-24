# frozen_string_literal: true

module Queries
  module Drafts
    # query_draft_apply（DS-07 7.1、DS-08 6.3）: plan で受け付けた下書きを承認待ち（pending）で登録する。施設へはまだ出さない。
    # 同じトランザクションで mcp_plan_apply（DB が順に確かめて適用の印）→ plan の入力から判定し直し、plan の指紋と同じであること
    # （違えば STALE_OBJECT。MCP では PLAN_STALE）→ 下書きを入れる。経路・作成者・plan の ID・根拠の版は DB のトリガが確かめ、
    # 監査証跡 query_draft.create も書く
    #
    #   Queries::Drafts::Create.call(ctx, study:, plan:) { Mcp::PlanStore.apply!(…) }   # => Result(value: [QueryDraft, …])
    class Create < ApplicationService
      include Db::Connection

      INSERT_SQL = <<~SQL.squish
        INSERT INTO query_drafts (study_id, number, form_instance_id, group_oid, row_no, item_oid, text, reason, evidence,
                                  evidence_versions, related_check, priority)
        VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb, $8, $9::jsonb, $10::jsonb, $11, $12) RETURNING id
      SQL

      def initialize(ctx, study:, plan:)
        super(ctx)
        @study_id = Integer(study.respond_to?(:id) ? study.id : study)
        @plan = plan
      end

      private

      def target_study_ids = [ @study_id ]
      def authorize! = ::Access::Policy.authorize!(ctx, "query.draft", study: @study_id)
      def audited_by_db? = true

      def perform
        fresh = Plan.build(study: Study.find(@study_id), drafts: @plan.input["drafts"])
        raise ServiceError.new(:STALE_OBJECT) unless fresh.digest == @plan.base["plan_digest"]

        ids = fresh.accepted.map do |d|
          conn.select_value(INSERT_SQL, "Queries::Drafts", [
            @study_id, "qdr_#{ULID.generate}", d["form_instance_id"], d["group"], d["row"], d["item"], JSON.generate(d["text"]),
            d["reason"], JSON.generate(d["evidence"]), JSON.generate(d["evidence_versions"]), d["related_check"], d["priority"]
          ]).to_i
        end
        QueryDraft.where(study_id: @study_id, id: ids).order(:id).to_a
      end
    end
  end
end
