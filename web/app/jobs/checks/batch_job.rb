# frozen_string_literal: true

module Checks
  # 全例バッチのジョブ（DS-06 7 章）。依頼（check_runs の queued）のコミットの後に積む
  class BatchJob < ApplicationJob
    queue_as :checks

    def perform(study_id, run_id) = Batch.perform(study_id:, run_id:)
  end
end
