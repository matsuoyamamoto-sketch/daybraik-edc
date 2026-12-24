# frozen_string_literal: true

# フォームの記録（DS-05 5 章、6 章）。定義の版（study_version_id）は作成時の今の版で、UAT 展開・公開で DS-11 の関数だけが付け替える。
# 更新できるのは entry_status・更新者・lock_version だけ（列の権限）。完了した人・日時は DB のトリガが入れる
class FormInstance < ApplicationRecord
  STATUSES = %w[in_progress complete].freeze

  belongs_to :study
  belongs_to :event_instance
  belongs_to :study_version
  belongs_to :completer, class_name: "User", foreign_key: :completed_by, optional: true

  def complete? = entry_status == "complete"
end
