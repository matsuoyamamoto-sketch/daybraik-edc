# frozen_string_literal: true

# 本番で取り込んだ公開のパッケージ（DS-11 6 章）。作成は release_import、公開版の ID は承認で 1 回だけ、
# UAT への結果の知らせの送付（result_*。9 章）は release_result_sent で 1 回だけ
class ReleaseImport < ApplicationRecord
  include AppendOnly

  belongs_to :study
  belongs_to :change_request

  def manifest_sha256_hex = manifest_sha256.unpack1("H*")
end
