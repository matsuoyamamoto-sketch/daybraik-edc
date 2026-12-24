# frozen_string_literal: true

module Sdv
  # SDV の後に修正された項目の「SDV した値」（DS-10 5.3: 監査証跡の版の差分を示す）。値の監査証跡（item_data.create・update の
  # new_value に値・状態・版がある）から、SDV を記録した版の値を引く。Db::Scope の中で呼ぶ
  #
  #   Sdv::Modified.values(study_id, { item_data_id => 記録した版 })   # => { item_data_id => { value:, state: } }
  #   Sdv::Modified.format(defn, form_oid, item_oid, value, state)     # 画面の表示（選択肢はコードと表示、未実施）
  module Modified
    VALUES_SQL = <<~SQL.squish
      SELECT target_id, new_value FROM audit_events
       WHERE study_id = $1 AND target_type = 'item_data' AND target_id = ANY ($2::bigint[]) AND new_value ? 'version'
    SQL

    module_function

    def values(study_id, versions)
      return {} if versions.empty?

      rows = ApplicationRecord.lease_connection.select_rows(VALUES_SQL, "Sdv", [ study_id, "{#{versions.keys.join(',')}}" ])
      rows.each_with_object({}) do |(id, json), out|
        v = json.is_a?(String) ? JSON.parse(json) : json
        id = id.to_i
        out[id] = { value: v["value"], state: v["state"] } if v["version"].to_i == versions[id]
      end
    end

    def format(defn, form_oid, item_oid, value, state)
      return I18n.t("sdv.not_done") if state == "not_done"
      return "" if value.nil?

      item = defn&.item(form_oid, item_oid)
      cl = item&.codelist
      return value.to_s unless cl

      codes = defn.codes(cl).index_by { _1["code"] }
      list = value.to_s.start_with?("[") ? (JSON.parse(value) rescue [ value ]) : [ value ]
      ListText.join(list.map { |c| (d = DataCapture::Presenter.text(codes[c.to_s]&.dig("decode"))) ? "#{c} #{d}" : c.to_s }, :comma)
    end
  end
end
