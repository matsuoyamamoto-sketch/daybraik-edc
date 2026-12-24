# frozen_string_literal: true

module Randomization
  # 割付のシミュレーション（DS-09 11 章）。画面の依頼（rand_simulation_request）が積む。本番のジョブ基盤と R のイメージは
  # AWS の構築で決める（DS-14 6.5。リプレイ検証と同じ）
  class SimulateJob < ApplicationJob
    queue_as :randomization

    def perform(study_id, simulation_id) = Simulate.run(study_id, simulation_id)
  end
end
