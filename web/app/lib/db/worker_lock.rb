# frozen_string_literal: true

module Db
  # 長い処理（公開の後の移行・全例バッチ）を動かしているワーカーの印（OI-B22）。PostgreSQL のセッション単位のアドバイザリロックを
  # 処理の間ずっと持つ。プロセスが落ちて接続が切れると DB が外すので、「実行中」の記録があるのにロックが空いていれば、止まっている。
  # 複数のトランザクションにまたがって持つため、トランザクション単位の接続の使い回し（PgBouncer の transaction など）とは一緒に使えない
  #
  #   Db::WorkerLock.hold("checks.batch.12") { … }   # => ブロックの値。ほかのワーカーが持っていれば、ブロックを呼ばずに nil
  module WorkerLock
    LOCK_SQL = "SELECT pg_try_advisory_lock(hashtextextended('edc.worker.' || $1::text, 0))"
    UNLOCK_SQL = "SELECT pg_advisory_unlock(hashtextextended('edc.worker.' || $1::text, 0))"

    module_function

    def hold(name)
      conn = ApplicationRecord.lease_connection
      return nil unless query(conn, LOCK_SQL, name)

      begin
        yield
      ensure
        release(conn, name)
      end
    end

    # 同じ文がクエリキャッシュから返ると、ロックを取らずに取れたことになる（Db::Scope と同じ注意）
    def query(conn, sql, name) = ApplicationRecord.uncached { conn.select_value(sql, "WorkerLock", [ name ]) }

    # 接続が切れていればロックは DB が外している。処理の誤りを隠さないよう、ここでは上げない
    def release(conn, name)
      query(conn, UNLOCK_SQL, name)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("[worker_lock] #{name} を外せませんでした: #{e.class}: #{e.message}")
    end
  end
end
