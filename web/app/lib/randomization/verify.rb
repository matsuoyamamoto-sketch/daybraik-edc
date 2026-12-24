# frozen_string_literal: true

require "open3"
require "tempfile"

module Randomization
  # 割付のリプレイ検証（DS-09 10 章、決定 4。DS-14 6 章）。非盲検の接続で再計算用の記録（JSON Lines。10.1）を出し、
  # レビュー済みの R（lib/r_verify/r_verify.R。0.2）で記録の u・v・水準と設計だけから割付を再計算して比べ、結果を rand_verifications に
  # 記録する（群なし）。報告（R の出力。群を含みうる）は非盲検の置き場所（開発・テストは FileStore。本番は S3 の非盲検の置き場所）。
  # 不一致・失敗は試験の管理者と割付責任者に知らせる（群は書かない）
  #
  #   Randomization::Verify.run(ctx, study_id:, kind: "manual", rand_id: "R1")   # 画面（rand.unblinded_view）。毎晩は kind: "nightly"・システムの文脈
  #   割付ごと（群ごとの割付。DS-09 決定 22）に、その割付の記録だけを R に渡す（R は試験ごとに数えるため、割付を混ぜない）
  #   # => { id:, result: "match" | "mismatch" | "error", allocations:, first_mismatch_seq: }
  #
  # 本番の R の実行は r-verify のイメージ（DS-14 6.5）に置き換える（AWS の構築で決める）。ここでは Rscript を子のプロセスで動かす
  module Verify
    SCRIPT = Rails.root.join("lib/r_verify/r_verify.R")
    # レビューを終えた版（DS-14 6.3。r_verify.R 0.2）。変えたら DS-14 6.3 のとおり差分をレビューしてからここを直す
    REVIEWED_SHA256 = "091e6e20cafafc4ac5277528fac9590dd7c7f781f800bbbfe6bdc7958243bc0e"
    TIMEOUT = 300
    # 再計算用の記録（DS-09 10.1。run_tests.ps1 の 10_randomization_test.sql の出力と同じ形）。数は DB の JSON のまま渡す
    # （p_best・重みを Ruby の小数に通さない）
    EXPORT_SQL = <<~SQL.squish
      SELECT line FROM (
        SELECT 1 AS part, 0 AS seq, (jsonb_build_object('type', 'design') || to_jsonb(d))::text AS line
          FROM unblinded.rand_replay_designs d WHERE d.study_id = $1 AND d.rand_id = $2
        UNION ALL
        SELECT 2, l.list_id::integer, (jsonb_build_object('type', 'list') || to_jsonb(l))::text
          FROM unblinded.rand_replay_lists l WHERE l.study_id = $1 AND l.rand_id = $2
        UNION ALL
        SELECT 3, r.seq, (jsonb_build_object('type', 'allocation') || to_jsonb(r))::text
          FROM unblinded.rand_replay r WHERE r.study_id = $1 AND r.rand_id = $2
      ) x ORDER BY part, seq, line
    SQL
    RECORD_SQL = "SELECT rand_verification_record($1, $2, $3, $4, $5, $6, $7, $8)"
    RAND_IDS_SQL = "SELECT DISTINCT rand_id FROM allocations WHERE study_id = $1 ORDER BY rand_id"
    MISMATCH_SEQ = /\ANG  \[R\] 試験 [0-9]+ 割付順 ([0-9]+)/

    module_function

    def run(ctx, study_id:, kind:, rand_id:)
      # 毎晩はシステム（経路 system）、求めたときは rand.unblinded_view を持つ人（画面）。DB の記録の関数も同じことを確かめる
      raise ArgumentError, "検証の種類と経路が合いません: #{kind} / #{ctx.channel}" unless (kind == "nightly") == (ctx.channel == "system")
      Access::Policy.authorize!(ctx, "rand.unblinded_view", study: study_id) unless kind == "nightly"

      lines = Db::Scope.unblinded(ctx, studies: [ study_id ], read_only: true) do |s|
        s.connection.select_values(EXPORT_SQL, "Randomization", [ study_id, rand_id ])
      end
      seqs = lines.filter_map { |l| (r = JSON.parse(l))["type"] == "allocation" ? r["seq"] : nil }
      allocations = seqs.size
      through = seqs.max || 0
      output, status = execute(lines, allocations)
      result, first = judge(output, status)
      report = report_text(study_id, rand_id, kind, ctx, allocations, through, output, status)
      ref = FileStore.put("rand_verify/#{study_id}", report)
      notice = result == "match" ? nil : notice_target(ctx, study_id)
      id = Db::Scope.unblinded(ctx, studies: [ study_id ]) do |s|
        id = s.connection.select_value(RECORD_SQL, "Randomization", [ study_id, rand_id, kind, through, allocations, result, first, ref ])
        if notice
          url = Notice.url(Rails.application.routes.url_helpers.randomization_verification_path(study_id, id))
          Notice.queue(notice[:recipients], :verification_problem, study: notice[:oid], result:, kind:, at: Time.current.iso8601, url:)
        end
        id
      end
      { id:, result:, allocations:, first_mismatch_seq: first }
    end

    # 毎晩（DS-09 10.3）: 準備中（UAT）・実施中の試験のうち、割付のある試験の割付ごとにジョブを積む。積んだジョブの数を返す
    def nightly!
      jobs = Checks::Batch.study_ids.flat_map do |id|
        rand_ids = Db::Scope.read(RequestContext.system, studies: [ id ]) do
          ApplicationRecord.lease_connection.select_values(RAND_IDS_SQL, "Randomization", [ id ])
        end
        rand_ids.map { [ id, _1 ] }
      end
      jobs.each { |id, rand_id| VerifyJob.perform_later(id, rand_id) }
      jobs.size
    end

    def rscript = Rails.configuration.x.rscript.presence || "Rscript"

    # [出力, 終了コード（起動できなければ nil）]
    def execute(lines, allocations)
      Tempfile.create([ "rand_replay", ".jsonl" ]) do |f|
        File.chmod(0o600, f.path)
        f.write(lines.join("\n"))
        f.write("\n") if lines.any?
        f.flush
        run_process([ rscript, SCRIPT.to_s, f.path, "--expect-allocations", allocations.to_s ])
      end
    rescue SystemCallError => e
      [ "NG  [EDC] Rscript を起動できません（#{rscript}）: #{e.class}: #{e.message}\n", nil ]
    end

    # timeout は秒（シミュレーション（Simulate）は長い）
    def run_process(cmd, timeout: TIMEOUT)
      Open3.popen2e(*cmd) do |stdin, out, wait|
        stdin.close
        reader = Thread.new { out.read }
        unless wait.join(timeout)
          Process.kill("KILL", wait.pid)
          wait.join
          return [ "#{reader.value}NG  [EDC] #{timeout} 秒で終わらなかったため止めました\n", nil ]
        end
        [ reader.value.to_s.dup.force_encoding(Encoding::UTF_8).scrub, wait.value.exitstatus ]
      end
    end

    # 終了コード 0 = 一致。1 で割付順の NG があれば不一致（最初の割付順）。それ以外（引数・件数・起動の誤り）は失敗
    def judge(output, status)
      return [ "match", nil ] if status&.zero?

      seqs = output.each_line.filter_map { MISMATCH_SEQ.match(_1)&.[](1)&.to_i }
      status == 1 && seqs.any? ? [ "mismatch", seqs.min ] : [ "error", nil ]
    end

    def report_text(study_id, rand_id, kind, ctx, allocations, through, output, status)
      script_sha = Digest::SHA256.file(SCRIPT).hexdigest
      <<~TEXT
        割付のリプレイ検証（DS-09 10 章）
        試験 ID: #{study_id}
        割付: #{rand_id}
        種類: #{kind}
        実行: #{Time.current.utc.iso8601}（#{ctx.actor.login}）
        記録: 割付 #{allocations} 件（試験の割付順 #{through} まで）
        r_verify.R: SHA-256 #{script_sha}#{script_sha == REVIEWED_SHA256 ? '（レビュー済みの 0.2）' : '（レビュー済みの版と違う）'}
        終了コード: #{status.nil? ? '-' : status}
        ---- 出力 ----
        #{output}
      TEXT
    end

    # 宛先と試験の番号は主の接続で読む（edc_unblinded は付与の表を読めない）
    def notice_target(ctx, study_id)
      Db::Scope.read(ctx, studies: [ study_id ]) { { recipients: Notice.recipients(study_id, opens: "rand.unblinded_view"), oid: Study.find(study_id).oid } }
    end
  end
end
