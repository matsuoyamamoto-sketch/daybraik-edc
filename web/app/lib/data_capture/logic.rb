# frozen_string_literal: true

module DataCapture
  # フォームの表示条件（show_if）と自動計算（derivation）の評価（DS-05 6 章の 3・4、13 章。2026-12-07 の決定: 画面でもサーバで評価する）。
  # EC-DSL の Ruby 版（lib/edc_spec/ecdsl.rb）で、値の型は DS-06 4.3、参照の解決は DS-06 4.2（Context が別のフォームの値を渡す）。
  #
  #   result = DataCapture::Logic.evaluate(defn:, form_oid:, rows:, context:)
  #   rows    … { "GROUP" => [{ row_no: 1, values: { "ITEM" => { value: "…", state: "value" } } }, …] }（削除した行は入れない）
  #   context … { "IC.DSSTDAT" => "2027-01-05", "SYS.ENRLDT" => "2027-01-05", … }（別のフォームの値。型は 4.3 のとおり）
  #   result.hidden  … 非表示のセルの Set（"GROUP.行.ITEM"）。show_if が偽のときだけ非表示（不明は表示）
  #   result.derived … { "GROUP.行.ITEM" => Normalize::Value か nil }（自動計算の項目の値。計算できなければ nil）
  #
  # 非表示の項目の値は、ほかの式の評価では不明（nil）にする（DS-06 4.2）。表示と計算が互いに依存するため、変わらなくなるまで繰り返す（最大 4 回）
  module Logic
    Result = Data.define(:hidden, :derived, :errors) do
      def hidden?(key) = hidden.include?(key)
    end

    MAX_PASSES = 4
    @parsed = {}
    @mutex = Mutex.new

    module_function

    def cell_key(group, row_no, item) = "#{group}.#{row_no}.#{item}"

    # 式の構文木（式ごとに覚える）。構文の誤りは nil（spec の lint が先に止める）
    def parse(src)
      @mutex.synchronize do
        return @parsed[src] if @parsed.key?(src)

        @parsed.shift if @parsed.size >= 2000
        @parsed[src] = begin
          Ecdsl.parse(src)
        rescue Ecdsl::DslError
          nil
        end
      end
    end

    # 式が参照する FORM.ITEM（@EVENT を含む）・SYS.*
    def refs(src) = parse(src)&.last || []

    # フォームの項目の式が参照する、ほかのフォームの参照（Context が読む）
    def external_refs(defn, form_oid)
      defn.items_of(form_oid).flat_map { [ _1.show_if, _1.derivation ].compact }.flat_map { refs(_1) }
          .reject { !_1.include?("@") && _1.start_with?("#{form_oid}.") }.uniq
    end

    # EC-DSL の値（DS-06 4.3）。未実施・空欄は nil
    def typed(item, defn, cell)
      return nil if cell.nil? || cell[:state] == "not_done" || cell[:value].nil?

      v = cell[:value]
      case item.data_type
      when "integer" then Integer(v, 10)
      when "float" then Float(v)
      when "single_choice" then code(item, defn, v)
      when "multi_choice" then v.split(",").map { code(item, defn, _1) }
      else v
      end
    rescue ArgumentError, TypeError
      nil
    end

    def code(item, defn, v) = defn.codelist_integer?(item.codelist) ? Integer(v, 10) : v

    def evaluate(defn:, form_oid:, rows:, context:)
      items = defn.items_of(form_oid).reject(&:retired?)
      logic = items.select { _1.show_if || _1.derivation }
      return Result.new(hidden: Set.new, derived: {}, errors: {}) if logic.empty?

      hidden = Set.new
      derived = {}
      errors = {}
      MAX_PASSES.times do
        data = base_data(defn, form_oid, rows, context, hidden, derived)
        new_hidden = Set.new
        new_derived = {}
        logic.each do |item|
          each_row(rows, item) do |row_no, index|
            key = cell_key(item.group_oid, row_no, item.oid)
            scope = item.repeating ? data.merge(Ecdsl::CTX_ROW => index + 1, Ecdsl::CTX_TARGET_GROUP => item.group_oid) : data
            if item.show_if && run(item.show_if, scope, errors, key).equal?(false)
              new_hidden << key
              next
            end
            new_derived[key] = derive(item, defn, run(item.derivation, scope, errors, key)) if item.derivation
          end
        end
        stable = new_hidden == hidden && new_derived == derived
        hidden = new_hidden
        derived = new_derived
        break if stable
      end
      Result.new(hidden:, derived:, errors:)
    end

    # 繰り返しでないグループは行 1（記録がなくても評価する）、繰り返しグループは削除していない行ごと
    def each_row(rows, item)
      if item.repeating
        (rows[item.group_oid] || []).each_with_index { |r, i| yield r[:row_no], i }
      else
        yield 1, 0
      end
    end

    def base_data(defn, form_oid, rows, context, hidden, derived)
      data = context.dup
      data[Ecdsl::CTX_GROUPS] = defn.ecdsl_groups
      defn.items_of(form_oid).each do |item|
        values = (item.repeating ? (rows[item.group_oid] || []) : [ (rows[item.group_oid] || []).first || { row_no: 1, values: {} } ])
                 .map do |r|
          key = cell_key(item.group_oid, r[:row_no], item.oid)
          next nil if hidden.include?(key)

          derived.key?(key) ? typed(item, defn, derived[key] && { value: derived[key].value, state: "value" }) : typed(item, defn, r[:values][item.oid])
        end
        data[item.key] = item.repeating ? values : values.first
      end
      data
    end

    def run(src, data, errors, key)
      node = parse(src)&.first
      if node.nil?
        errors[key] = I18n.t("data_capture.errors.expression")
        return nil
      end
      Ecdsl.evaluate(node, data)
    rescue Ecdsl::DslError => e
      errors[key] = I18n.t("data_capture.errors.evaluation", message: e.message)
      nil
    end

    # 計算の結果を項目の型の値にする。型が合わなければ nil（自動計算の値なし）
    def derive(item, defn, result)
      return nil if result.nil? || result == true || result == false || result.is_a?(Array)

      raw = case item.data_type
      when "integer"
              return nil unless result.is_a?(Numeric) && result.to_r.denominator == 1

              result.to_i.to_s
      when "float"
              return nil unless result.is_a?(Numeric) && result.to_f.finite?

              decimal_text(BigDecimal(result.to_s), item.spec["significant_digits"])
      else result.to_s
      end
      value, error = Normalize.call(item.with(spec: item.spec.except("range")), defn, raw)
      error ? nil : value
    end

    # 小数の表記。significant_digits があればその桁に偶数丸めして 0 で埋める（22.857 → 22.86、2 → 2.00）
    def decimal_text(d, digits)
      return d.to_s("F") unless digits

      int, frac = d.round(digits, :half_even).to_s("F").split(".")
      digits.zero? ? int : "#{int}.#{frac.to_s.ljust(digits, '0')[0, digits]}"
    end
  end
end
