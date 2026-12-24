# frozen_string_literal: true

module Archives
  # アーカイブの作成（DS-13 7.1）。終了の承認と作り直しのコミットの後に積む。段ごとのやり直しは Archives::Build の中で行う
  class BuildJob < ApplicationJob
    queue_as :archives

    def perform(study_id, archive_id) = Build.run(study_id, archive_id)
  end
end
