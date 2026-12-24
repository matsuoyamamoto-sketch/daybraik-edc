# frozen_string_literal: true

module Archives
  # 保存期間の満了前の通知（DS-13 11.1、URS-REC-003。段階 16 の 16-5）。定期処理（edc:jobs:archives）が流す。DB の archive_due_notices()
  # が返すアーカイブ（確定の後で、満了日の 180 日前・30 日前を過ぎてその通知をしていないもの。30 が先なら 180 は送らない）ごとに、
  # archive_record_notice で記録し（監査証跡 archive.retention_notice。同じ通知は繰り返さない）、全体の archive.manage・archive.approve を
  # 持つ人にメールで知らせる（コミットの後。Archives::Notice）。何度流してもよい
  #
  #   Notices.run!   # => 送ったメールの数
  module Notices
    DUE_SQL = <<~SQL.squish
      SELECT d.archive_id, d.study_id, d.number, d.retain_until, d.notice, st.oid
        FROM archive_due_notices() d JOIN studies st ON st.id = d.study_id ORDER BY d.retain_until, d.archive_id
    SQL
    RECORD_SQL = "SELECT archive_record_notice($1, $2)"

    module_function

    def run!
      due = Db::Scope.read(ctx, studies: Exports::Build.all_study_ids) { |st| st.connection.select_all(DUE_SQL, "Archives").to_a }
      due.sum do |d|
        Db::Scope.write(ctx, studies: [ d["study_id"].to_i ]) do |st|
          st.connection.select_value(RECORD_SQL, "Archives", [ d["archive_id"].to_i, d["notice"] ])
          Notice.queue_due(study: d["oid"], archive: d["number"], retain_until: d["retain_until"].to_s, days: d["notice"])
        end
      end
    end

    # 全体の付与（宛先）を読むため、全体の読み取りの文脈
    def ctx = RequestContext.system(global_read: true)
  end
end
