# frozen_string_literal: true

module Randomization
  # 毎晩のリプレイ検証（DS-09 10.3。日本時間 2:00）。試験の割付ごとに 1 つ（群ごとの割付。DS-09 決定 22）。本番のジョブ基盤と R のイメージは
  # AWS の構築で決める（DS-14 6.5）
  class VerifyJob < ApplicationJob
    queue_as :randomization

    # R の失敗は検証の記録に残して知らせる（Verify）。記録の前に止まったときは、ここで知らせる
    def perform(study_id, rand_id = EdcSpec::Randomizations::SINGLE_ID)
      JobAlert.watch("rand_verify", study_id) { Verify.run(RequestContext.system, study_id:, kind: "nightly", rand_id:) }
    end
  end
end
