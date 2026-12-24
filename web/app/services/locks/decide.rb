# frozen_string_literal: true

module Locks
  # ロックの解除の申請の承認・却下（DS-10 6.3。URS-LCK-004）。試験全体の form.unlock_approve、申請者と別の人、コメントが必須。
  # 承認すればロックが外れる。条件と監査証跡 data.unlock_approve・data.unlock_reject は DB（lock_release_decide）。申請した人にメール
  #
  #   Locks::Decide.call(ctx, study:, request:, approve: true, comment: "確認しました")
  class Decide < ApplicationService
    COMMENT_MIN = 2
    REQUEST_SQL = <<~SQL.squish
      SELECT r.requested_by, l.scope FROM data_lock_releases r JOIN data_locks l ON l.study_id = r.study_id AND l.id = r.lock_id
       WHERE r.study_id = $1 AND r.id = $2
    SQL

    def initialize(ctx, study:, request:, approve:, comment:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @request_id = Integer(request.to_s, exception: false)
      @approve = ActiveModel::Type::Boolean.new.cast(approve)
      @comment = comment.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true

    def authorize!
      raise ServiceError.new(:PERMISSION_DENIED) unless Db::Scope.read(ctx, studies: [ @study_id ]) do
        Sites::Visibility.all_sites?(ctx, @study_id, "form.unlock_approve")
      end
    end

    def validate!
      raise ServiceError.new(:NOT_FOUND) unless @request_id
      raise ServiceError.new(:INVALID_INPUT) if @approve.nil?
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("locks.errors.comment_required")) if @comment.length < COMMENT_MIN
    end

    def perform
      conn = ApplicationRecord.lease_connection
      requested_by, scope = conn.select_rows(REQUEST_SQL, "Locks", [ @study_id, @request_id ]).first || raise(ServiceError.new(:NOT_FOUND))
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("locks.errors.own_request")) if requested_by.to_i == ctx.actor.id

      conn.select_value("SELECT lock_release_decide($1, $2, $3, $4)::text", "Locks", [ @study_id, @request_id, @approve, @comment ])
      Notice.queue_decided(@study_id, requester_id: requested_by.to_i, scope:, approve: @approve, by: ctx.actor.display_name)
      @approve
    end

    # ロックが外れたら、公開の移行で自動計算をやり直さなかったフォームをやり直す（DS-11 8.3。ユーザーの決定 2026-12-11）
    def after_commit(approved) = (::Release::RecomputeJob.perform_later(@study_id, "unlock") if approved)
  end
end
