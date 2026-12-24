# frozen_string_literal: true

module Archives
  # 確定の後の保持期限（Object Lock）の延長と記録（DS-13 7.5）。確定の承認のコミットの後に積む。取りこぼしは定期処理（edc:jobs:archives）
  class ObjectLockJob < ApplicationJob
    queue_as :archives

    def perform(study_id, archive_id) = ObjectLock.run(study_id, archive_id)
  end
end
