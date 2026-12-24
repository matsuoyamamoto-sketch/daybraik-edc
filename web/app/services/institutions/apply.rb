# frozen_string_literal: true

module Institutions
  # 医療機関の辞書の入れ替え（DS-04 21.2。管理者権限 institution.manage、画面だけ）。画面で確かめた入れ替え待ちの辞書を今の辞書にし、
  # 前の辞書を入れ替わり済みにして、その行を消す（取り込みの記録は残る）。件数が行とそろわなければ DB が断る
  #
  #   Institutions::Apply.call(ctx, import_id: 12)   # => Result(value: InstitutionImport)
  class Apply < ApplicationService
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

      previous = InstitutionImport.applied.lock.first
      diff = Directory.diff(staged, previous)
      previous&.update!(status: "superseded")
      staged.update!(status: "applied")
      ApplicationRecord.lease_connection.exec_delete("DELETE FROM institutions WHERE import_id = $1", "Institutions::Apply", [ previous.id ]) if previous
      Audit.record(action: "institution_import.apply", study: :global, target: staged, target_ref: staged.file_name,
                   new_value: { file_sha256: staged.file_sha256_hex, row_count: staged.row_count, code_as_of: staged.code_as_of.iso8601,
                                name_en_as_of: staged.name_en_as_of&.iso8601, previous_import_id: previous&.id,
                                previous_code_as_of: previous&.code_as_of&.iso8601, added: diff[:added][:count],
                                removed: diff[:removed][:count], changed: diff[:changed][:count] })
      staged.reload
    end
  end
end
