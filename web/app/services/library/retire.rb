# frozen_string_literal: true

module Library
  # CRF ライブラリの使用終了（DS-03 10.2）。承認済みだけ。理由が必須
  #
  #   Library::Retire.call(ctx, form:, reason:)
  class Retire < ApplicationService
    def initialize(ctx, form:, reason:)
      super(ctx)
      @form_id = Integer(form.respond_to?(:id) ? form.id : form, exception: false)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = []

    def authorize! = Access::Policy.authorize!(ctx, "library.manage")

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.length < 5
    end

    def perform
      form = LibraryForm.lock.find_by(id: @form_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("library.retire.not_approved")) unless form.status == "approved"

      # retired_by・retired_at は DB のトリガが入れる（検査制約を満たすため、仮の値を渡す）
      form.update!(status: "retired", retire_reason: @reason, retired_by: ctx.actor.id, retired_at: Time.current)
      Audit.record(action: "library_form.retire", study: :global, target: form, target_ref: form.label,
                   old_value: { status: "approved" }, new_value: { status: "retired" }, reason: @reason)
      form
    end
  end
end
