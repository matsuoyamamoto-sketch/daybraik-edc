# frozen_string_literal: true

module DataCapture
  # 画面（React）に渡す形（DS-05 13 章）。文言は利用者の言語（spec の LocalizedText。なければ日本語）
  module Presenter
    module_function

    def text(value, locale = I18n.locale)
      case value
      when Hash then value[locale.to_s].presence || value["ja"].presence || value.values.compact.first
      when nil then nil
      else value.to_s
      end
    end

    # フォームの定義: グループと項目（使用終了の項目は、保存済みの値の表示のために retired を付けて渡す）
    def form_definition(defn, form_oid)
      form = defn.form(form_oid)
      {
        oid: form_oid, name: text(form["name"]), instructions: text(form["instructions"]), version: defn.label,
        groups: form["item_groups"].map do |g|
          { oid: g["oid"], label: text(g["label"]), repeating: g["repeating"] == true, layout: g["layout"] || "vertical",
            summary_items: g["summary_items"], items: g["items"].map { item_definition(defn, defn.item(form_oid, _1["oid"])) } }
        end
      }
    end

    def item_definition(defn, item)
      s = item.spec
      {
        oid: item.oid, label: text(s["label"]), data_type: item.data_type, required: item.required?, control: s["control"] || "auto",
        unit: text(s["unit"]), help: text(s["help"]), length: s["length"], significant_digits: s["significant_digits"],
        allow_unknown: item.data_type == "partial_date" ? (s["allow_unknown"] || "day") : nil,
        range: s["range"], show_if: item.show_if, derivation: item.derivation, retired: item.retired?,
        choices: item.codelist ? defn.codes(item.codelist).map { { code: _1["code"], label: text(_1["decode"]), retired: _1["retired"] } } : nil
      }
    end

    # 保存済みの行（削除した行を含む）。entry_status は行ごとに入力完了にするフォームの行だけ（DS-05 決定 12）。
    # reason_required はその行の保存済みの値を変える・行を削除するのに理由が要るか（一度でも入力完了にした。DS-05 決定 13）
    def rows(state)
      state.rows.transform_values do |list|
        list.map do |r|
          { id: r[:row_no].to_s, row_no: r[:row_no], removed: r[:removed], remove_reason: r[:remove_reason],
            entry_status: r[:entry_status], completed_at: r[:completed_at]&.iso8601, completed_by: r[:completed_by],
            reason_required: state.reason_required?(r),
            values: r[:values].transform_values { { value: _1[:value], state: _1[:state], source: _1[:source], version: _1[:version] } } }
        end
      end
    end

    # 表示条件と自動計算の結果。キーは画面の行の名前（保存済みは行番号、新しい行は仮の名前）で返す
    def logic(result, ids = {})
      rekey = ->(key) { g, n, i = key.split(".", 3); "#{g}.#{ids.fetch(n.to_i, n)}.#{i}" }
      { hidden: result.hidden.map(&rekey).sort,
        derived: result.derived.to_h { |k, v| [ rekey.call(k), v&.value ] },
        errors: result.errors.transform_keys(&rekey) }
    end

    def form_instance(fi)
      return nil unless fi

      { id: fi.id, entry_status: fi.entry_status, lock_version: fi.lock_version, completed_at: fi.completed_at&.iso8601,
        completed_by: fi.completer&.display_name, version_id: fi.study_version_id }
    end
  end
end
