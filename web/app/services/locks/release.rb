# frozen_string_literal: true

module Locks
  # フリーズ・ロックの解除の操作（DS-10 6.3）。フリーズは form.lock を持つ人が理由を付けて解除する（kind: :release）。
  # ロックは申請（kind: :request。form.lock）し、試験全体の form.unlock_approve を持つ別の人が承認・却下する（Locks::Decide）。
  # 申請のときは承認する人に、決定のときは申請した人にメールで知らせる（ユーザーの決定 2026-12-09。本文に症例番号・臨床データを書かない）
  #
  #   Locks::Release.call(ctx, study:, lock:, reason:, kind: :release)   # フリーズの解除
  #   Locks::Release.call(ctx, study:, lock:, reason:, kind: :request)   # ロックの解除の申請 => Result(value: 申請の ID)
  class Release < ApplicationService
    REASON_MIN = 2
    LOCK_SQL = "SELECT scope, subject_id, form_instance_id, level, released_at FROM data_locks WHERE study_id = $1 AND id = $2"

    def initialize(ctx, study:, lock:, reason:, kind: :release)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @lock_id = Integer(lock.to_s, exception: false)
      @reason = reason.to_s.strip
      @kind = kind.to_sym
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true
    def authorize! = nil # 対象の施設で決まる（perform の中で確かめる）

    def validate!
      raise ServiceError.new(:INVALID_INPUT) unless %i[release request].include?(@kind)
      raise ServiceError.new(:NOT_FOUND) unless @lock_id
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("locks.errors.reason_required")) if @reason.length < REASON_MIN
    end

    def perform
      conn = ApplicationRecord.lease_connection
      scope, subject_id, form_instance_id, = conn.select_rows(LOCK_SQL, "Locks", [ @study_id, @lock_id ]).first || raise(ServiceError.new(:NOT_FOUND))
      target = Target.resolve(@study_id, scope, scope == "form" ? form_instance_id : subject_id) or raise ServiceError.new(:NOT_FOUND)
      Target.authorize!(ctx, @study_id, target)
      if @kind == :release
        conn.select_value("SELECT lock_release($1, $2, $3)::text", "Locks", [ @study_id, @lock_id, @reason ])
        @lock_id
      else
        id = conn.select_value("SELECT lock_release_request($1, $2, $3)", "Locks", [ @study_id, @lock_id, @reason ]).to_i
        Notice.queue_requested(@study_id, scope:, by: ctx.actor.display_name)
        id
      end
    end

    # フリーズが外れたら、公開の移行で自動計算をやり直さなかったフォームをやり直す（DS-11 8.3。ユーザーの決定 2026-12-11）
    def after_commit(_value) = (::Release::RecomputeJob.perform_later(@study_id, "unlock") if @kind == :release)
  end
end
