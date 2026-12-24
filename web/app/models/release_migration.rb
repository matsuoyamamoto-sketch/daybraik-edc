# frozen_string_literal: true

# 版・フォーム（OID）ごとの移行（DS-11 8 章）。本番は承認で pending を作り、release_migrate_form が done にする（1 回だけ）。
# UAT は展開の中で done で作る。held_form_ids は付け替えたフリーズ・ロック中のフォーム（自動計算をやり直していないもの。決定 3）
class ReleaseMigration < ApplicationRecord
  include AppendOnly

  # 列 changed は Active Record の changed（変更の追跡）と同じ名前のため、モデルの属性にしない（要るときは SQL で読む）
  self.ignored_columns += %w[changed]

  belongs_to :study

  def done? = status == "done"
end
