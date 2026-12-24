# frozen_string_literal: true

# 公開のパッケージ（UAT。DS-11 5 章・9 章）。作成は release_build_package、送付・結果の記録は release_package_sent・
# release_package_receive_result（本番の結果の知らせ。result_source = receipt）・release_package_record_result（届かないときに
# 手で。manual）だけ（それぞれ 1 回）。結果のないものは試験に 1 件まで
class ReleasePackage < ApplicationRecord
  include AppendOnly

  belongs_to :study
  belongs_to :creator, class_name: "User", foreign_key: :created_by, optional: true
  belongs_to :sender, class_name: "User", foreign_key: :sent_by, optional: true
  belongs_to :recorder, class_name: "User", foreign_key: :result_by, optional: true

  def open? = result.nil?
  def sent? = !sent_at.nil?
  def manifest_sha256_hex = manifest_sha256&.unpack1("H*")
end
