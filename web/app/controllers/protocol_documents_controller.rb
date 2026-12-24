# frozen_string_literal: true

# プロトコル原本（DS-03 9 章）。閲覧・取り出しは試験の study.read、登録・取り下げは spec.define
class ProtocolDocumentsController < ApplicationController
  include StudyPage

  before_action(except: %i[create withdraw]) { require_study_permission("study.read") }
  before_action(only: %i[create withdraw]) { require_study_permission("spec.define") }
  before_action { @nav_active = "protocols" }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      can_define = can?("spec.define")
      documents = ProtocolDocument.where(study_id:).includes(:uploader).order(uploaded_at: :desc).map do |d|
        { id: d.id, version: d.protocol_version, kind: t("protocol_documents.kinds.#{d.doc_kind}"), date: d.document_date&.iso8601,
          file_name: d.file_name, download_url: (download_protocol_document_path(study_id, d.id) if d.scan_status == "clean"),
          size: helpers.number_to_human_size(d.byte_size), sha256: "#{d.sha256_hex[0, 16]}…",
          scan: t("protocol_documents.scans.#{d.scan_status}"), uploaded_at: helpers.local_time(d.uploaded_at), uploader: d.uploader&.login,
          withdrawn: (t("protocol_documents.withdrawn", date: helpers.local_time(d.withdrawn_at), reason: d.withdraw_reason) if d.withdrawn?),
          withdraw_url: (withdraw_protocol_document_path(study_id, d.id) if can_define && !d.withdrawn?) }
      end
      render inertia: "ProtocolDocuments/Index", props: {
        study: { id: @study.id, oid: @study.oid }, documents:,
        upload: (if can_define
                   { url: protocol_documents_path(study_id),
                     kinds: ProtocolDocument::KINDS.map { { value: _1, label: t("protocol_documents.kinds.#{_1}") } } }
                 end)
      }
    end
  end

  def create
    file = params[:file]
    form = params.permit(:doc_kind, :protocol_version, :document_date).to_h.symbolize_keys
    result = ProtocolDocuments::Upload.call(request_ctx, study: study_id, doc_kind: form[:doc_kind],
                                                         protocol_version: form[:protocol_version], document_date: form[:document_date],
                                                         file_name: file.respond_to?(:original_filename) ? file.original_filename : "",
                                                         bytes: file.respond_to?(:read) ? file.read(ProtocolDocument::MAX_BYTES + 1) : "")
    return redirect_to(protocol_documents_path(study_id), notice: t("protocol_documents.upload.done")) if result.success?

    back_with_failure(result, protocol_documents_path(study_id)) # 入力は画面に残る
  end

  def withdraw
    result = ProtocolDocuments::Withdraw.call(request_ctx, study: study_id, document: params[:id], reason: params[:reason])
    return head(:not_found) if result.code == :NOT_FOUND

    flash_key, message = result.success? ? [ :notice, t("protocol_documents.withdraw.done") ] : [ :alert, result.message ]
    redirect_to protocol_documents_path(study_id), flash_key => message
  end

  # 原本の取り出し（検査済みのものだけ。取り下げたものも記録として取り出せる）
  def download
    within_read_scope([ study_id ]) do
      doc = ProtocolDocument.find_by(id: params[:id], study_id:) or next head(:not_found)
      next head(:conflict) unless doc.scan_status == "clean"

      send_data FileStore.read(doc.storage_key), type: doc.content_type, filename: doc.file_name
    end
  end
end
