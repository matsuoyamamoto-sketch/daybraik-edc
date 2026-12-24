# frozen_string_literal: true

require_relative "elements"
require_relative "ecdsl"
require_relative "randomizations"

module EdcSpec
  # 差分と移行の分類（DS-03 6 章）
  #
  #   EdcSpec::Diff.changes(base_elements, new_elements)   # => [Change, ...]（新しい spec の順、削除は最後）
  #   EdcSpec::Diff.classify(kind, op, old, new)            # => [移行の分類, 注意の一覧]
  #
  # 分類（migration）: relabel（付け替えだけ）・add・retire・constraint（値は変わらない）・recheck（計算・チェックをやり直す）・
  # not_allowed（公開版がある試験では不可。新しい OID の要素を作り、古い要素を retired にする）。
  # 1 つの要素に複数の分類が当たるときは強い方（not_allowed > recheck > constraint > add・retire > relabel）。
  # 表（DS-03 6.2）にない属性の変更は not_allowed とする（安全側。スキーマに属性を足したら、ここに分類を足す）。
  module Diff
    RANK = { "relabel" => 1, "add" => 2, "retire" => 2, "constraint" => 3, "recheck" => 4, "not_allowed" => 5 }.freeze
    KIND_LABEL = { "study" => "試験", "codelist" => "コードリスト", "event" => "Visit", "form" => "フォーム", "item" => "項目",
                   "check" => "エディットチェック", "randomization" => "割付", "role" => "ロール" }.freeze

    W_AI = "AI に渡す値が変わります（ai_exposure・identifiable）"
    W_SDV = "署名・SDV の対象が変わります（記録済みの署名・SDV は残る。DS-11 決定 7）"
    W_ROLE = "既存の付与の権限が変わります（DS-11 7.3）"
    W_RETENTION = "保存年数を短くしています（DS-13）"
    W_CUTOFF = "データの出力のカットオフの扱いが変わります（DS-12 決定 24。DB の値は変わらない）"
    W_RAND = "割付を足しています。足した割付の群・対象の症例は、この版の公開の後に割り付けます（DS-09 決定 22・23）"

    # 属性ごとの分類（6.2 の表）。値が [分類, 注意] のものは注意も返す
    ITEM = {
      "label" => "relabel", "help" => "relabel", "control" => "relabel", "cdash" => "relabel", "sdtm" => "relabel",
      "not_submitted" => "relabel", "source" => "relabel", "origin" => "relabel",
      "identifiable" => [ "relabel", W_AI ], "ai_exposure" => [ "relabel", W_AI ], "sdv" => [ "relabel", W_SDV ],
      "range" => "constraint", "required" => "constraint", "length" => "constraint", "significant_digits" => "constraint",
      "allow_unknown" => "constraint", "cutoff_date" => [ "relabel", W_CUTOFF ], "cutoff_end" => [ "relabel", W_CUTOFF ],
      "show_if" => "recheck", "derivation" => "recheck",
      "data_type" => "not_allowed", "codelist" => "not_allowed", "unit" => "not_allowed", "item_group" => "not_allowed",
      "retired" => "retire"
    }.freeze
    FORM = { "name" => "relabel", "instructions" => "relabel", "domains" => "relabel", "source" => "relabel", "origin" => "relabel",
             "sdv" => [ "relabel", W_SDV ], "retired" => "retire" }.freeze
    GROUP = { "label" => "relabel", "layout" => "relabel", "sample_rows" => "relabel", "summary_items" => "relabel", "items" => "relabel",
              "repeating" => "not_allowed" }.freeze
    EVENT = { "name" => "relabel", "visitnum" => "relabel", "source" => "relabel", "window" => "recheck",
              "max_repeats" => "constraint", "allow_after_end" => "constraint",
              "type" => "not_allowed", "repeating" => "not_allowed", "retired" => "retire" }.freeze
    CODELIST = { "name" => "relabel", "cdisc_ct" => "relabel", "data_type" => "not_allowed" }.freeze
    CODE = { "decode" => "relabel", "submission_value" => "relabel", "ct_code" => "relabel", "retired" => "retire" }.freeze
    STUDY = { "name" => "relabel", "protocol" => "relabel", "languages" => "relabel", "ai" => "relabel", "phase" => "relabel",
              "retention_years" => "relabel", "signatures" => [ "relabel", W_SDV ], "sdv" => [ "relabel", W_SDV ],
              "visit_schedule" => "relabel", # 入力の猶予日数（DS-05 7.2）。予定の印とまとめメールが変わるだけ
              "regulatory_category" => "not_allowed", "blinding" => "not_allowed", "oid" => "not_allowed",
              "subjects" => "not_allowed" }.freeze
    ROLE = { "name" => [ "relabel", W_ROLE ], "permissions" => [ "relabel", W_ROLE ], "blinded" => [ "relabel", W_ROLE ],
             "site_scoped" => [ "relabel", W_ROLE ], "retired" => "retire" }.freeze

    Change = Data.define(:key, :kind, :op, :path, :summary, :attributes, :migration, :notes) do
      def breaking? = migration == "not_allowed"

      def to_h
        { "key" => key, "kind" => kind, "op" => op, "path" => path, "summary" => summary, "attributes" => attributes,
          "migration" => migration, "breaking" => breaking?, "notes" => notes }
      end
    end

    module_function

    # 削除の印（removed）はどちらの側でも「ない」として比べる
    def changes(base_elements, new_elements)
      base = base_elements.reject(&:removed).to_h { [ _1.key, _1 ] }
      live = new_elements.reject(&:removed)
      now = live.to_h { [ _1.key, _1 ] }
      out = live.filter_map do |e|
        b = base[e.key]
        if b.nil? then change(e, "add", nil, e.content)
        elsif b.sha256 != e.sha256 then change(e, "change", b.content, e.content)
        end
      end
      out + base.values.reject { now.key?(_1.key) }.map { change(_1, "remove", _1.content, nil) }
    end

    def change(e, op, old, new)
      migration, notes, attrs = classify(e.kind, op, old, new)
      Change.new(key: e.key, kind: e.kind, op:, path: e.path, summary: summary(e, op, attrs), attributes: attrs, migration:, notes:)
    end

    def summary(e, op, attrs)
      name = e.key.include?(":") ? " #{e.key.split(':', 2).last}" : ""
      label = "#{KIND_LABEL.fetch(e.kind)}#{name}"
      case op
      when "add" then "#{label} を追加"
      when "remove" then "#{label} を削除"
      else "#{label} を変更（#{attrs.join('・')}）"
      end
    end

    # => [分類, 注意の一覧, 変わった属性の一覧]
    def classify(kind, op, old, new)
      case op
      when "add"
        return [ "recheck", [], [] ] if kind == "check"
        return [ "add", [ W_RAND ], [] ] if kind == "randomization" # 割付のない試験に後から足せる（DS-09 決定 22）

        [ "add", [], [] ]
      when "remove" then [ "not_allowed", [], [] ]
      else classify_change(kind, old, new)
      end
    end

    def classify_change(kind, old, new)
      found = [] # [分類, 注意 or nil, 属性]
      case kind
      when "item" then by_table(ITEM, old, new, found)
      when "form" then form(old, new, found)
      when "event" then event(old, new, found)
      when "codelist" then codelist(old, new, found)
      when "check" then changed_keys(old, new).each { found << [ "recheck", nil, _1 ] }
      when "randomization" then randomization(old, new, found)
      when "study"
        by_table(STUDY, old, new, found)
        if old["retention_years"].is_a?(Integer) && new["retention_years"].is_a?(Integer) && new["retention_years"] < old["retention_years"]
          found << [ "relabel", W_RETENTION, "retention_years" ]
        end
      when "role" then by_table(ROLE, old, new, found)
      else changed_keys(old, new).each { found << [ "not_allowed", nil, _1 ] }
      end
      migration = found.map(&:first).max_by { RANK.fetch(_1) } || "relabel"
      [ migration, found.filter_map { _1[1] }.uniq, found.map(&:last).uniq ]
    end

    # 割付（DS-09 決定 22・23。2026-12-17 のユーザーの決定「足すことだけ許す」）: 群の項目は変えられない。すでにある割付（id ごと）は
    # 設計（id・stage・cohorts・target を除く）と段と再割付の対象を変えられず、群は足すだけ。決まった群（群ごと）は変えられない。
    # 新しい割付（2 段目からの割付も）・決まった群は add。
    # 割付が 1 つの形（randomization）から群ごとの形（randomizations）へは、id R1 の割付が前の設計のままなら足したものとする
    def randomization(old, new, found)
      before = rand_shape(old)
      after = rand_shape(new)
      if before[:cohort_item] && before[:cohort_item] != after[:cohort_item]
        found << [ "not_allowed", nil, "cohort_item" ]
      elsif before[:cohort_item].nil? && after[:cohort_item]
        found << [ "add", W_RAND, "cohort_item" ]
      end
      before[:list].each do |id, e|
        now = after[:list][id]
        if now.nil? || Randomizations.core(now) != Randomizations.core(e) || now.fetch("stage", 1) != e.fetch("stage", 1) ||
           now["target"] != e["target"] || (e.key?("cohorts") && !(Array(e["cohorts"]) - Array(now["cohorts"])).empty?)
          found << [ "not_allowed", nil, "list[#{id}]" ]
        elsif Array(now["cohorts"]) != Array(e["cohorts"])
          found << [ "add", W_RAND, "list[#{id}]" ]
        end
      end
      (after[:list].keys - before[:list].keys).each { found << [ "add", W_RAND, "list[#{_1}]" ] }
      before[:fixed].each { |c, fa| found << [ "not_allowed", nil, "fixed_arms[#{c}]" ] if after[:fixed][c] != fa }
      (after[:fixed].keys - before[:fixed].keys).each { found << [ "add", nil, "fixed_arms[#{_1}]" ] }
    end

    # 割付の要素の中身を同じ形に（1 つの形は id R1 の割付 1 つ。群の属性はない）
    def rand_shape(content)
      c = content || {}
      if c.key?("list")
        { cohort_item: c["cohort_item"], list: Array(c["list"]).to_h { [ _1["id"], _1 ] },
          fixed: Array(c["fixed_arms"]).to_h { [ _1["cohort"], _1 ] } }
      else
        { cohort_item: nil, list: { Randomizations::SINGLE_ID => c }, fixed: {} }
      end
    end

    def changed_keys(old, new)
      (old.keys | new.keys).reject { old[_1] == new[_1] }
    end

    def by_table(table, old, new, found, prefix = "")
      changed_keys(old, new).each do |k|
        rule = table.fetch(k, "not_allowed")
        migration, note = rule.is_a?(Array) ? rule : [ rule, nil ]
        found << [ migration, note, "#{prefix}#{k}" ]
      end
    end

    def form(old, new, found)
      by_table(FORM, old.except("item_groups"), new.except("item_groups"), found)
      og = old["item_groups"].to_h { [ _1["oid"], _1 ] }
      ng = new["item_groups"].to_h { [ _1["oid"], _1 ] }
      found << [ "relabel", nil, "item_groups の順" ] if og.keys & ng.keys != ng.keys & og.keys
      ng.each do |oid, g|
        if og.key?(oid) then by_table(GROUP, og[oid].except("oid"), g.except("oid"), found, "item_groups[#{oid}].")
        else found << [ "add", nil, "item_groups[#{oid}]" ]
        end
      end
      (og.keys - ng.keys).each { found << [ "not_allowed", nil, "item_groups[#{_1}]" ] }
    end

    def event(old, new, found)
      by_table(EVENT, old.except("forms"), new.except("forms"), found)
      ref = ->(x) { x.is_a?(Hash) ? [ x["form"], x["retired"] ] : [ x, nil ] }
      of = (old["forms"] || []).map(&ref).to_h
      nf = (new["forms"] || []).map(&ref).to_h
      found << [ "relabel", nil, "forms の順" ] if of.keys & nf.keys != nf.keys & of.keys
      nf.each do |fo, ret|
        if !of.key?(fo) then found << [ "add", nil, "forms[#{fo}]" ]
        elsif of[fo] != ret then found << [ "retire", nil, "forms[#{fo}]" ]
        end
      end
      (of.keys - nf.keys).each { found << [ "not_allowed", nil, "forms[#{_1}]" ] }
    end

    def codelist(old, new, found)
      by_table(CODELIST, old.except("items"), new.except("items"), found)
      oi = old["items"].to_h { [ Ecdsl.py_str(_1["code"]), _1 ] }
      ni = new["items"].to_h { [ Ecdsl.py_str(_1["code"]), _1 ] }
      found << [ "relabel", nil, "items の順" ] if oi.keys & ni.keys != ni.keys & oi.keys
      ni.each do |code, i|
        if oi.key?(code) then by_table(CODE, oi[code], i, found, "items[#{code}].")
        else found << [ "add", nil, "items[#{code}]" ]
        end
      end
      (oi.keys - ni.keys).each { found << [ "not_allowed", nil, "items[#{_1}]" ] }
    end
  end
end
