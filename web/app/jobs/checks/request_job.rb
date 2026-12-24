# frozen_string_literal: true

module Checks
  # システムの全例バッチの依頼（DS-06 7 章。版の更新の直後・毎晩）。ほかのバッチが実行中・待ちのときは、終わるのを待ってから
  # 依頼し直す（1 試験 1 件。後のものは待つ）
  class RequestJob < ApplicationJob
    queue_as :checks
    RETRY_WAIT = 5.minutes
    RETRY_MAX = 36 # 3 時間

    def perform(study_id, kind, attempt = 1)
      return if Batch.request!(kind:, study_id:)
      return unless Db::Scope.read(RequestContext.system, studies: [ study_id ]) { Batch.active?(study_id) } # 版がない
      return Rails.logger.warn("[Checks::RequestJob] #{study_id} #{kind}: 実行中のバッチが終わらないため依頼をやめました") if attempt >= RETRY_MAX

      self.class.set(wait: RETRY_WAIT).perform_later(study_id, kind, attempt + 1)
    end
  end
end
