# frozen_string_literal: true

module Exports
  # 出力の作成（DS-12 7.2）。依頼のコミットの後に Exports::Request が積む。取り消しと再試行は Exports::Build の中で行う
  class BuildJob < ApplicationJob
    queue_as :exports

    def perform(study_id, job_id) = Build.run(study_id, job_id)
  end
end
