# frozen_string_literal: true

module ProtocolDocuments
  # 原本の検査結果の記録（DS-03 9 章）。システムの処理。1 回だけ（DB のトリガが 2 回目を拒む）
  #
  #   ProtocolDocuments::Scan.call(RequestContext.system, document:, study:, verdict: "clean" | "infected")
  #
  # 本番の検査（GuardDuty Malware Protection for S3）の結果は ScanResults（定期処理）が受け取る。
  # 開発・テストは登録の直後に clean にする（config.x.malware_scan = :stub）。
  class Scan < ApplicationService
    VERDICTS = %w[clean infected].freeze

    def initialize(ctx, document:, study:, verdict:)
      super(ctx)
      @doc_id = Integer(document.respond_to?(:id) ? document.id : document)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @verdict = verdict.to_s
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize!
      raise ServiceError.new(:PERMISSION_DENIED) unless ctx.actor.system?
    end

    def validate!
      raise ServiceError.new(:INVALID_INPUT) unless VERDICTS.include?(@verdict)
    end

    def perform
      doc = ProtocolDocument.find_by(id: @doc_id, study_id: @study_id) or raise ServiceError.new(:NOT_FOUND)
      doc.update!(scan_status: @verdict)
      Audit.record(action: "protocol_document.scan", study: @study_id, target: doc,
                   target_ref: "#{doc.doc_kind}/#{doc.protocol_version}", old_value: { scan_status: "pending" },
                   new_value: { scan_status: @verdict })
      doc
    end
  end
end
