# frozen_string_literal: true

module Queries
  module Drafts
    # 下書きの期限切れ（DS-07 7.2、決定 3）。日数では切らず、根拠の値が変わった・対象の行を削除した・施設が終了したときだけ。
    # 理由が本当であることは DB のトリガが確かめる。承認しようとしたとき（Approve）と、毎晩（bin/rails edc:jobs:query_drafts_expire。
    # 全例バッチの後）に確かめる。Db::Scope の中で呼ぶ
    #
    #   Queries::Drafts::Expire.reason_for(draft)     # => "target_not_found" | "evidence_changed" | "site_closed" | nil
    #   Queries::Drafts::Expire.expire!(draft, reason)
    #   Queries::Drafts::Expire.run!                  # 承認待ちの下書きをすべて確かめる（システムの文脈）。期限切れにした数
    module Expire
      extend Db::Connection

      REASON_SQL = <<~SQL.squish
        SELECT CASE
                 WHEN EXISTS (SELECT 1 FROM item_group_rows r
                               WHERE r.study_id = d.study_id AND r.form_instance_id = d.form_instance_id AND r.group_oid = d.group_oid
                                 AND r.row_no = d.row_no AND r.removed_at IS NOT NULL) THEN 'target_not_found'
                 WHEN NOT edc_evidence_unchanged(d.study_id, d.evidence_versions) THEN 'evidence_changed'
                 WHEN EXISTS (SELECT 1 FROM subjects s JOIN study_sites ss ON ss.id = s.study_site_id
                               WHERE s.study_id = d.study_id AND s.id = d.subject_id AND ss.status = 'closed') THEN 'site_closed'
               END
          FROM query_drafts d WHERE d.study_id = $1 AND d.id = $2
      SQL
      EXPIRE_SQL = <<~SQL.squish
        UPDATE query_drafts SET status = 'expired', expire_reason = $3 WHERE study_id = $1 AND id = $2 AND status = 'pending' RETURNING id
      SQL

      module_function

      def reason_for(draft) = conn.select_value(REASON_SQL, "Queries::Drafts::Expire", [ draft.study_id, draft.id ])

      def expire!(draft, reason)
        conn.select_value(EXPIRE_SQL, "Queries::Drafts::Expire", [ draft.study_id, draft.id, reason ]).present?
      end

      def run!
        Checks::Batch.study_ids.sum do |study_id|
          Db::Scope.write(RequestContext.system, studies: [ study_id ]) do
            QueryDraft.where(study_id:, status: "pending").order(:id).count { |d| (reason = reason_for(d)) && expire!(d, reason) }
          end
        end
      end
    end
  end
end
