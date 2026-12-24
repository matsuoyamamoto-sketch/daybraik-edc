# frozen_string_literal: true

module Db
  # 時間のかかる 1 つの処理の間だけ、1 文の上限時間（statement_timeout。アプリの接続は 30 秒）を延ばし、終わったら戻す。
  # トランザクションの中で呼ぶ。誤りのときは戻さない（トランザクションごと取り消され、設定も元に戻る）
  #
  #   Db::TimeLimit.extend(conn, "1800s") { conn.select_rows(...) }
  module TimeLimit
    SET_SQL = "SELECT set_config('statement_timeout', $1, true)"

    module_function

    def extend(conn, limit)
      before = conn.select_value("SELECT current_setting('statement_timeout')", "Db::TimeLimit")
      conn.select_value(SET_SQL, "Db::TimeLimit", [ limit ])
      result = yield
      conn.select_value(SET_SQL, "Db::TimeLimit", [ before ])
      result
    end
  end
end
