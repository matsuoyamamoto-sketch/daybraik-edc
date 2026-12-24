# frozen_string_literal: true

module Audit
  # 監査証跡・アクセスログの画面の検索（DS-12 8.1〜8.3）。画面は必ずここを通る（アプリの規則。RSpec の静的検査で守る）。
  # DB の関数 audit_search・access_log_search を呼ぶ。呼ぶたびに DB がアクセスログ audit_view（条件・続きの位置・件数・並び）を
  # 残すため、Db::Scope.write の中で呼ぶ。identifiable 項目の変更前後の値は、症例の施設の data.view がない人には DB が伏せる（8.2）。
  #
  #   page = Audit::Search.audit(study_id, filters: { "subject" => "11-001" }, cursor: 0, desc: true)
  #   page.rows         # => [{ "seq" => 12, "occurred_at" => Time, "action" => "item_data.update", ... }]
  #   page.next_cursor  # => 続きの位置（なければ nil）
  #
  # 全体（試験に属さない記録）は study_id = 0（全体の audit.read_global と全体の読み取りの文脈）。
  # 並び: 新しい順（desc: true。画面の既定。2026-12-13 のユーザーの決定）は続きの位置より前、古い順は後を読む。
  module Search
    AUDIT_FILTERS = %w[subject form item user from to].freeze
    ACCESS_FILTERS = %w[subject user event from to].freeze
    LIMIT = 100
    AUDIT_SQL = "SELECT * FROM audit_search($1, $2::jsonb, $3, $4, $5)"
    ACCESS_SQL = "SELECT * FROM access_log_search($1, $2::jsonb, $3, $4, $5)"
    DATE = /\A\d{4}-\d{2}-\d{2}\z/

    Page = Data.define(:rows, :next_cursor)

    # 条件の誤り（画面に出す）
    class Invalid < StandardError; end

    module_function

    def audit(study_id, filters:, cursor: 0, desc: true, limit: LIMIT)
      run(AUDIT_SQL, "seq", study_id, normalize(filters, AUDIT_FILTERS), cursor, desc, limit)
    end

    def access(study_id, filters:, cursor: 0, desc: true, limit: LIMIT)
      run(ACCESS_SQL, "id", study_id, normalize(filters, ACCESS_FILTERS), cursor, desc, limit)
    end

    # 画面の条件: 知らないキー・空の値を落とし、日付の形を確かめる（DB も確かめるが、誤りでトランザクションを止めないため先に）
    def normalize(filters, keys)
      out = (filters || {}).to_h.transform_keys(&:to_s).slice(*keys).transform_values { _1.to_s.strip }.reject { |_, v| v.empty? }
      %w[from to].each do |key|
        next unless out[key]
        raise Invalid, I18n.t("audit.errors.date") unless out[key].match?(DATE) && Date.valid_date?(*out[key].split("-").map(&:to_i))
      end
      raise Invalid, I18n.t("audit.errors.period") if out["from"] && out["to"] && out["from"] > out["to"]

      out
    end

    def run(sql, key, study_id, filters, cursor, desc, limit)
      scope = Db::Scope.current or raise Audit::Error, "監査証跡の検索は Db::Scope.write の中で呼びます"
      raise Audit::Error, "監査証跡の検索はアクセスログを残すため、書き込みの処理で呼びます" if scope.read_only

      result = ApplicationRecord.lease_connection.exec_query(sql, "Audit::Search",
                                                             [ Integer(study_id), JSON.generate(filters), Integer(cursor || 0), limit, desc ])
      rows = result.cast_values.map { |values| result.columns.zip(values).to_h }
      rows = rows.map { |r| r.merge("old_value" => json(r["old_value"]), "new_value" => json(r["new_value"])) } if key == "seq"
      rows = rows.map { |r| r.merge("filters" => json(r["filters"]), "returned" => json(r["returned"])) } if key == "id"
      Page.new(rows:, next_cursor: rows.size == limit ? rows.last[key] : nil)
    end

    def json(value) = value.is_a?(String) ? JSON.parse(value) : value
  end
end
