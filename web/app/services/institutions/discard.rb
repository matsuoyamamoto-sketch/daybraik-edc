# frozen_string_literal: true

module Institutions
  # 医療機関の辞書の取り込みの取り消し（DS-04 21.2。管理者権限 institution.manage、画面だけ）。入れ替え待ちの辞書を取り消し、
  # その行を消す（取り込みの記録は残る）。今の辞書は変わらない
  #
  #   Institutions::Discard.call(ctx, import_id: 12)   # => Result(value: InstitutionImport)
  class Discard < ApplicationService
    def initialize(ctx, import_id:)
      super(ctx)
      @import_id = Integer(import_id, exception: false)
    end

    private

    def target_study_ids = []
    def authorize! = Access::Policy.authorize!(ctx, "institution.manage")

    def perform
      staged = InstitutionImport.lock.find_by(id: @import_id) or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("institutions.admin.not_staged")) unless staged.status == "staged"

      staged.update!(status: "discarded")
      ApplicationRecord.lease_connection.exec_delete("DELETE FROM institutions WHERE import_id = $1", "Institutions::Discard", [ staged.id ])
      Audit.record(action: "institution_import.discard", study: :global, target: staged, target_ref: staged.file_name,
                   new_value: { file_sha256: staged.file_sha256_hex, row_count: staged.row_count, code_as_of: staged.code_as_of.iso8601 })
      staged.reload
    end
  end
end
