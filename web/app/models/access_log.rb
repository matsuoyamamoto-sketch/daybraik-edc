# frozen_string_literal: true

# アクセスログ（DS-01 8 章）。追記のみ。日時は DB のトリガが付ける
class AccessLog < ApplicationRecord
  self.primary_key = %i[study_id id]

  LOGIN_ATTEMPTED_MAX = 64 # 失敗時に入力されたログイン ID は 64 文字まで（DS-02 6.1）
  USER_AGENT_MAX = 512

  INSERT_SQL = <<~SQL.squish
    INSERT INTO access_logs (study_id, event, actor_id, login_attempted, channel, tool, filters, returned,
                             request_id, client_ip, user_agent)
    VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb, $8::jsonb, $9, $10::inet, $11)
  SQL

  def readonly? = true

  # 1 行を書く。RETURNING を使わない（全体の区画は、書けても読めない利用者がいるため。RLS）。
  # actor: 操作者（ログインの失敗で利用者が分からなければ nil）
  def self.write(ctx, event:, study_id: Study::GLOBAL_ID, actor: ctx.actor, login_attempted: nil, tool: nil,
                 filters: nil, returned: nil)
    binds = [ study_id, event, actor&.id, login_attempted&.to_s&.slice(0, LOGIN_ATTEMPTED_MAX), ctx.channel, tool,
              filters&.to_json, returned&.to_json, ctx.request_id, ctx.client_ip, ctx.user_agent&.slice(0, USER_AGENT_MAX) ]
    # 非盲検の接続（Db::Scope.unblinded）の中ではその接続で書く（edc_unblinded に access_logs の INSERT がある。DS-09 6 章）
    (Db::Scope.current&.connection || lease_connection).exec_query(INSERT_SQL, "AccessLog", binds)
    nil
  end
end
