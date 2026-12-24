# frozen_string_literal: true

module ProtocolDocuments
  # 原本の取り下げ（DS-03 9 章）。行は消さず、日時・理由・取り下げた人を記録する（日時と人は DB のトリガが入れる）
  #
  #   ProtocolDocuments::Withdraw.call(ctx, study:, document:, reason:)
  class Withdraw < ApplicationService
    def initialize(ctx, study:, document:, reason:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @doc_id = Integer(document.respond_to?(:id) ? document.id : document, exception: false)
      @reason = reason.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "spec.define", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @reason.empty?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("protocol_documents.withdraw.reason_length")) unless @reason.length.between?(5, 1000)
    end

    def perform
      doc = ProtocolDocument.lock.find_by(id: @doc_id, study_id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("protocol_documents.withdraw.already")) if doc.withdrawn?

      # withdrawn_at・withdrawn_by は DB のトリガが入れる（検査制約を満たすため、仮の値を渡す）
      doc.update!(withdrawn_at: Time.current, withdrawn_by: ctx.actor.id, withdraw_reason: @reason)
      Audit.record(action: "protocol_document.withdraw", study: @study_id, target: doc,
                   target_ref: "#{doc.doc_kind}/#{doc.protocol_version}",
                   old_value: { withdrawn: false }, new_value: { withdrawn: true, file_name: doc.file_name, sha256: doc.sha256_hex },
                   reason: @reason)
      doc
    end
  end
end
