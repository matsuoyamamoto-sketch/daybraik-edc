# frozen_string_literal: true

module ProtocolDocuments
  # 本番・UAT のマルウェアの検査（GuardDuty Malware Protection for S3）の結果の受け取り（DS-03 9 章、OI-B37）。GuardDuty は検査が終わると
  # オブジェクトにタグ GuardDutyMalwareScanStatus を付ける。定期処理（edc:jobs:malware_results。数分ごと）が、検査待ちの原本の
  # タグを読んで記録する。NO_THREATS_FOUND は使用可、THREATS_FOUND は検出。検査できなかったもの（UNSUPPORTED・ACCESS_DENIED・FAILED）は
  # 検査待ちのまま（使えない）にし、問題として出す
  #
  #   ScanResults.run!   # => { clean:, infected:, waiting:, problems: [文, ...] }
  module ScanResults
    VERDICTS = { "NO_THREATS_FOUND" => "clean", "THREATS_FOUND" => "infected" }.freeze
    WAIT_LIMIT = 1.hour

    module_function

    def run!(now: Time.current)
      counts = { clean: 0, infected: 0, waiting: 0, problems: [] }
      pending.each do |doc|
        result = FileStore.bucket(doc.storage_key)&.scan_result(doc.storage_key)
        if (verdict = VERDICTS[result])
          r = Scan.call(RequestContext.system, document: doc, study: doc.study_id, verdict:)
          next counts[verdict.to_sym] += 1 if r.success?

          counts[:problems] << "原本 #{doc.id}（試験 #{doc.study_id}）の結果を記録できません: #{r.code}"
        else
          counts[:waiting] += 1
          problem = result || ("1 時間を過ぎても結果がありません" if doc.uploaded_at < now - WAIT_LIMIT)
          counts[:problems] << "原本 #{doc.id}（試験 #{doc.study_id}）を検査できません: #{problem}" if problem
        end
      rescue AwsCalls::Error => e
        counts[:problems] << "原本 #{doc.id}（試験 #{doc.study_id}）の結果を読めません: #{e.message}"
      end
      counts
    end

    def pending
      Db::Scope.read(RequestContext.system(global_read: true), studies: Exports::Build.all_study_ids) do
        ProtocolDocument.current.where(scan_status: "pending").order(:id).to_a
      end
    end
  end
end
