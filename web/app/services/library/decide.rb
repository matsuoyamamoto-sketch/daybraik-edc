# frozen_string_literal: true

module Library
  # CRF ライブラリの承認・却下（DS-03 10.2）。登録した人とは別の人（DB のトリガが確かめる。SOD_VIOLATION）。
  # 却下は理由（5 文字以上）が必須。電子署名はしない（記録だけ）
  #
  #   Library::Decide.call(ctx, form:, decision: "approve" | "reject", comment: nil)
  class Decide < ApplicationService
    STATUS = { "approve" => "approved", "reject" => "rejected" }.freeze

    def initialize(ctx, form:, decision:, comment: nil)
      super(ctx)
      @form_id = Integer(form.respond_to?(:id) ? form.id : form, exception: false)
      @decision = decision.to_s
      @comment = comment.to_s.strip.presence
    end

    private

    def target_study_ids = []

    def authorize! = Access::Policy.authorize!(ctx, "library.manage")

    def validate!
      raise ServiceError.new(:INVALID_INPUT) unless STATUS.key?(@decision)
      raise ServiceError.new(:REASON_REQUIRED) if @decision == "reject" && @comment.to_s.length < 5
    end

    def perform
      form = LibraryForm.lock.find_by(id: @form_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("library.decide.not_draft")) unless form.status == "draft"
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("library.decide.own")) if form.registered_by == ctx.actor.id

      form.update!(status: STATUS.fetch(@decision), decision_comment: @comment)
      Audit.record(action: "library_form.#{@decision}", study: :global, target: form, target_ref: form.label,
                   old_value: { status: "draft" }, new_value: { status: form.status, content_sha256: form.content_sha256_hex },
                   reason: @comment)
      form
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("library.register.same_content"))
    end
  end
end
