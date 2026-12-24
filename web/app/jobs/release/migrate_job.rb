# frozen_string_literal: true

module Release
  # 公開の承認の後の既存フォームの移行（DS-11 8 章。Release::Migrate）。承認のコミットの後に Release::Approve が積む
  class MigrateJob < ApplicationJob
    queue_as :release
    retry_on ActiveRecord::Deadlocked, wait: 10.seconds, attempts: 5

    def perform(study_id, version_id) = Migrate.run(study_id, version_id)
  end
end
