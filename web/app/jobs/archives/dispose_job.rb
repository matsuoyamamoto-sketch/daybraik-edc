# frozen_string_literal: true

module Archives
  # アーカイブの廃棄（DS-13 11.2）。廃棄の承認のコミットの後に積む。保持期限の前と取りこぼしは定期処理（edc:jobs:archives）が拾う
  class DisposeJob < ApplicationJob
    queue_as :archives

    def perform(study_id, archive_id) = Dispose.run(study_id, archive_id)
  end
end
