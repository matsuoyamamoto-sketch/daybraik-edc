# frozen_string_literal: true

module DataCapture
  # フォームのプレビュー（DS-03 11 章、URS-REL-003。2026-12-13 のユーザーの選択）: 版の spec のフォームに、画面で入れた値（保存しない）を当てて、
  # 入力の誤り（型・許容範囲）・表示条件・自動計算と、そのフォームを対象にするエディットチェックの判定を返す。何も書かない。
  # 症例はないため、ほかのフォーム・ほかの Visit（@VISIT）・システムの値（SYS.）は空として評価し、使った参照を external で返す
  #
  #   rows = { "GROUP" => [{ "key" => "1", "values" => { "ITEM" => { "value" => "120", "not_done" => false } } }, …] }（画面の行の順）
  #   result = DataCapture::Preview.evaluate(defn, form_oid: "VS", rows:, checks: true)
  #   result[:hidden]       … 非表示のセル（"GROUP.行の名前.ITEM"）
  #   result[:derived]      … 自動計算の値 { セル => 文字 or nil }
  #   result[:errors]       … 式の評価の誤り { セル => 文 }
  #   result[:input_errors] … 入力の誤り（保存できない値。型・桁・許容範囲）{ セル => 文 }
  #   result[:checks]       … checks: true のときだけ。対象のフォームの有効なチェックの判定
  #                           [{ oid:, cell:, outcome: pass | fail | skip | void, message:, external: [参照], error: }]
  module Preview
    MAX_ROWS = 200 # 繰り返しグループの行の上限（プレビューで試す分）

    module_function

    def evaluate(defn, form_oid:, rows:, checks: false)
      form = defn.form(form_oid) or raise ArgumentError, "unknown form #{form_oid}"
      names, cells, input_errors = read_rows(defn, form_oid, form, rows)
      result = Logic.evaluate(defn:, form_oid:, rows: cells, context: {})
      rekey = ->(key) { g, n, i = key.split(".", 3); "#{g}.#{names.dig(g, n.to_i) || n}.#{i}" }
      out = { hidden: result.hidden.map(&rekey).sort, derived: result.derived.to_h { |k, v| [ rekey.call(k), v&.value ] },
              errors: result.errors.transform_keys(&rekey), input_errors: input_errors.transform_keys(&rekey) }
      out[:checks] = check_results(defn, form_oid, cells, result, rekey) if checks
      out
    end

    # 画面の行を Logic の形にする。行番号はグループごとに画面の順で 1 から振り、画面の行の名前を覚える。繰り返しでないグループは行 1 だけ
    def read_rows(defn, form_oid, form, rows_in)
      rows_in = rows_in.to_unsafe_h if rows_in.respond_to?(:to_unsafe_h)
      rows_in = {} unless rows_in.is_a?(Hash)
      names = {}
      cells = {}
      errors = {}
      form["item_groups"].each do |g|
        list = Array(rows_in[g["oid"]]).map { _1.respond_to?(:to_unsafe_h) ? _1.to_unsafe_h : _1 }.select { _1.is_a?(Hash) }
        list = [ { "key" => "1" } ] if list.empty? && g["repeating"] != true
        list = list.first(g["repeating"] == true ? MAX_ROWS : 1)
        names[g["oid"]] = {}
        cells[g["oid"]] = list.each_with_index.map do |r, index|
          row_no = index + 1
          names[g["oid"]][row_no] = (r["key"].presence || row_no).to_s
          values = {}
          (r["values"].respond_to?(:to_unsafe_h) ? r["values"].to_unsafe_h : r["values"] || {}).each do |item_oid, c|
            item = defn.item(form_oid, item_oid.to_s)
            next unless item && item.group_oid == g["oid"] && !item.derivation && c.is_a?(Hash)

            values[item.oid] = cell(item, defn, c, errors, Logic.cell_key(g["oid"], row_no, item.oid))
          end
          { row_no:, values: }
        end
      end
      [ names, cells, errors ]
    end

    def cell(item, defn, c, errors, key)
      return { value: nil, state: "not_done" } if c["not_done"] == true || c["not_done"].to_s == "true"

      value, error = Normalize.call(item, defn, c["value"])
      errors[key] = error if error
      { value: value&.value, state: "value" }
    end

    # 対象のフォームの有効なチェックを、行ごと（繰り返しでないグループは行 1）に評価する（Checks::Evaluate と同じ規則。対象が非表示なら void）
    def check_results(defn, form_oid, cells, logic, rekey)
      index = Checks::Index.for(defn)
      index.checks.select { _1.active && _1.target_form == form_oid }.flat_map do |check|
        rows = cells[check.target_group] || []
        rows = rows.first(1) unless check.repeating
        rows.each_with_index.map do |row, i|
          cell = Logic.cell_key(check.target_group, row[:row_no], check.target_item)
          base = { oid: check.oid, cell: rekey.call(cell), message: Presenter.text(check.message), external: [], error: nil }
          next base.merge(outcome: "void") if logic.hidden?(cell)

          ctx, external = context(check, defn, form_oid, cells, logic, i)
          outcome, error = run(check, ctx)
          base.merge(outcome:, external:, error:)
        end
      end
    end

    def context(check, defn, form_oid, cells, logic, index)
      external = []
      ctx = check.data_keys.to_h do |key|
        value = resolve(key, defn, form_oid, cells, logic)
        external << key if value == :external
        [ key, value == :external ? empty_for(key, defn) : value ]
      end
      external |= check.anchor_refs # in_window の起点（Visit ごとの window.anchor）
      ctx[Ecdsl::CTX_GROUPS] = defn.ecdsl_groups
      ctx.update(Ecdsl::CTX_ROW => index + 1, Ecdsl::CTX_TARGET_GROUP => check.target_group) if check.repeating
      [ ctx, external.uniq ]
    end

    # 同じフォームの参照（Visit の指定なし）だけ、画面の値で解決する。非表示のセルは不明（nil）、自動計算の項目は計算した値
    def resolve(key, defn, form_oid, cells, logic)
      return :external if key.start_with?("SYS.") || key.include?("@")

      f, i = key.split(".", 2)
      return :external unless f == form_oid

      item = defn.item(f, i) or return nil
      values = (cells[item.group_oid] || []).map do |row|
        cell_key = Logic.cell_key(item.group_oid, row[:row_no], item.oid)
        next nil if logic.hidden?(cell_key)

        cell = item.derivation ? { value: logic.derived[cell_key]&.value, state: "value" } : row[:values][item.oid]
        Logic.typed(item, defn, cell)
      end
      item.repeating ? values : values.first
    end

    def empty_for(key, defn)
      f, i = key.split("@").first.split(".", 2)
      defn.item(f, i)&.repeating ? [] : nil
    end

    def run(check, ctx)
      return [ "skip", "parse" ] if check.parse_error

      [ Ecdsl.run_check(check.condition, check.assertion, ctx), nil ]
    rescue Ecdsl::DslError => e
      [ "skip", e.message ]
    end
  end
end
