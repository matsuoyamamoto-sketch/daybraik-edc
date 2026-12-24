# frozen_string_literal: true

module DataCapture
  # 画面の入力（未保存）を保存済みの行に重ねて、表示条件と自動計算を評価する（DS-05 13 章: 画面でも評価し、保存時にサーバで再評価）。
  # 読み取りだけ。正規化できない入力は不明（nil）として評価する
  #
  #   result, ids = DataCapture::Draft.evaluate(state, rows_in)
  #   rows_in … SaveForm と同じ形（{ "GROUP" => [{ "row_no" => 1 | "key" => "n1", "values" => {…} }] }）
  #   ids     … { 仮の行番号 => 画面の行の名前 }（Presenter.logic で画面のキーに戻す）
  module Draft
    module_function

    def evaluate(state, rows_in)
      defn = state.defn
      rows = state.live_rows.transform_values { |list| list.map { |r| r.merge(values: r[:values].dup) } }
      groups = defn.form(state.form_oid)["item_groups"].index_by { _1["oid"] }
      # 繰り返しでないグループは、保存前も行 1 があるものとして扱う（SaveForm と同じ）
      groups.each { |g, gdef| rows[g] = [ { row_no: 1, values: {} } ] if gdef["repeating"] != true && rows[g].blank? }
      next_no = state.rows.transform_values { |list| list.map { _1[:row_no] }.max || 0 }
      ids = {}
      rows_in = rows_in.to_unsafe_h if rows_in.respond_to?(:to_unsafe_h)
      (rows_in || {}).each do |g, list|
        next unless groups.key?(g)

        Array(list).each do |r|
          r = r.respond_to?(:to_unsafe_h) ? r.to_unsafe_h : r.to_h
          if r["row_no"].present? && r["removed"].to_s == "true" # 画面で削除の印を付けた行（未保存）は評価に入れない
            rows[g]&.reject! { _1[:row_no] == r["row_no"].to_i }
            next
          end
          row = if r["row_no"].present?
                  (rows[g] ||= []).find { _1[:row_no] == r["row_no"].to_i }
          else
                  next if groups[g]["repeating"] != true

                  next_no[g] = (next_no[g] || 0) + 1
                  ids[next_no[g]] = r["key"].to_s
                  { row_no: next_no[g], values: {} }.tap { (rows[g] ||= []) << _1 }
          end
          next unless row

          (r["values"] || {}).each do |item_oid, c|
            c = c.respond_to?(:to_unsafe_h) ? c.to_unsafe_h : c.to_h
            item = defn.item(state.form_oid, item_oid) or next
            next if item.derivation

            row[:values][item_oid] = cell(item, defn, c, row[:values][item_oid])
          end
        end
      end
      [ Logic.evaluate(defn:, form_oid: state.form_oid, rows:, context: state.context), ids ]
    end

    def cell(item, defn, c, stored)
      return { value: nil, state: "not_done" } if c["not_done"] == true || c["not_done"].to_s == "true"

      value, = Normalize.call(item, defn, c["value"], stored: stored&.dig(:value))
      { value: value&.value, state: "value" }
    end
  end
end
