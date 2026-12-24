# frozen_string_literal: true

# プロトコル原本の記録（DS-03 9 章）。ファイルの中身は DB に入れない（FileStore）。取り下げと検査結果の列だけ変えられる
class ProtocolDocument < ApplicationRecord
  KINDS = %w[protocol appendix].freeze
  TYPES = { ".pdf" => "application/pdf",
            ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document" }.freeze
  MAX_BYTES = 100 * 1024 * 1024

  belongs_to :study
  belongs_to :uploader, class_name: "User", foreign_key: :uploaded_by, optional: true

  scope :current, -> { where(withdrawn_at: nil) }

  def withdrawn? = withdrawn_at.present?
  def usable? = scan_status == "clean" && !withdrawn?
  def sha256_hex = sha256.unpack1("H*")
end
