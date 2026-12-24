# frozen_string_literal: true

module Signatures
  # ホームの件数（DS-10。ユーザーの決定 2026-12-09）: 署名できる症例（form.sign）、SDV の未了・一部・修正のフォーム（sdv.record）、
  # ロックの解除の承認待ち（試験全体の form.unlock_approve）、キーオープンの承認待ち（rand.key_open_approve。あるときだけ。DS-09 8.1）、
  # 試験の終了・再開の承認待ち（試験全体の study.lifecycle_approve。あるときだけ。DS-13 6 章。2026-12-18 のユーザーの選択）。
  # 各画面へのリンク。Db::Scope の中で呼ぶ
  #
  #   Signatures::HomeCounts.for(ctx, study)   # => [{ key: "signatures", count: 3, url: "/studies/1/signatures" }, ...]
  module HomeCounts
    PENDING_SQL = "SELECT count(*) FROM data_lock_releases WHERE study_id = $1 AND decided_at IS NULL AND requested_by <> $2"
    KEY_OPEN_SQL = "SELECT count(*) FROM key_opens WHERE study_id = $1 AND status = 'pending' AND requested_by <> $2"
    LIFECYCLE_SQL = <<~SQL.squish
      SELECT count(*) FROM study_lifecycle_requests
       WHERE study_id = $1 AND status = 'pending' AND requested_by <> $2 AND kind IN ('close', 'reopen', 'finalize')
    SQL

    module_function

    def for(ctx, study)
      cfg = Settings.for(study.id)
      routes = Rails.application.routes.url_helpers
      out = []
      if cfg.sig_enabled && Access::Policy.allowed?(ctx, "form.sign", study: study.id)
        n = Worklist.new(ctx:, study_id: study.id, cfg:, defn: nil).ready_count
        out << { key: "signatures", count: n, url: routes.signatures_path(study.id) }
      end
      if cfg.sdv_enabled && Access::Policy.allowed?(ctx, "sdv.record", study: study.id)
        out << { key: "sdv", count: Sdv::Worklist.new(ctx:, study_id: study.id).todo_count, url: routes.sdv_records_path(study.id) }
      end
      if Sites::Visibility.all_sites?(ctx, study.id, "form.unlock_approve")
        n = ApplicationRecord.lease_connection.select_value(PENDING_SQL, "Signatures", [ study.id, ctx.actor.id ]).to_i
        out << { key: "unlock", count: n, url: routes.locks_path(study.id) }
      end
      if Access::Policy.allowed?(ctx, "rand.key_open_approve", study: study.id)
        n = ApplicationRecord.lease_connection.select_value(KEY_OPEN_SQL, "Signatures", [ study.id, ctx.actor.id ]).to_i
        out << { key: "key_open", count: n, url: routes.key_open_path(study.id) } if n.positive?
      end
      if Sites::Visibility.all_sites?(ctx, study.id, "study.lifecycle_approve")
        n = ApplicationRecord.lease_connection.select_value(LIFECYCLE_SQL, "Signatures", [ study.id, ctx.actor.id ]).to_i
        out << { key: "lifecycle", count: n, url: routes.study_lifecycle_path(study.id) } if n.positive?
      end
      out
    end
  end
end
