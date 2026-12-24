# frozen_string_literal: true

module Mcp
  # MCP の臨床データの読み取りの記録（DS-08 7 章、URS-MCP-008、URS-AUD-007）。応答を返す前に呼び、失敗したらデータを返さない（INTERNAL）。
  # アプリは MCP の読み取りの記録に DB の関数 mcp_record_read だけを使う（access_logs に直接書かない）。
  #
  #   Mcp::ReadLog.record!(call, filters: {…}, subject_ids: [1, 2], forms: ["SCR/DM"], count: true)
  #
  # - count: 値を返すツール（form_data_get・data_listing）は true。その日の読んだ症例数を数える（決定 8）。subject_list は false。
  # - その日の数が試験の目安（studies.mcp_daily_read_warn）を初めて超えたら、DB が警告の出来事を書き、ここで試験の管理者
  #   （alert.receive を持つ人）に知らせる（コミットの後に送る。本文に症例番号・臨床データを書かない。決定 2、9）
  module ReadLog
    extend Db::Connection

    Entry = Data.define(:subjects_today, :warning, :first_warning)

    RECORD_SQL = <<~SQL.squish
      SELECT subjects_today, warning, first_warning FROM mcp_record_read($1, $2, $3::jsonb, $4::bigint[], $5::jsonb, $6, $7)
    SQL
    THRESHOLD_SQL = "SELECT mcp_daily_read_warn FROM studies WHERE id = $1"
    RECIPIENTS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.name_ja, u.locale, u.time_zone
        FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission = 'alert.receive' AND u.kind = 'human' AND u.email IS NOT NULL
       ORDER BY u.email
    SQL

    module_function

    def record!(call, filters:, subject_ids:, forms: [], count: true)
      study_id = call.study.id
      Db::Scope.write(call.ctx, studies: [ study_id ]) do
        subjects_today, warning, first = conn.select_rows(
          RECORD_SQL, "Mcp::ReadLog",
          [ study_id, call.tool.name, JSON.generate(filters), "{#{subject_ids.uniq.join(',')}}", JSON.generate(forms.uniq), count, call.client ]
        ).first
        entry = Entry.new(subjects_today: subjects_today&.to_i, warning: bool(warning), first_warning: bool(first))
        notify(call, entry.subjects_today) if entry.first_warning
        entry
      end
    end

    def notify(call, subjects_today)
      study = call.study
      threshold = conn.select_value(THRESHOLD_SQL, "Mcp::ReadLog", [ study.id ]).to_i
      user = call.ctx.actor
      url = "#{Settings.base_url}#{Rails.application.routes.url_helpers.study_path(study.id)}"
      conn.select_rows(RECIPIENTS_SQL, "Mcp::ReadLog", [ study.id ]).each do |email, name, locale, time_zone|
        Notify.mail(Mcp::ReadWarningMailer, :read_warning, to: email, name:, locale:, time_zone:,
                                                          study: study.oid, user_name: user.name_ja, login: user.login,
                                                          subjects_today:, threshold:, url:)
      end
    end

    def bool(v) = v == true || v == "t" || v == "true"
  end
end
