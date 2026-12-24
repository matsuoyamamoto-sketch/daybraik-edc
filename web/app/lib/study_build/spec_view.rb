# frozen_string_literal: true

module StudyBuild
  # spec のビューアーの画面の値（DS-03 決定 7、11 章）。正規化した spec（版の spec_json）から、DM が読める表を作る。
  # 業務データは読まない（spec だけ）。文言は画面の言語（I18n.locale。spec に英語がなければ日本語）
  #
  #   view = StudyBuild::SpecView.new(version.spec_json, base: version.based_on&.spec_json)
  #   view.props                          # => { study:, events:, forms:, subjects:, codelists:, checks:, changes: }
  #   view.expression("DM.AGE >= 18", form: "DM")  # => "「年齢（同意取得時）」 ≥ 18"（読める形。構文の誤りは nil）
  #   view.place("item:AE.AETERM")        # => { group: "AE 有害事象", order: 3, name: "AETERM 有害事象名" }（要素の読める置き場所）
  #   view.attr_rows("item:AE.AETERM", old, new)  # => 変わった属性の前と後（old が nil なら new のすべての属性）
  #
  # 式の読める形（決定 7）は、項目の参照を項目のラベル（ほかのフォームの項目はフォームの名前も）に、選択肢のコードを表示の文字に、
  # 関数を文に置き換える。元の式も並べて出す（読める形は説明であり、判定は元の式で行う）
  #
  # コードリストは spec のコードリストの後に、割付の群のコードリスト（CL.ARM。randomization.arms から自動。auto: true）を足す。
  # subjects は出力の症例の表（SUBJECTS）の列と値の出どころ（フォームのタブの「症例」の枠の「症例情報」。2026-12-17 のユーザーの決定）。
  # フォームの common は、出力がそのフォームのデータセットに自動で付ける列（共通の列。DS-12 6.2）と値の出どころ。固定の列と NOTDONE は
  # DB の export_datasets・export_columns（出力と同じ関数）から、入力の状態・カットオフの列は出力と同じ定数から作る（2026-12-17）
  class SpecView
    EXPRESSION_ATTRS = %w[show_if derivation condition assert].freeze
    # 属性の値（ハッシュ）を出す並び。DB（jsonb）はキーを並べ替えて持つため、前と後でキーの並びが入れ替わらないように決めておく
    # （ここにないキーは名前の順）。2026-12-12 に画面編集の確かめで、許容範囲の前が「max, min」・後が「min, max」になったのを直した
    VALUE_KEY_ORDER = %w[min max].freeze
    ORDER_PATH = /\A(items|item_groups|forms) の順\z/
    MEMBER_PATH = /\A(items|item_groups|forms)\[([^\]]+)\](?:\.(.+))?\z/
    CMP_SYMBOLS = { "==" => "=", "!=" => "≠", "<" => "<", "<=" => "≤", ">" => ">", ">=" => "≥" }.freeze
    LEVEL = { or: 1, and: 2, not: 3, cmp: 4, add: 5, mul: 6, neg: 7 }.freeze
    PLACE_KINDS = %w[study event codelist form item check randomization role].freeze
    # 共通の列: 出力と同じ DB の関数で、データセットごとの列（項目の列も。CUTITEMS の長さと CUTONGO の有無に使う）を取る
    COMMON_SQL = <<~SQL.squish
      SELECT d.form_oid, d.dataset, c.seq, c.name, c.item_oid, c.label_ja, c.label_en, c.sas_type, c.sas_length
        FROM export_datasets($1::jsonb) d JOIN export_columns($1::jsonb) c ON c.dataset = d.dataset
       ORDER BY d.seq, c.seq
    SQL

    def initialize(spec, base: nil, lang: I18n.locale.to_s)
      @spec = spec || {}
      @base = base
      @lang = lang == "en" ? "en" : "ja"
      @forms = (@spec["forms"] || []).to_h { [ _1["oid"], _1 ] }
      @items = {}
      @forms.each_value do |f|
        f["item_groups"].each { |g| g["items"].each { |it| @items["#{f['oid']}.#{it['oid']}"] = it } }
      end
      @codelists = (@spec["codelists"] || []).to_h { [ _1["oid"], _1 ] }
      @events = (@spec["events"] || []).to_h { [ _1["oid"], _1 ] }
    end

    def props
      { study: study_props, events: event_rows, forms: form_rows, subjects: subject_rows, codelists: codelist_rows, checks: check_rows,
        changes: change_rows }
    end

    # 多言語のテキスト（文字列か {ja, en}）を画面の言語で
    def text(value)
      case value
      when Hash then Localized.text(value, @lang)
      when nil then nil
      else value.to_s
      end
    end

    # 式の読める形。form は文脈のフォーム（同じフォームの項目はラベルだけにする）
    def expression(src, form: nil)
      return nil if src.blank?

      node, = Ecdsl.parse(src)
      render(node, form)
    rescue Ecdsl::DslError
      nil
    end

    # 要素の読める置き場所（DS-03 8.3・11 章の「AI の変更とレビュー」とレビューの画面）。フォーム・項目と、対象がフォームの項目の
    # チェックはそのフォームにまとめ、ほかは種類ごと。order はまとまりの並び（フォームは spec の順、ほかはその後）
    def place(key)
      kind, oid = key.split(":", 2)
      form = case kind
      when "form" then oid
      when "item" then oid.split(".").first
      when "check" then (@spec["edit_checks"] || []).find { _1["oid"] == oid }&.dig("target").to_s.split(".").first.presence
      end
      name = kind == "form" ? t("form_itself") : element_name(kind, key)
      name = name.delete_prefix("#{form}.") if kind == "item"
      if form && @forms.key?(form)
        { group: [ form, text(@forms.dig(form, "name")) ].compact.join(" "), order: @forms.keys.index(form), name: }
      else
        { group: I18n.t("study_build.kind_names.#{kind}", locale: @lang), order: @forms.size + PLACE_KINDS.index(kind).to_i, name: }
      end
    end

    # 属性ごとの前と後（式は読める形と元の式）。old と new が両方あれば変わった属性だけ、片方だけならその側のすべての属性
    def attr_rows(key, old, new, base_view = self)
      attrs = if old && new then (old.keys | new.keys).reject { old[_1] == new[_1] }
      else (old || new || {}).keys
      end
      details(key, attrs, old || {}, new || {}, base_view)
    end

    private

    def t(key, **) = I18n.t("study_build.viewer.#{key}", locale: @lang, **)

    def expr(src, form) = src.blank? ? nil : { raw: src, text: expression(src, form:) }

    # ------------------------------------------------------------ 試験と Visit
    def study_props
      s = @spec["study"] || {}
      p = s["protocol"] || {}
      { name: text(s["name"]), phase: s["phase"], protocol: [ p["number"], (t("protocol_version", version: p["version"]) if p["version"]), p["date"] ].compact.join(" "),
        protocol_title: text(p["title"]),
        regulatory_category: I18n.t("studies.categories.#{s['regulatory_category']}", locale: @lang, default: s["regulatory_category"].to_s),
        blinding: t("blindings.#{s['blinding']}", default: s["blinding"].to_s),
        languages: Array(s["languages"]).join(", "), retention_years: s["retention_years"] }
    end

    def event_rows
      @events.values.map do |e|
        { oid: e["oid"], name: text(e["name"]), type: t("event_types.#{e['type']}", default: e["type"].to_s), visitnum: e["visitnum"],
          window: window_text(e["window"]), repeating: e["repeating"] ? t("repeats", max: e["max_repeats"] || "-") : nil,
          retired: retired_text(e["retired"]),
          forms: Array(e["forms"]).map { |f| f.is_a?(Hash) ? { oid: f["form"], retired: retired_text(f["retired"]) } : { oid: f, retired: nil } } }
      end
    end

    def window_text(w)
      return nil unless w

      out = t("window_text", anchor: anchor_text(w["anchor"]), day: w["target_day"], minus: w["minus"] || 0, plus: w["plus"] || 0)
      w["interval_days"] ? out + t("window_interval", days: w["interval_days"]) : out
    end

    # ウィンドウの起点（DS-05 7.2）: 割付日・登録日・項目のラベル（フォーム名）
    def anchor_text(ref)
      base = ref.to_s
      return t("system_values.#{base.delete_prefix('SYS.').downcase}", default: base) if Ecdsl::SYSTEM_VALUES.key?(base)

      item = @items[base] or return base
      t("expr.other_form", form: text(@forms.dig(base.split(".").first, "name")), label: text(item["label"]))
    end

    def retired_text(r)
      return nil unless r

      [ text(r["reason"]), (t("protocol_version", version: r["protocol_version"]) if r["protocol_version"]) ].compact.join(" / ")
    end

    # ------------------------------------------------------------ フォームと項目
    def form_rows
      visits = Hash.new { |h, k| h[k] = [] }
      @events.each_value { |e| Array(e["forms"]).each { |f| visits[f.is_a?(Hash) ? f["form"] : f] << text(e["name"]) } }
      @forms.values.map do |f|
        { oid: f["oid"], name: text(f["name"]), instructions: text(f["instructions"]),
          sdv: f["sdv"] == true, retired: retired_text(f["retired"]), origin: f["origin"], source: source_text(f["source"]),
          visits: visits[f["oid"]], datasets: common_columns.dig(f["oid"], :datasets) || [],
          common: common_columns.dig(f["oid"], :columns) || [],
          groups: f["item_groups"].map do |g|
            { oid: g["oid"], label: text(g["label"]), repeating: g["repeating"] == true, summary: summary_text(g),
              summary_default: !g.key?("summary_items"), items: g["items"].map { item_row(f["oid"], _1) } }
          end }
      end
    end

    # ------------------------------------------------------------ フォームの共通の列（出力で自動。DS-12 6.2）
    # 出力の並びは、固定の列（STUDYID〜VISITREP、繰り返すグループは IGSEQ）→ 項目 → NOTDONE →（入力中を含めた出力）FORMSTAT →
    # （カットオフを付けた出力）CUTONGO・CUTITEMS。フォームのデータセットの一部だけに入る列は、入るデータセットを書く
    def common_columns
      @common_columns ||= ApplicationRecord.lease_connection.select_all(COMMON_SQL, "SpecView", [ @spec.to_json ]).to_a
                                           .group_by { _1["form_oid"] }.to_h { |form, rows| [ form, form_common(form, rows) ] }
    end

    def form_common(form, rows)
      by_ds = rows.group_by { _1["dataset"] }
      datasets = by_ds.keys
      fixed = rows.reject { _1["item_oid"] }.group_by { _1["name"] }.sort_by { |_, rs| rs.map { _1["seq"].to_i }.min }
      columns = fixed.map do |name, rs|
        r = rs.first
        common_row(name, r["label_ja"], r["label_en"], r["sas_type"], rs.map { [ _1["dataset"], _1["sas_length"].to_i ] },
                   common_source(form, name, rs.map { _1["dataset"] }, datasets))
      end
      columns << common_row(*Exports::DataFiles::FORMSTAT.first(3), "char", datasets.map { [ _1, Exports::DataFiles::FORMSTAT.last ] },
                            t("common.sources.FORMSTAT"))
      ends = by_ds.select { |_, rs| rs.any? { |r| r["item_oid"] && Exports::Cutoff.end_item?(@items["#{form}.#{r['item_oid']}"] || {}) } }.keys
      if ends.any?
        columns << common_row(*Exports::Cutoff::ONGOING_COLUMN, "char", ends.map { [ _1, 1 ] },
                              common_source(form, "CUTONGO", ends, datasets))
      end
      items_len = by_ds.map { |ds, rs| [ ds, Exports::Cutoff.items_length(rs.filter_map { _1["item_oid"] }) ] }
      columns << common_row(*Exports::Cutoff::ITEMS_COLUMN, "char", items_len, t("common.sources.CUTITEMS"))
      { datasets:, columns: }
    end

    # 長さがデータセットで違うときは length_text に並べる（例 NOTDONE の「長さ 14 バイト（IE）・6 バイト（IER1）」）
    def common_row(name, ja, en, sas_type, lengths, source)
      uniq = lengths.map(&:last).uniq
      list = lengths.map { |ds, n| t("common.length_each", n:, dataset: ds) }.join(t("common.separator"))
      { name:, label: @lang == "en" ? en : ja, data_type: sas_type == "num" ? t("common.num") : t("data_types.text"),
        length: uniq.size == 1 ? uniq.first : nil, length_text: uniq.size > 1 ? t("common.lengths", list:) : nil, codelist: nil, source:,
        rand: false }
    end

    def common_source(form, name, in_ds, datasets)
      visits = @events.values.select { |e| Array(e["forms"]).any? { (_1.is_a?(Hash) ? _1["form"] : _1) == form } }.map { _1["oid"] }
      text = t("common.sources.#{name}", oid: @spec.dig("study", "oid"), visits: visits.join(t("common.separator")).presence || t("common.no_visits"))
      in_ds.size < datasets.size ? text + t("common.only", datasets: in_ds.join(t("common.separator"))) : text
    end

    def item_row(form, it)
      cl = @codelists[it["codelist"]]
      { oid: it["oid"], key: "#{form}.#{it['oid']}", label: text(it["label"]),
        data_type: data_type_text(it),
        length: it["length"], digits: it["significant_digits"], codelist: cl && { oid: cl["oid"], name: text(cl["name"]) },
        unit: text(it["unit"]), range: range_text(it["range"]), required: it["required"] == true,
        control: t("controls.#{it['control']}", default: it["control"].to_s),
        show_if: expr(it["show_if"], form), derivation: expr(it["derivation"], form), help: text(it["help"]),
        identifiable: it["identifiable"] == true, ai_exposure: t("ai_exposures.#{it['ai_exposure']}", default: it["ai_exposure"].to_s),
        cdash: it["cdash"], sdv: it["sdv"] == true, retired: retired_text(it["retired"]),
        origin: it["origin"], source: source_text(it["source"]), cutoff: cutoff_text(form, it) }
    end

    # カットオフ（DS-12 決定 24）の印: 基準の日付（対応する項目）と終了の日付（置き換える項目と値）。どちらもなければ nil
    def cutoff_text(form, it)
      if (cd = it["cutoff_date"])
        items = cd.is_a?(Hash) ? ListText.join(Array(cd["items"]).map { ref_label(form, _1) }, :comma) : nil
        { kind: "date", detail: items && t("cutoff_items", items:) }
      elsif (ce = it["cutoff_end"])
        set = ce.is_a?(Hash) ? ListText.join((ce["set"] || {}).map { |oid, v| "#{ref_label(form, oid)} = #{code_text(form, oid, v)}" }, :comma) : ""
        { kind: "end", detail: set.empty? ? t("cutoff_end_detail") : t("cutoff_end_set", set:) }
      end
    end

    def ref_label(form, oid) = "#{text(@items["#{form}.#{oid}"]&.dig('label')) || oid}（#{oid}）"

    def code_text(form, oid, value)
      cl = @codelists[@items["#{form}.#{oid}"]&.dig("codelist")]
      code = cl && cl["items"].find { _1["code"].to_s == value.to_s }
      code ? "#{text(code['decode'])}（#{value}）" : value.to_s
    end

    # partial_date は不明を許す範囲を添える（allow_unknown。省略時は日だけ。2026-12-13 のユーザーの選択）
    def data_type_text(it)
      return t("partial_dates.#{it['allow_unknown'] || 'day'}") if it["data_type"] == "partial_date"

      t("data_types.#{it['data_type']}", default: it["data_type"].to_s)
    end

    def range_text(r)
      return nil unless r && (r.key?("min") || r.key?("max"))

      "#{r['min']}〜#{r['max']}"
    end

    def source_text(s)
      return nil unless s

      [ (t("protocol_version", version: s["version"]) if s["version"]), s["section"], s["note"] ].compact.join(" ")
    end

    # ------------------------------------------------------------ コードリストとチェック
    def codelist_rows
      used = Hash.new { |h, k| h[k] = [] }
      @items.each { |key, it| used[it["codelist"]] << key if it["codelist"] }
      rows = @codelists.values.map do |c|
        ct = c["cdisc_ct"] || {}
        { oid: c["oid"], name: text(c["name"]), data_type: c["data_type"], ct: [ ct["codelist_code"], (ct["version"] && "(#{ct['version']})") ].compact.join(" "),
          used_by: used[c["oid"]], auto: false,
          items: c["items"].map do |i|
            { code: i["code"].to_s, decode: text(i["decode"]), retired: retired_text(i["retired"]) }
          end }
      end
      # 群のコードリスト（段ごと。2 段目からは CL.ARM2…。DS-09 決定 23）
      rows + EdcSpec::ArmCodelist.all(@spec).map do |arm|
        stage = arm["oid"].delete_prefix(EdcSpec::ArmCodelist::OID)
        { oid: arm["oid"], name: text(arm["name"]), data_type: arm["data_type"], ct: "", used_by: [ "SUBJECTS.ARMCD#{stage}" ], auto: true,
          items: arm["items"].map { |i| { code: i["code"], decode: text(i["decode"]), retired: nil } } }
      end
    end

    # ------------------------------------------------------------ 出力の症例の表（SUBJECTS。DS-12 6.5）
    # 列は出力と同じ（Exports::DataFiles）。割付の列は割付のある spec だけ（キーオープンの後のデータの出力とダミーの出力に入る。rand: true）
    def subject_rows
      settings = @spec.dig("study", "subjects") || {}
      later = EdcSpec::Randomizations.stages(@spec) - [ 1 ]
      rows = Exports::DataFiles::SUBJECT_COLUMNS.flat_map do |(name, ja, en, len)|
        row = subject_row(name, ja, en, len, subject_source(name, settings))
        # 2 段目からの割付日（同じ症例の再割付。DS-09 決定 23）は RANDDT の後
        next [ row ] unless name == "RANDDT"

        [ row ] + later.map do |k|
          rname, rja, ren, rlen = Exports::DataFiles::RANDDT_STAGE
          subject_row(format(rname, k), format(rja, k), format(ren, k), rlen, t("subjects.sources.RANDDT_stage", stage: k))
        end
      end
      return rows unless EdcSpec::ArmCodelist.from(@spec)

      # 群ごとの割付（DS-09 決定 22）: 決まった群があれば ARMCD・ARM の出どころに書き、層の列は割付をまたいで並べる（割付が 2 つ以上なら
      # ラベルの後ろに割付の id。Exports::Package#factor_labels と同じ）
      fixed = EdcSpec::Randomizations.fixed_arms(@spec).any? ? "_fixed" : ""
      rows += Exports::DataFiles::KEY_OPEN_COLUMNS.map do |(name, ja, en, len)|
        source = t("subjects.sources.#{name}#{fixed if %w[ARMCD ARM].include?(name)}")
        subject_row(name, ja, en, len, source, rand: true, codelist: name == "ARMCD" ? arm_codelist_ref : nil)
      end
      later.each do |k|
        rows += Exports::DataFiles::STAGE_COLUMNS.fetch(true).map do |(name, ja, en, len)|
          base = name.delete_suffix("%d")
          subject_row(format(name, k), format(ja, k), format(en, k), len, t("subjects.sources.#{base}_stage", stage: k), rand: true,
                      codelist: base == "ARMCD" ? arm_codelist_ref(k) : nil)
        end
      end
      strat_ja, strat_en = Exports::DataFiles::STRAT_LABELS.fetch(true)
      slots = EdcSpec::Randomizations.factor_slots(@spec)
      multi = slots.map(&:first).uniq.size > 1
      strata = slots.each_with_index.map do |(rand_id, f), i|
        item = f["item"].to_s
        name = if item == Randomization::Design::SITE_FACTOR then I18n.t("randomization.site_factor", locale: @lang)
        elsif (k = EdcSpec::Randomizations.arm_factor_stage(item)) then I18n.t("randomization.arm_factor", stage: k, locale: @lang)
        else text(@items[item]&.dig("label")) || item
        end
        label = multi ? "#{name}（#{rand_id}）" : name
        source = multi ? t("subjects.sources.STRAT_rand", item:, rand: rand_id) : t("subjects.sources.STRAT", item:)
        subject_row("STRAT#{i + 1}", format(strat_ja, label), format(strat_en, label), nil, source, rand: true)
      end
      rows + strata
    end

    # フォームの項目の行と同じ形で出す（2026-12-17 のユーザーの要望）。出力の列はすべて文字。コードリストは OID と名前
    def subject_row(name, ja, en, length, source, rand: false, codelist: nil)
      { name:, label: @lang == "en" ? en : ja, data_type: t("data_types.text"), length:, codelist:, source:, rand: }
    end

    def arm_codelist_ref(stage = 1) = { oid: EdcSpec::ArmCodelist.oid(stage), name: text(EdcSpec::ArmCodelist.name(stage)) }

    # 値の出どころ。spec の study.subjects（登録の時点・治療終了日・観察終了の項目）と割付の有無で文が変わる
    def subject_source(name, settings)
      obs = settings["observation_end"] || {}
      key = case name
      when "ENRLDT", "ELIGDT" then "#{name}_#{settings['registration'] || 'after_consent'}"
      when "RANDDT" then EdcSpec::Randomizations.any?(@spec) ? "RANDDT" : "RANDDT_none"
      when "TRTEDT" then settings["treatment_end"] ? "TRTEDT_item" : "TRTEDT_none"
      when "ENDDT" then obs["date"] ? "ENDDT_item" : "ENDDT_screen"
      when "WDDT" then (obs["withdrawal_date"] && "WDDT_item") || (obs["date"] ? "WDDT_failed_only" : "WDDT_screen")
      else name
      end
      t("subjects.sources.#{key}", oid: @spec.dig("study", "oid"), value: settings["withdrawal_data"] || "retain",
        item: { "TRTEDT" => settings["treatment_end"], "ENDDT" => obs["date"], "WDDT" => obs["withdrawal_date"] }[name])
    end

    def check_rows
      (@spec["edit_checks"] || []).map do |c|
        form = c["target"].to_s.split(".").first
        { oid: c["oid"], name: text(c["name"]), forms: check_forms(c), category: t("categories.#{c['category']}", default: c["category"].to_s),
          target: { raw: c["target"], text: ref_text(c["target"], nil) }, condition: expr(c["condition"], form),
          assert: expr(c["assert"], form), message: text(c["message"]),
          run_on: ListText.join(Array(c["run_on"]).map { t("run_on_labels.#{_1}", default: _1) }), active: c["active"] != false,
          deviation: c["deviation"] == true, tests: Array(c["tests"]).size, origin: c["origin"], source: source_text(c["source"]) }
      end
    end

    # 対象と式が参照するフォーム（spec の順。SYS.* と構文の誤りの式は除く）。ビューアーのしぼり込みに使う
    def check_forms(c)
      refs = [ c["target"].to_s ] + %w[condition assert].filter_map { c[_1].presence }.flat_map do |src|
        Ecdsl.parse(src).last
      rescue Ecdsl::DslError
        []
      end
      used = refs.to_set { _1.split(/[.@]/).first }
      @forms.keys.select { used.include?(_1) }
    end

    # ------------------------------------------------------------ 読める差分（6 章の分類と、属性ごとの前と後）
    def change_rows
      return [] unless @base

      base_view = SpecView.new(@base, lang: @lang)
      before = EdcSpec::Elements.split(@base)
      after = EdcSpec::Elements.split(@spec)
      old_by_key = before.to_h { [ _1.key, _1.content ] }
      new_by_key = after.to_h { [ _1.key, _1.content ] }
      EdcSpec::Diff.changes(before, after).map do |c|
        view = c.op == "remove" ? base_view : self
        { key: c.key, kind: I18n.t("study_build.kind_names.#{c.kind}", locale: @lang), op: c.op,
          op_label: I18n.t("study_build.changes.ops.#{c.op}", locale: @lang), name: view.send(:element_name, c.kind, c.key),
          migration: I18n.t("study_build.migrations.#{c.migration}", locale: @lang), breaking: c.breaking?, notes: c.notes,
          details: c.op == "change" ? details(c.key, c.attributes, old_by_key[c.key], new_by_key[c.key], base_view) : [] }
      end
    end

    def details(key, attrs, old, new, base_view)
      form = key.start_with?("item:") ? key.delete_prefix("item:").split(".").first : nil
      form ||= key.start_with?("check:") ? (new.presence || old).dig("target").to_s.split(".").first : nil
      attrs.map do |attr|
        if EXPRESSION_ATTRS.include?(attr)
          { attr: t("attrs.#{attr}", default: attr), expression: true,
            before: base_view.send(:expr, old[attr], form), after: expr(new[attr], form) }
        else
          { attr: attr_label(attr), expression: false, before: base_view.send(:path_text, old, attr), after: path_text(new, attr) }
        end
      end
    end

    # 入力画面でたたんだ行の要約に出す項目のラベル（繰り返すグループだけ。summary_items がなければ使用終了でない初めの 3 項目。DS-05 13 章）
    def summary_text(group)
      return nil unless group["repeating"] == true

      items = group["items"].index_by { _1["oid"] }
      oids = group["summary_items"] || group["items"].reject { _1["retired"] }.first(3).map { _1["oid"] }
      ListText.join(oids.map { text(items[_1]&.dig("label")).presence || _1 })
    end

    # 差分の属性の名前（EdcSpec::Diff の「items の順」「items[コード].decode」「item_groups[OID].label」「forms[OID]」も読める形にする）
    def attr_label(attr)
      if (m = ORDER_PATH.match(attr)) then t("attrs.order_of", of: t("attrs.#{m[1]}"))
      elsif (m = MEMBER_PATH.match(attr))
        member = t("attrs.member", of: t("attrs.#{m[1]}"), key: m[2])
        m[3] ? t("attrs.member_attr", member:, attr: t("attrs.#{m[3]}", default: m[3])) : member
      else t("attrs.#{attr}", default: attr)
      end
    end

    # 差分の属性の値。並びは選択肢・項目グループ・フォームを今の順に並べ、選択肢などの中の属性はその値を出す
    def path_text(content, attr)
      return "-" if content.nil?

      if (m = ORDER_PATH.match(attr)) then members(content, m[1]).map { member_text(m[1], _1) }.join(", ")
      elsif (m = MEMBER_PATH.match(attr))
        member = members(content, m[1]).find { member_key(m[1], _1) == m[2] } or return "-"
        m[3] ? value_text(member[m[3]]) : member_text(m[1], member)
      else value_text(content[attr])
      end
    end

    def members(content, collection) = Array(content[collection])

    def member_key(collection, member)
      case collection
      when "items" then Ecdsl.py_str(member["code"])
      when "item_groups" then member["oid"]
      else member.is_a?(Hash) ? member["form"] : member
      end
    end

    def member_text(collection, member)
      case collection
      when "items" then [ member["code"].to_s, text(member["decode"]) ].compact_blank.join(" ")
      when "item_groups" then [ member["oid"], text(member["label"]) ].compact_blank.join(" ")
      else member_key(collection, member).to_s
      end
    end

    def value_text(v)
      case v
      when nil then "-"
      when true then t("yes")
      when false then t("no")
      when Hash
        if v.keys.all? { %w[ja en].include?(_1) } then v.values_at("ja", "en").compact.join(" / ")
        else v.sort_by { |k, _| [ VALUE_KEY_ORDER.index(k) || VALUE_KEY_ORDER.size, k ] }.map { |k, x| "#{k}: #{value_text(x)}" }.join(", ")
        end
      when Array then v.map { value_text(_1) }.join(", ")
      else v.to_s
      end
    end

    def element_name(kind, key)
      oid = key.split(":", 2).last
      name = case kind
      when "item" then text(@items[oid]&.dig("label"))
      when "form" then text(@forms.dig(oid, "name"))
      when "event" then text(@events.dig(oid, "name"))
      when "codelist" then text(@codelists.dig(oid, "name"))
      when "check" then text((@spec["edit_checks"] || []).find { _1["oid"] == oid }&.dig("name"))
      when "study" then text(@spec.dig("study", "name"))
      when "role" then text((@spec["roles"] || []).find { _1["code"] == oid }&.dig("name"))
      end
      key.include?(":") ? [ oid, name ].compact.join(" ") : name.to_s
    end

    # ------------------------------------------------------------ 式の読める形
    def render(node, form)
      case node[0]
      when :or then t("expr.or", a: sub(node[1], :or, form), b: sub(node[2], :or, form))
      when :and then t("expr.and", a: sub(node[1], :and, form), b: sub(node[2], :and, form))
      when :not
        inner = node[1]
        # not is_blank(x) は「x が入力済み」、not is_present(x) は「x が空欄」と読む
        if inner[0] == :call && %w[is_blank is_present].include?(inner[1])
          render([ :call, inner[1] == "is_blank" ? "is_present" : "is_blank", inner[2] ], form)
        else
          t("expr.not", a: render(inner, form))
        end
      when :cmp then render_cmp(node, form)
      when :arith
        level = %w[+ -].include?(node[1]) ? :add : :mul
        # 左結合: 右側は同じ強さでも括弧を付ける（a - (b - c)）
        "#{sub(node[2], level, form)} #{node[1]} #{sub(node[3], level, form, right: true)}"
      when :neg then "-#{sub(node[1], :neg, form)}"
      when :lit then literal(node[1])
      when :ref then ref_text(node[1], form)
      when :list then "[#{node[1].map { render(_1, form) }.join(', ')}]"
      when :where then t("expr.where", a: render(node[1], form), b: render(node[2], form))
      when :call
        # 引数が式（演算・比較など）なら括弧で囲む: (「体重」 - 「体重（スクリーニング）」) の絶対値
        args = node[2].each_with_index.to_h { |a, i| [ %i[a b][i], level_of(a) ? "(#{render(a, form)})" : render(a, form) ] }
        t("expr.functions.#{node[1]}", **args)
      else node.inspect
      end
    end

    def sub(node, parent, form, right: false)
      text = render(node, form)
      # 関数は文になるため、四則演算の中では括弧で囲む: (「…」 の時点の満年齢（…）) + 1
      return "(#{text})" if node[0] == :call && %i[add mul neg].include?(parent)

      lv = level_of(node)
      lv && (lv < LEVEL.fetch(parent) || (right && lv == LEVEL.fetch(parent))) ? "(#{text})" : text
    end

    def level_of(node)
      case node[0]
      when :or, :and, :not, :cmp, :neg then LEVEL[node[0]]
      when :arith then %w[+ -].include?(node[1]) ? LEVEL[:add] : LEVEL[:mul]
      end
    end

    # 比べる相手が選択肢の項目なら、コードを表示の文字にする
    def render_cmp(node, form)
      op, left, right = node[1], node[2], node[3]
      cl = codelist_of(left) || codelist_of(right)
      l = cl && left[0] == :lit ? coded(left[1], cl) : sub(left, :cmp, form)
      r = if op == "in" && right[0] == :list && cl then "[#{right[1].map { _1[0] == :lit ? coded(_1[1], cl) : render(_1, form) }.join(', ')}]"
      elsif cl && right[0] == :lit then coded(right[1], cl)
      else sub(right, :cmp, form)
      end
      op == "in" ? t("expr.in", a: l, b: r) : "#{l} #{CMP_SYMBOLS.fetch(op)} #{r}"
    end

    def codelist_of(node)
      node = node[2][0] if node[0] == :call && node[1] == "this"
      return nil unless node[0] == :ref

      @codelists[@items[node[1].split("@").first]&.dig("codelist")]
    end

    def coded(value, codelist)
      hit = codelist["items"].find { _1["code"].to_s == value.to_s }
      hit ? t("expr.coded", decode: text(hit["decode"]), code: value) : literal(value)
    end

    def literal(v)
      case v
      when nil then t("expr.null")
      when true then t("expr.true")
      when false then t("expr.false")
      when String then "'#{v}'"
      else v.to_s
      end
    end

    def ref_text(ref, form)
      base, _, event = ref.to_s.partition("@")
      if Ecdsl::SYSTEM_VALUES.key?(base)
        label = t("system_values.#{base.delete_prefix('SYS.').downcase}", default: base)
        return t("expr.ref", label:)
      end
      item = @items[base] or return ref.to_s
      f, = base.split(".")
      label = text(item["label"])
      label = t("expr.other_form", form: text(@forms.dig(f, "name")), label:) if form.nil? || f != form
      label += t("expr.event", event: text(@events.dig(event, "name")) || event) if event.present?
      t("expr.ref", label:)
    end
  end
end
