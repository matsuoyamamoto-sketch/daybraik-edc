# frozen_string_literal: true

module Oq
  # UAT の手動の OQ で、画面からは作れない場面を DB に作る（DS-14 8.2 の記録書。段階 27-2。2026-12-22 のユーザーの選択「UAT 用の
  # 管理タスクを作る」）。管理タスク edc:oq:*（lib/tasks/edc_oq.rake）が、管理の接続（edc_migrator。SET LOCAL ROLE edc_owner）を渡して呼ぶ。
  #
  #   Oq::Scenes.tamper_allocation(conn, oid: "EX-001", seq: 2)
  #   # OQ-RND-10: 割付の記録の群を spec のほかの群に書き換える（DB を直に書き換えられた場面。毎晩のリプレイ検証で不一致になる）
  #   Oq::Scenes.retain_until(conn, oid: "EX-001", date: "2027-01-31")
  #   # OQ-ARC-04・06: 試験と今のアーカイブの保存期間の満了日をずらす（Object Lock の保持期限の記録は変えない）
  #   # => 出力する文（記録書の証跡にする）
  #
  # UAT と開発でだけ動き、本番環境では断る（環境の設定 EDC_ENVIRONMENT と DB の edc_env() の両方を確かめ、どちらかが dev・uat でなければ
  # Refused）。DB のトリガ（割付の記録は追記だけ・確定の後の満了日は延ばすだけ）をトランザクションの間だけ止めて書き換えるため、
  # 監査証跡には残らない。同じ処理の通しのテストだけのタスク（edc:e2e:tamper_allocation・expire_archive）は通しのテストの DB でだけ動く
  module Scenes
    class Refused < StandardError; end

    ENVS = %w[dev uat].freeze
    # 満了日をずらせるアーカイブ（今のアーカイブ。廃棄の承認の後（disposing・disposed）は変えない）
    ARCHIVE_STATES = %w[requested built verified finalized purging purged].freeze
    CONTEXT_SQL = "SELECT set_config('app.study_ids', $1, true)"
    ALLOCATION_SQL = <<~SQL.squish
      SELECT a.study_id, a.id, a.rand_id, x.arm, sv.spec_json
        FROM studies s JOIN allocations a ON a.study_id = s.id
        JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
        JOIN study_versions sv ON sv.study_id = a.study_id AND sv.id = a.study_version_id
       WHERE s.oid = $1 AND a.seq = $2
    SQL
    TAMPER_SQL = "UPDATE unblinded.allocation_arms SET arm = $1 WHERE study_id = $2 AND allocation_id = $3 RETURNING arm"
    STUDY_SQL = "SELECT id, status, retain_until FROM studies WHERE oid = $1"
    ARCHIVE_SQL = <<~SQL.squish
      SELECT id, number, status, retain_until, object_lock_until FROM study_archives
       WHERE study_id = $1 AND status NOT IN ('failed', 'void')
    SQL
    STUDY_UPDATE_SQL = "UPDATE studies SET retain_until = $1::date WHERE id = $2 RETURNING id"
    ARCHIVE_UPDATE_SQL = "UPDATE study_archives SET retain_until = $1::date WHERE id = $2 RETURNING id"

    module_function

    def tamper_allocation(conn, oid:, seq:)
      seq = Integer(seq.to_s, 10)
      conn.transaction do
        prepare!(conn)
        study_id, allocation_id, rand_id, arm, spec = conn.select_rows(ALLOCATION_SQL, "Oq", [ oid.to_s, seq ]).first
        raise ArgumentError, "試験 #{oid} に割付順 #{seq} の割付がありません" unless allocation_id

        other = other_arm(spec, rand_id, arm) or raise ArgumentError, "試験 #{oid} の割付 #{rand_id} の spec にほかの群がありません"
        without_trigger(conn, "unblinded.allocation_arms", "allocation_arms_append_only") do
          conn.select_value(TAMPER_SQL, "Oq", [ other, study_id, allocation_id ])
        end
        "試験 #{oid} の割付順 #{seq}（割付 #{rand_id}）の群を #{arm} から #{other} に書き換えました（UAT・開発の OQ 用。監査証跡には残りません）"
      end
    end

    def retain_until(conn, oid:, date:)
      day = Date.iso8601(date.to_s)
      conn.transaction do
        prepare!(conn)
        study_id, status, before = conn.select_rows(STUDY_SQL, "Oq", [ oid.to_s ]).first
        raise ArgumentError, "試験 #{oid} がありません" unless study_id
        raise ArgumentError, "試験 #{oid} は終了していません（#{status}）。満了日は終了の承認で決まります" unless %w[closed archived].include?(status)

        archive = conn.select_all(ARCHIVE_SQL, "Oq", [ study_id ]).first
        if archive && !ARCHIVE_STATES.include?(archive["status"])
          raise ArgumentError, "アーカイブ #{archive['number']} は廃棄の承認の後です（#{archive['status']}）。満了日は変えません"
        end

        without_trigger(conn, "studies", "studies_lifecycle_guard") { conn.select_value(STUDY_UPDATE_SQL, "Oq", [ day.iso8601, study_id ]) }
        conn.select_value(ARCHIVE_UPDATE_SQL, "Oq", [ day.iso8601, archive["id"] ]) if archive
        retain_message(oid, before, day, archive)
      end
    end

    def guard!(conn)
      app = Mcp::Settings.env
      db = conn.select_value("SELECT edc_env()")
      return if ENVS.include?(app) && ENVS.include?(db)

      raise Refused, "UAT と開発でだけ使えます（環境の設定 #{app}、DB #{db}）。本番環境では使えません"
    end

    # 所有者のロールにして環境を確かめ、すべての試験を文脈に入れる（試験の ID を知らなくても OID で引けるように。edc:archives:purge と同じ）
    def prepare!(conn)
      conn.execute("SET LOCAL ROLE edc_owner")
      guard!(conn)
      ids = (1..conn.select_value(Archives::Purge::LAST_ID_SQL).to_i).to_a
      conn.select_value(CONTEXT_SQL, "Oq", [ "{#{ids.join(',')}}" ])
    end

    def without_trigger(conn, table, trigger)
      conn.execute("ALTER TABLE #{table} DISABLE TRIGGER #{trigger}")
      result = yield
      conn.execute("ALTER TABLE #{table} ENABLE TRIGGER #{trigger}")
      result
    end

    def other_arm(spec_json, rand_id, arm)
      spec = spec_json.is_a?(String) ? JSON.parse(spec_json) : spec_json
      entry = EdcSpec::Randomizations.designs(spec).find { _1.id == rand_id }
      Array(entry&.design&.dig("arms")).filter_map { _1["code"] if _1.is_a?(Hash) }.find { _1 != arm }
    end

    def retain_message(oid, before, day, archive)
      note = if archive
        "（アーカイブ #{archive['number']}（#{archive['status']}）の満了日 #{archive['retain_until']} も。" \
          "Object Lock の保持期限の記録 #{archive['object_lock_until'] || 'なし'} は変えません）"
      else
        "（アーカイブはまだありません）"
      end
      "試験 #{oid} の保存期間の満了日を #{before} から #{day.iso8601} にしました#{note}。UAT・開発の OQ 用。監査証跡には残りません"
    end
  end
end
