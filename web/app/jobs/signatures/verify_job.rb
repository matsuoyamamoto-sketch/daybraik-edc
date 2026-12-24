# frozen_string_literal: true

module Signatures
  # 署名の毎晩の検証（DS-10 4.3、DS-12 8.5）。試験ごとに 1 つ
  class VerifyJob < ApplicationJob
    queue_as :default

    def perform(study_id) = JobAlert.watch("sig_verify", study_id) { Verify.run(study_id) }
  end
end
