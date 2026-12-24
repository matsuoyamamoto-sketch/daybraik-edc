# frozen_string_literal: true

module Mcp
  # 1 日の読み取り数の作業表（mcp_daily_reads・mcp_daily_read_totals）の古い行を消す（DS-08 7 章 7。OI-B23）。毎日の定期処理
  # edc:jobs:mcp_reads_prune が呼ぶ。記録の正はアクセスログのため、消しても記録は失われない。終了した試験の残りも消すため、すべての
  # 試験を見る。1 試験の誤りで残りを止めない
  #
  #   Mcp::ReadCounts.prune!   # => { studies:, rows:, failed: }
  module ReadCounts
    SQL = "SELECT mcp_daily_reads_prune($1)"

    module_function

    def prune!
      result = { studies: 0, rows: 0, failed: 0 }
      Audit::ChainVerify.study_ids.each do |id|
        result[:rows] += prune(id)
        result[:studies] += 1
      rescue StandardError => e
        result[:failed] += 1
        Rails.logger.error("[mcp_reads_prune] 試験 #{id}: #{e.class}: #{e.message}")
      end
      result
    end

    def prune(study_id)
      Db::Scope.write(RequestContext.system, studies: [ study_id ]) do
        ApplicationRecord.lease_connection.select_value(SQL, "Mcp", [ study_id ]).to_i
      end
    end
  end
end
