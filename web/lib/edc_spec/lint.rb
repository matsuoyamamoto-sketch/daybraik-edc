# frozen_string_literal: true

require "json"
require "json_schemer"
require "psych"
require "set"
require "timeout"
require_relative "ecdsl"
require_relative "util"
require_relative "randomizations"

module EdcSpec
  # spec の検査（DS-03 4.1 の ③、7 章）。Python の参照実装 spec/tools/spec_lint.py・access_check.py・specio.py の Ruby 版。
  # 規則と文言は Python 版と同じにし、spec/tests/test_speclint_diff.py で結果の一致を確かめる（DS-03 16 章の差分テスト）。
  #
  #   report = EdcSpec::Lint.new(schema:, permissions:, sod:, standard_roles:).run(spec, yaml_text)
  #   report.errors / report.warnings / report.infos   # => [{ "level" => "error", "where" => ..., "msg" => ... }, ...]
  #
  # Python 版と違うところ: JSON Schema の文言（jsonschema と json_schemer で違う。位置は同じ）。
  # エディットチェックのテストの評価の誤り・時間切れは、Python では止まるが、ここではエラーとして記録する。
  class Lint
    include Util

    # 検査 1 回分の結果。検査器（Lint）は状態を持たないため、スレッドをまたいで使い回せる
    class Report
      attr_reader :errors, :warnings, :infos, :ai_count

      def initialize
        @errors = []
        @warnings = []
        @infos = []
        @ai_count = Hash.new(0) # 種類（フォーム・項目・チェック）ごとの origin: ai の数
      end

      def err(where, msg) = @errors << { "level" => "error", "where" => where, "msg" => msg }
      def warn(where, msg) = @warnings << { "level" => "warn", "where" => where, "msg" => msg }
      def info(where, msg) = @infos << { "level" => "info", "where" => where, "msg" => msg }
      def all = errors + warnings + infos
      def ok? = errors.empty?
    end

    EXPORT_RESERVED_COLUMNS = %w[STUDYID SITEID SUBJID EXCLFL VISIT VISITNUM VISITREP IGSEQ NOTDONE CUTONGO CUTITEMS FORMSTAT].freeze
    CUTOFF_DATE_TYPES = %w[date partial_date datetime].freeze
    EXPORT_RESERVED_DATASETS = %w[SUBJECTS].freeze
    TEST_TIMEOUT = 0.1 # エディットチェックのテスト 1 件の評価の上限（秒。DS-03 4.2）

    def initialize(schema:, permissions:, sod:, standard_roles:)
      @schemer = JSONSchemer.schema(schema, meta_schema: "https://json-schema.org/draft/2020-12/schema", format: true)
      @scopes = permissions # 権限 → 範囲（study / study_site / global）
      @sod = sod
      @standard_roles = standard_roles
    end

    # spec: SpecYaml で読んだ値。yaml_text: 原文（引用符のない値の検査に使う。なければ省く）
    def run(spec, yaml_text = nil)
      r = Report.new
      check_yaml_scalars(yaml_text, r) if yaml_text
      check_schema(spec, r)
      if r.ok?
        ix = check_refs(spec, r)
        check_edit_checks(spec, ix, r)
        check_randomization(spec, ix, r)
        check_signatures(spec, ix, r)
        check_spec_access(spec, r)
        report_ai(r)
      end
      r
    end

    def item_retired?(ix, ref)
      f, _, it = ix[:items].fetch(ref)
      t?(it["retired"]) || t?(f["retired"])
    end

    # Python の str() と同じ表記
    def s(v) = Ecdsl.py_str(v)

    # Python のリストの表記（['AE', 'SUPPAE']）
    def py_list(a) = "[#{a.map { "'#{_1}'" }.join(', ')}]"

    # ------------------------------------------------------------ 1. JSON Schema
    def check_schema(spec, r)
      data = Util.json_data(spec)
      @schemer.validate(data).to_a.sort_by { pointer_parts(_1["data_pointer"]) }.each do |e|
        path = pointer_parts(e["data_pointer"]).join("/")
        path = "(root)" if path.empty?
        msg = e["error"]
        if e["data"].is_a?(Hash) && e["data"].value?(nil)
          msg += "\n        → 1 行形式（{ja: ..., en: ...}）の値に半角カンマがあり、そこで分割された可能性があります。値を引用符で囲んでください"
        end
        r.err("schema #{path}", msg)
      end
    end

    def pointer_parts(ptr)
      ptr.to_s.split("/").drop(1).map { _1.gsub("~1", "/").gsub("~0", "~") }
    end

    # 入力画面でたたんだ行の要約に出す項目（summary_items）: その項目グループの項目であること。繰り返さないグループでは使わない
    def check_summary_items(f, g, r)
      return unless g.key?("summary_items")

      where = "forms/#{f['oid']}/#{g['oid']}"
      own = g["items"].map { _1["oid"] }
      g["summary_items"].each { |oid| r.err(where, "要約の項目（summary_items）'#{oid}' がこの項目グループにありません") unless own.include?(oid) }
      r.warn(where, "summary_items は繰り返す項目グループ（repeating: true）でだけ使います（入力画面でたたんだ行の要約）") unless t?(g["repeating"])
    end

    def dup(seq, where, r)
      seq.tally.each { |k, n| r.err(where, "OID '#{k}' が #{n} 回定義されています") if n > 1 }
    end

    def report_ai(r)
      total = r.ai_count.values.sum
      return if total.zero?

      detail = r.ai_count.select { |_, v| v.positive? }.map { |k, v| "#{k} #{v}" }.join(" / ")
      r.warn("origin", "AI 生成（origin: ai）の要素が #{total} 件あります（#{detail}）。EDC で人のレビューが済むまで UAT に展開できません（URS-PRT-005）")
    end

    # ------------------------------------------------------------ 2. 参照
    def check_refs(spec, r)
      ix = index(spec)
      dup(spec["codelists"].map { _1["oid"] }, "codelists", r)
      dup(spec["events"].map { _1["oid"] }, "events", r)
      dup(spec["forms"].map { _1["oid"] }, "forms", r)
      dup((spec["edit_checks"] || []).map { _1["oid"] }, "edit_checks", r)

      spec["forms"].each do |f|
        dup(f["item_groups"].map { _1["oid"] }, "forms/#{f['oid']} item_groups", r)
        dup(f["item_groups"].flat_map { |g| g["items"].map { _1["oid"] } }, "forms/#{f['oid']} items", r)
        r.warn("forms/#{f['oid']}", "出典（source）がありません（URS-PRT-003）") unless f.key?("source")
        r.ai_count["フォーム"] += 1 if f["origin"] == "ai"
        f["item_groups"].each { |g| g["items"].each { |it| check_item(f, it, ix, r) } }
        f["item_groups"].each { |g| check_summary_items(f, g, r) }
      end

      used = Set.new
      spec["events"].each do |e|
        oids = event_form_oids(e)
        oids.select { |x| oids.count(x) > 1 }.uniq.sort.each { r.err("events/#{e['oid']}", "フォーム '#{_1}' が forms に 2 回あります") }
        if oids.empty? && !Randomizations.trigger_events(spec).include?(e["oid"])
          r.err("events/#{e['oid']}", "forms が空です（フォームのない Visit にできるのは割付の Visit（randomization.trigger_event）だけです）")
        end
        oids.each do |fo|
          used << fo
          r.err("events/#{e['oid']}", "フォーム '#{fo}' が存在しません") unless ix[:forms].key?(fo)
        end
        window = e["window"] || {}
        check_window_anchor(spec, ix, e, r)
        if t?(window["interval_days"]) && !t?(e["repeating"])
          r.warn("events/#{e['oid']}", "interval_days は繰り返しイベント（repeating: true）でのみ意味があります")
        end
        if t?(e["repeating"]) && t?(e["window"]) && !t?(e["window"]["interval_days"])
          r.warn("events/#{e['oid']}", "繰り返しイベントのウィンドウに interval_days がありません（2 回目以降も同じ予定日で判定されます）")
        end
      end
      ix[:forms].each_key { |fo| r.warn("forms/#{fo}", "どのイベントにも割り当てられていません") unless used.include?(fo) }

      check_ai_reference(spec, ix, r)
      check_subject_dates(spec, ix, r)
      check_log_forms(spec, r)
      check_retired(spec, ix, r)
      check_export_names(spec, r)
      check_cutoff(spec, ix, r)
      ix
    end

    NAMING_SUFFIX = { "date" => "DAT", "partial_date" => "DAT", "datetime" => "DAT", "time" => "TIM" }.freeze

    # 項目 OID の命名ルール（spec ガイド 4.1。2026-12-14。Python 版の check_naming と同じ）。合わなければ警告（取り込み・公開はできる）。
    # 標準の名前（CDASHIG の変数名・CT の検査コード）は cdash に書き、OID と同じにする。ほかはフォームの domains のどれかで始める。
    # 日付は DAT、時刻は TIM で終える
    def check_naming(f, it, where, r)
      oid = it["oid"]
      cdash = it["cdash"]
      if t?(cdash)
        r.warn(where, "項目 OID が cdash の名前 #{cdash} と違います（標準の名前の項目は OID を cdash と同じにします。spec ガイド 4.1）") if cdash != oid
      elsif t?(f["domains"]) && f["domains"].none? { oid.start_with?(_1) }
        r.warn(where, "項目 OID がフォームの domains（#{f['domains'].join('・')}）のどれでも始まりません" \
                      "（固有の項目はドメイン＋語幹、標準の名前は cdash に書きます。spec ガイド 4.1）")
      end
      suffix = NAMING_SUFFIX[it["data_type"]]
      return if suffix.nil? || oid.end_with?(suffix)

      r.warn(where, "#{suffix == 'TIM' ? '時刻' : '日付'}の項目の OID は #{suffix} で終えます（spec ガイド 4.1）")
    end

    def check_item(f, it, ix, r)
      where = "forms/#{f['oid']}/#{it['oid']}"
      cl = it["codelist"]
      r.err(where, "コードリスト '#{cl}' が存在しません") if t?(cl) && !ix[:codelists].key?(cl)
      r.ai_count["項目"] += 1 if (it.key?("origin") ? it["origin"] : f["origin"]) == "ai" # 項目はフォームの origin を継承
      check_naming(f, it, where, r)
      if !t?(it["sdtm"]) && !t?(it["not_submitted"])
        r.warn(where, "SDTM 注釈（sdtm）も not_submitted もありません（aCRF が空欄になります）")
      end
      (it["sdtm"] || []).each { check_annotation(f, it, _1, where, r) }
      if it["data_type"] == "text" && it["ai_exposure"] == "pass"
        r.info(where, "自由記載を伏せ字（日付・電話・6 桁以上の番号）付きで AI に渡します。氏名が書かれうる項目なら redact にしてください")
      end
      if %w[date partial_date datetime].include?(it["data_type"]) && it["ai_exposure"] == "pass"
        r.err(where, "日付項目を AI にそのまま渡すことはできません（URS-AI-002）。relative_date か mask にしてください")
      end
      if it["ai_exposure"] == "relative_date" && !%w[date partial_date datetime].include?(it["data_type"])
        r.err(where, "relative_date は日付項目（date / partial_date / datetime）にだけ指定できます")
      end
      r.err(where, "allow_unknown（不明を許す範囲）は partial_date の項目にだけ指定できます") if it.key?("allow_unknown") && it["data_type"] != "partial_date"
      %w[show_if derivation].each { |key| check_expr(it[key], "#{where}.#{key}", ix, r) if it.key?(key) }
    end

    def check_annotation(f, it, a, where, r)
      dom = a["domain"].delete_prefix("SUPP")
      if t?(f["domains"]) && !f["domains"].include?(dom)
        r.warn(where, "注釈のドメイン #{a['domain']} がフォームの domains #{py_list(f['domains'])} にありません")
      end
      fixed = a["fixed"] || {}
      fixed.each_key do |k|
        if !a["domain"].start_with?("SUPP") && !k.start_with?(a["domain"])
          r.err(where, "fixed の変数 '#{k}' がドメイン #{a['domain']} の変数ではありません")
        end
        r.err(where, "fixed に収集する変数自身（#{k}）は書けません") if k == a["variable"]
      end
      if t?(a["when"]) && a["when"].match?(/(?<!\p{Word})[A-Z]{2}(ORRESU|DOSU)(?!\p{Word})/)
        r.warn(where, "単位が when に書かれています。fixed に移してください（例: fixed: {LBORRESU: g/dL}）")
      end
      if t?(it["unit"]) && a["variable"].end_with?("ORRES") && !fixed.key?("#{a['domain']}ORRESU")
        r.warn(where, "単位付きの項目ですが #{a['domain']}ORRESU の固定値（fixed）がありません")
      end
    end

    # ------------------------------------------------------------ 出力の名前（DS-12 6 章。データセットの名前は Util.export_datasets）
    def export_format_name(codelist_oid, numeric)
      x = codelist_oid[3..].to_s
      "#{numeric ? '' : '$'}CL#{x}#{x[-1..].to_s.match?(/\A[0-9]\z/) ? 'F' : ''}"
    end

    def check_export_names(spec, r)
      (spec["forms"] || []).each do |f|
        f["item_groups"].each do |g|
          g["items"].each do |it|
            next unless EXPORT_RESERVED_COLUMNS.include?(it["oid"])

            r.err("forms/#{f['oid']}/#{it['oid']}",
                  "項目 OID が出力の固定の列名（STUDYID・SITEID・SUBJID・EXCLFL・VISIT・VISITNUM・VISITREP・IGSEQ・NOTDONE・" \
                  "CUTONGO・CUTITEMS・FORMSTAT）と重なります（DS-12 6.2）")
          end
        end
      end
      seen = Hash.new(0)
      export_datasets(spec).each do |name, fo, _|
        seen[name] += 1
        if name.length > 8
          r.err("forms/#{fo}", "出力のデータセット名 #{name} が 8 文字を超えます" \
                               "（SAS XPORT v5。フォーム OID が 6 文字以上なら、繰り返す項目グループは 9 個まで。DS-12 6.1）")
        end
        r.err("forms/#{fo}", "出力のデータセット名 #{name} は症例のデータセットの名前と重なります（DS-12 6.1）") if EXPORT_RESERVED_DATASETS.include?(name)
      end
      seen.each do |name, n|
        next unless n > 1

        r.err("forms", "出力のデータセット名 #{name} が重なります（フォーム OID と、別のフォームの繰り返す項目グループの名前" \
                       "「フォーム OID の先頭 6 文字 + R + 順番」。DS-12 6.1）")
      end
      (spec["codelists"] || []).each do |c|
        if ArmCodelist::RESERVED.match?(c["oid"])
          r.err("codelists/#{c['oid']}", "コードリスト OID #{c['oid']} は割付の群のコードリスト（randomization.arms から自動で作る）" \
                                         "に予約しています。別の OID にします（DS-12 6.4）")
        end
        fmt = export_format_name(c["oid"], c["data_type"] == "integer")
        r.err("codelists/#{c['oid']}", "SAS のフォーマット名 #{fmt} が 32 文字を超えます（コードリスト OID を短くします。DS-12 6.4）") if fmt.length > 32
      end
    end

    # ------------------------------------------------------------ カットオフ（DS-12 決定 24）
    # 基準の日付（cutoff_date）と終了の日付（cutoff_end）。対応する項目・置き換える項目は同じデータセットの中
    def check_cutoff(spec, ix, r)
      forms = (spec["forms"] || []).to_h { [ _1["oid"], _1 ] }
      export_datasets(spec).each do |name, fo, group_oids|
        items = forms[fo]["item_groups"].select { group_oids.include?(_1["oid"]) }.flat_map { _1["items"] }
        own = items.to_h { [ _1["oid"], _1 ] }
        defaults = items.select { _1["cutoff_date"] == true }.map { _1["oid"] }
        if defaults.size > 1
          r.err("forms/#{fo}", "データセット #{name} にデータセットの基準の日付（cutoff_date: true）が #{defaults.size} 個あります" \
                               "（#{defaults.join('・')}。1 つまで）")
        end
        claimed = {}
        items.each { |it| check_cutoff_item(it, own, claimed, name, "forms/#{fo}/#{it['oid']}", ix, r) }
      end
    end

    def check_cutoff_item(it, own, claimed, name, where, ix, r)
      cd = it["cutoff_date"]
      ce = it["cutoff_end"]
      [ [ "cutoff_date", cd ], [ "cutoff_end", ce ] ].each do |key, val|
        r.err(where, "#{key} は日付の項目（date / partial_date / datetime）にだけ指定できます") if !val.nil? && !CUTOFF_DATE_TYPES.include?(it["data_type"])
      end
      r.err(where, "1 つの項目に cutoff_date と cutoff_end の両方は指定できません") if !cd.nil? && !ce.nil?
      (cd.is_a?(Hash) ? cd["items"] || [] : []).each do |oid|
        if oid == it["oid"] then r.err(where, "cutoff_date.items に項目自身は書けません（基準の日付は自分にも対応します）")
        elsif !own.key?(oid) then r.err(where, "cutoff_date.items の項目 '#{oid}' が同じデータセット（#{name}）にありません")
        elsif !own[oid]["cutoff_date"].nil? then r.err(where, "cutoff_date.items の項目 '#{oid}' は別の基準の日付です")
        elsif claimed.key?(oid) then r.err(where, "項目 '#{oid}' が 2 つの基準の日付（#{claimed[oid]}・#{it['oid']}）の cutoff_date.items にあります")
        else claimed[oid] = it["oid"]
        end
      end
      (ce.is_a?(Hash) ? ce["set"] || {} : {}).each do |oid, value|
        target = own[oid]
        if oid == it["oid"] then r.err(where, "cutoff_end.set に終了の日付自身は書けません（終了の日付は空にします）")
        elsif target.nil? then r.err(where, "cutoff_end.set の項目 '#{oid}' が同じデータセット（#{name}）にありません")
        elsif t?(target["derivation"]) then r.err(where, "cutoff_end.set の項目 '#{oid}' は自動計算の項目です")
        elsif !target["cutoff_date"].nil? || !target["cutoff_end"].nil? then r.err(where, "cutoff_end.set の項目 '#{oid}' はカットオフの日付の項目です")
        elsif (msg = cutoff_value_error(target, value, ix)) then r.err(where, "cutoff_end.set の '#{oid}' #{msg}")
        end
      end
    end

    # cutoff_end.set の値の誤り（なければ nil）。値の文字は Python の str と同じ（数は 1・2.5）
    def cutoff_value_error(target, value, ix)
      text = value.to_s
      case target["data_type"]
      when "single_choice", "multi_choice"
        cl = ix[:codelists][target["codelist"]] || {}
        codes = (cl["items"] || []).reject { t?(_1["retired"]) }.map { _1["code"].to_s }
        parts = target["data_type"] == "multi_choice" ? text.split(",", -1) : [ text ]
        "の値 #{text} がコードリスト #{target['codelist']} の使えるコードにありません" unless parts.all? { codes.include?(_1) }
      when "integer" then "の値 #{text} が整数ではありません" unless text.match?(/\A-?[0-9]+\z/)
      when "float" then "の値 #{text} が数ではありません" unless text.match?(/\A-?[0-9]+(\.[0-9]+)?\z/)
      when "text" then "の値が桁数 #{target['length']} を超えます" if text.length > target["length"].to_i
      when *CUTOFF_DATE_TYPES, "time" then "は日付・時刻の項目です（置き換えられるのは文字・数・選択肢の項目）"
      end
    end

    # ------------------------------------------------------------ 使用終了（retired）
    def check_replaced_by(where, rb, self_key, exists, is_retired, r)
      return if rb.nil?

      if rb == self_key
        r.err(where, "retired.replaced_by が自分自身です")
      elsif !exists.call(rb)
        r.err(where, "retired.replaced_by '#{rb}' が存在しません")
      elsif is_retired.call(rb)
        r.warn(where, "後継 '#{rb}' も使用終了です。最新の後継を指定してください")
      end
    end

    def check_retired(spec, ix, r)
      forms = ix[:forms]
      events = ix[:events]
      form_exists = ->(k) { forms.key?(k) }
      form_retired = ->(k) { t?(forms[k]["retired"]) }

      spec["forms"].each do |f|
        where = "forms/#{f['oid']}"
        if t?(f["retired"])
          check_replaced_by(where, f["retired"]["replaced_by"], f["oid"], form_exists, form_retired, r)
        else
          its = f["item_groups"].flat_map { _1["items"] }
          r.warn(where, "すべての項目が使用終了です。フォームごと使用終了（retired）にしてください") if its.any? && its.all? { t?(_1["retired"]) }
        end
        f["item_groups"].each do |g|
          g["items"].each do |it|
            next unless t?(it["retired"])

            w = "#{where}/#{it['oid']}"
            rb = it["retired"]["replaced_by"]
            rb = s(rb).include?(".") ? s(rb) : "#{f['oid']}.#{s(rb)}" unless rb.nil? # 同じフォームなら OID だけで書ける
            check_replaced_by(w, rb, "#{f['oid']}.#{it['oid']}", ->(k) { ix[:items].key?(k) }, ->(k) { item_retired?(ix, k) }, r)
            r.warn(w, "使用終了の項目に required: true があります（新規入力では表示しないため無効です）") if t?(it["required"])
          end
        end
      end

      spec["codelists"].each do |c|
        codes = c["items"].to_h { [ s(_1["code"]), _1 ] }
        c["items"].each do |i|
          next unless t?(i["retired"])

          rb = i["retired"]["replaced_by"]
          check_replaced_by("codelists/#{c['oid']}/#{s(i['code'])}", rb.nil? ? nil : s(rb), s(i["code"]),
                            ->(k) { codes.key?(k) }, ->(k) { t?(codes[k]["retired"]) }, r)
        end
        next unless c["items"].all? { t?(_1["retired"]) }

        users = ix[:items].filter_map { |k, (_, _, it)| k if it["codelist"] == c["oid"] && !item_retired?(ix, k) }
        r.err("codelists/#{c['oid']}", "すべての選択肢が使用終了ですが、使用中の項目 #{users.join(', ')} が使っています") if users.any?
      end

      spec["events"].each do |e|
        where = "events/#{e['oid']}"
        if t?(e["retired"])
          check_replaced_by(where, e["retired"]["replaced_by"], e["oid"], ->(k) { events.key?(k) }, ->(k) { t?(events[k]["retired"]) }, r)
          next
        end
        anc = (e["window"] || {})["anchor"]
        r.warn(where, "ウィンドウの起点 '#{anc}' が使用終了の項目です（新しい症例では予定が出ません）") if ix[:items].key?(anc) && item_retired?(ix, anc)
        event_form_refs(e).each do |fo, ret|
          next unless t?(ret)

          if t?((forms[fo] || {})["retired"])
            r.warn("#{where}/#{fo}", "フォームごと使用終了のため、この Visit での使用終了は要りません")
          else
            check_replaced_by("#{where}/#{fo}", ret["replaced_by"], fo, form_exists, form_retired, r)
          end
        end
        if event_form_refs(e).any? && event_form_refs(e).all? { |fo, ret| t?((forms[fo] || {})["retired"]) || t?(ret) }
          r.warn(where, "すべてのフォームが使用終了です。Visit ごと使用終了（retired）にしてください")
        end
      end

      # 使用中の要素から使用終了の項目への参照
      retired_refs = lambda do |src|
        refs = begin
          Ecdsl.parse(src)[1]
        rescue Ecdsl::DslError
          next Set.new # 構文エラーは check_expr で報告する
        end
        refs.map { _1.partition("@")[0] }.to_set.select { ix[:items].key?(_1) && item_retired?(ix, _1) }.to_set
      end

      ix[:items].each do |k, (f, _, it)|
        next if item_retired?(ix, k)

        %w[show_if derivation].each do |key|
          next unless it.key?(key)

          rr = retired_refs.call(it[key])
          r.warn("forms/#{f['oid']}/#{it['oid']}.#{key}", "使用終了の項目 #{rr.sort.join(', ')} を参照しています（新しい症例では空欄になります）") if rr.any?
        end
      end
      (spec["edit_checks"] || []).each do |ec|
        next unless ec.fetch("active", true)

        where = "edit_checks/#{ec['oid']}"
        if ix[:items].key?(ec["target"]) && item_retired?(ix, ec["target"])
          r.warn(where, "target が使用終了の項目です。チェックを無効（active: false）にするか、後継の項目に付け替えてください")
        end
        rr = retired_refs.call(ec["assert"]) | (ec.key?("condition") ? retired_refs.call(ec["condition"]) : Set.new)
        r.warn(where, "使用終了の項目 #{rr.sort.join(', ')} を参照しています（新しい症例では判定不能（skip）になります）") if rr.any?
      end

      cohort = Randomizations.cohort_item(spec)
      if ix[:items].key?(cohort) && item_retired?(ix, cohort)
        r.err("randomizations", "群の項目 '#{cohort}' が使用終了の項目です（新しい症例を割り付けられません）")
      end
      Randomizations.designs(spec).each do |d|
        rz = d.design
        w = d.where
        r.err(w, "eligibility_form '#{rz['eligibility_form']}' が使用終了のフォームです") if t?((forms[rz["eligibility_form"]] || {})["retired"])
        r.err(w, "trigger_event '#{rz['trigger_event']}' が使用終了の Visit です") if t?((events[rz["trigger_event"]] || {})["retired"])
        if event_form_refs(events[rz["trigger_event"]] || {}).any? { |fo, ret| fo == rz["eligibility_form"] && t?(ret) }
          r.err(w, "eligibility_form '#{rz['eligibility_form']}' が trigger_event '#{rz['trigger_event']}' で使用終了です")
        end
        (rz["factors"] || []).each do |fct|
          if ix[:items].key?(fct["item"]) && item_retired?(ix, fct["item"])
            r.err(w, "割付因子 '#{fct['item']}' が使用終了の項目です（新しい症例を割り付けられません）")
          end
        end
        cond_item = Randomizations.target_item(d.target)
        if ix[:items].key?(cond_item) && item_retired?(ix, cond_item)
          r.err(w, "target.condition の項目 '#{cond_item}' が使用終了の項目です（新しい症例を割り付けられません）")
        end
      end
      ai = spec["study"]["ai"] || {}
      %w[reference_date reference_fallback].each do |key|
        v = ai[key]
        r.warn("study.ai.#{key}", "'#{v}' が使用終了の項目です（新しい症例では起点が決まりません）") if ix[:items].key?(v) && item_retired?(ix, v)
      end
    end

    # ------------------------------------------------------------ AI に渡す相対日の起点
    def check_ai_reference(spec, ix, r)
      ai = spec["study"]["ai"] || {}
      has_rand = Randomizations.any?(spec)
      default = has_rand ? "SYS.RANDDT" : "SYS.ENRLDT"
      ref = t?(ai["reference_date"]) ? ai["reference_date"] : default
      fb = ai["reference_fallback"]
      [ [ "reference_date", ai["reference_date"] ], [ "reference_fallback", fb ] ].each do |key, v|
        next unless t?(v)

        path = "study.ai.#{key}"
        if v.start_with?("SYS.")
          if !Ecdsl::SYSTEM_VALUES.key?(v)
            r.err(path, "システム値 '#{v}' はありません（使えるもの: #{Ecdsl::SYSTEM_VALUES.keys.join(', ')}）")
          elsif v == "SYS.RANDDT" && !has_rand
            r.err(path, "SYS.RANDDT（割付日）は randomization のある試験でだけ使えます")
          elsif (k = Randomizations.rand_date_stage(v)) && k > 1 && !Randomizations.stages(spec).include?(k)
            r.err(path, "#{v}（#{k} 段目の割付日）は #{k} 段目の割付のある試験でだけ使えます")
          end
        elsif !ix[:items].key?(v)
          r.err(path, "項目 '#{v}' が存在しません")
        elsif ix[:items][v][2]["data_type"] != "date"
          r.err(path, "相対日の起点は date 型の項目にしてください（部分日付は不可）")
        end
      end
      r.err("study.ai.reference_fallback", "reference_fallback が reference_date と同じです") if t?(fb) && fb == ref
      if has_rand && ref != "SYS.RANDDT"
        r.warn("study.ai.reference_date", "割付のある試験ですが、起点が '#{ref}' です。Visit ウィンドウ（Day 1 = 割付日）と Day がずれます")
      end
      return unless ref == "SYS.RANDDT" && !t?(fb)

      r.warn("study.ai.reference_fallback", "起点が割付日のため、割付前の症例（スクリーニング脱落など）の日付は AI に渡せません。" \
                                            "reference_fallback（同意取得日の項目など）を指定してください")
    end

    # 症例の日付の項目（study.subjects の consent_date・treatment_end・observation_end。DS-05 4.2。Python 版の check_subject_dates と同じ）
    # log の Visit のフォームは繰り返しの項目グループ 1 つだけ（行ごとに入力完了にするため。DS-05 決定 12）
    def check_log_forms(spec, r)
      forms = (spec["forms"] || []).to_h { [ _1["oid"], _1 ] }
      seen = Set.new
      (spec["events"] || []).each do |e|
        next unless e["type"] == "log"

        event_form_oids(e).each do |fo|
          next if seen.include?(fo) || !forms.key?(fo)

          seen << fo
          gs = forms[fo]["item_groups"]
          next if gs.size == 1 && t?(gs[0]["repeating"])

          r.err("forms/#{fo}", "log の Visit（#{e['oid']}）のフォーム '#{fo}' は、繰り返しの項目グループ 1 つだけにしてください" \
                               "（行ごとに入力完了にするため。DS-05 決定 12）")
        end
      end
    end

    # Visit の予定の起点（events[].window.anchor。DS-05 7.2）。日付（システム値か date 型の項目）だけを書く
    def check_window_anchor(spec, ix, e, r)
      anc = (e["window"] || {})["anchor"]
      return unless t?(anc)

      where = "events/#{e['oid']}"
      if anc.start_with?("SYS.")
        if !Ecdsl::SYSTEM_VALUES.key?(anc)
          r.err(where, "window.anchor のシステム値 '#{anc}' はありません（使えるもの: #{Ecdsl::SYSTEM_VALUES.keys.join(', ')}）")
        elsif anc == "SYS.RANDDT" && !Randomizations.any?(spec)
          r.err(where, "window.anchor の SYS.RANDDT（割付日）は randomization のある試験でだけ使えます")
        elsif (k = Randomizations.rand_date_stage(anc)) && k > 1 && !Randomizations.stages(spec).include?(k)
          r.err(where, "window.anchor の #{anc}（#{k} 段目の割付日）は #{k} 段目の割付のある試験でだけ使えます")
        end
        return
      end
      if ix[:events].key?(anc)
        r.err(where, "window.anchor '#{anc}' は Visit です。起点の日付（SYS.RANDDT・SYS.ENRLDT・date 型の項目）を書いてください")
        return
      end
      unless ix[:items].key?(anc)
        r.err(where, "window.anchor '#{anc}' が存在しません")
        return
      end
      f, g, it = ix[:items][anc]
      r.err(where, "window.anchor は date 型の項目にしてください（部分日付は不可）") if it["data_type"] != "date"
      r.err(where, "window.anchor に繰り返しの項目グループの項目は使えません") if t?(g["repeating"])
      evs = spec["events"].select { event_form_oids(_1).include?(f["oid"]) }
      if evs.size != 1 || t?(evs[0]["repeating"]) || %w[log unscheduled].include?(evs[0]["type"])
        now = evs.map { _1["oid"] }.join(", ").then { _1.empty? ? "なし" : _1 }
        r.err(where, "window.anchor のフォーム '#{f['oid']}' は、繰り返さない 1 つの Visit（log・unscheduled を除く）だけで使ってください（今: #{now}）")
      elsif evs[0]["oid"] == e["oid"]
        r.warn(where, "window.anchor '#{anc}' がこの Visit のフォームの項目です（入力するまで予定が出ません）")
      end
    end

    def check_subject_dates(spec, ix, r)
      c = spec["study"]["subjects"] || {}
      o = c["observation_end"]
      refs = [ [ "study.subjects.consent_date", c["consent_date"], "date" ], [ "study.subjects.treatment_end", c["treatment_end"], "date" ] ]
      if t?(o)
        refs += [ [ "study.subjects.observation_end.date", o["date"], "date" ], [ "study.subjects.observation_end.reason", o["reason"], "choice" ],
                  [ "study.subjects.observation_end.withdrawal_date", o["withdrawal_date"], "date" ] ]
      end
      refs.each do |path, v, kind|
        next unless t?(v)

        unless ix[:items].key?(v)
          r.err(path, "項目 '#{v}' が存在しません")
          next
        end
        f, g, it = ix[:items][v]
        r.err(path, "症例の日付は date 型の項目にしてください（部分日付は不可）") if kind == "date" && it["data_type"] != "date"
        r.err(path, "終了理由は選択肢（single_choice）の項目にしてください") if kind == "choice" && it["data_type"] != "single_choice"
        r.err(path, "繰り返しの項目グループの項目は使えません") if t?(g["repeating"])
        evs = spec["events"].select { event_form_oids(_1).include?(f["oid"]) }
        if evs.size != 1 || t?(evs[0]["repeating"]) || %w[log unscheduled].include?(evs[0]["type"])
          now = evs.map { _1["oid"] }.join(", ").then { _1.empty? ? "なし" : _1 }
          r.err(path, "フォーム '#{f['oid']}' は、繰り返さない 1 つの Visit（log・unscheduled を除く）だけで使ってください（今: #{now}）")
        end
        r.warn(path, "'#{v}' が使用終了の項目です（新しい症例では日付が入りません）") if item_retired?(ix, v)
      end
      return unless t?(o)

      fo = o["date"].split(".")[0]
      %w[reason withdrawal_date].each do |k|
        if t?(o[k]) && o[k].split(".")[0] != fo
          r.err("study.subjects.observation_end.#{k}", "観察終了日（#{o['date']}）と同じフォームの項目にしてください")
        end
      end
      cl = ix[:items].key?(o["reason"]) ? ix[:items][o["reason"]][2]["codelist"] : nil
      if ix[:codelists].key?(cl)
        codes = ix[:codelists][cl]["items"].map { s(_1["code"]) }
        o["completed"].each do |code|
          r.err("study.subjects.observation_end.completed", "コード '#{s(code)}' が終了理由のコードリスト #{cl} にありません") unless codes.include?(s(code))
        end
      end
      r.err("study.subjects.treatment_end", "治療終了日と観察終了日に同じ項目は使えません") if c["treatment_end"] == o["date"]
    end

    # ------------------------------------------------------------ 3. EC-DSL の式
    def check_where(ast, where, ix, r)
      ok = true
      Ecdsl.walk(ast) do |node|
        next unless node[0] == :where

        src = node[1][1]
        base, _, ev = src.partition("@")
        next unless ix[:items].key?(base) # 存在しない項目は参照の検査で報告する

        f, g, = ix[:items][base]
        unless t?(g["repeating"])
          r.err(where, "where の左側 #{src} は繰り返し項目ではありません")
          ok = false
        end
        Ecdsl.refs_of(node[2]).each do |ref|
          b, _, e = ref.partition("@")
          next unless ix[:items].key?(b)

          f2, g2, = ix[:items][b]
          if f2["oid"] == f["oid"] && g2["oid"] != g["oid"] && t?(g2["repeating"])
            r.err(where, "where の条件の #{ref} は、#{src} とは別の繰り返しグループ（#{g2['oid']}）の項目です。行を対応づけられません")
            ok = false
          end
          if g2["oid"] == g["oid"] && !e.empty? && e != ev
            r.err(where, "where の条件の #{ref} のイベント指定が左側（#{src}）と異なります。条件側の @ は省略できます")
            ok = false
          end
        end
      end
      ok
    end

    def check_this(src, where, target, ix, r)
      ast = begin
        Ecdsl.parse(src)[0]
      rescue Ecdsl::DslError
        return false # 構文エラーは check_expr で報告する
      end
      inside = Set.new.compare_by_identity
      Ecdsl.walk(ast) { |node| Ecdsl.walk(node[2]) { inside << _1 } if node[0] == :where }
      tg = ix[:items].key?(target) ? ix[:items][target][1] : nil
      found = false
      Ecdsl.walk(ast) do |node|
        next unless node[0] == :call && node[1] == "this"

        found = true
        r.err(where, "this() は where の条件の中でだけ使えます") unless inside.include?(node)
        arg = node[2][0]
        unless Ecdsl.node?(arg) && arg[0] == :ref
          r.err(where, "this() の引数は項目の参照にしてください")
          next
        end
        base = arg[1].partition("@")[0]
        if ix[:items].key?(base) && !tg.nil? && ix[:items][base][1]["oid"] != tg["oid"]
          r.err(where, "this(#{arg[1]}) は target（#{target}）と同じ繰り返しグループの項目にしてください")
        end
      end
      r.err(where, "this() を使うチェックの target（#{target}）は繰り返し項目にしてください") if found && !tg.nil? && !t?(tg["repeating"])
      found
    end

    def check_expr(src, where, ix, r)
      ast, refs = begin
        Ecdsl.parse(src)
      rescue Ecdsl::DslError => e
        r.err(where, "式の構文エラー: #{e.message}  式: #{src}")
        return false
      end
      ok = check_where(ast, where, ix, r)
      refs.each do |ref|
        base, _, ev = ref.partition("@")
        if base.start_with?("SYS.")
          unless Ecdsl::SYSTEM_VALUES.key?(base)
            r.err(where, "システム値 '#{base}' は定義されていません（使用可能: #{Ecdsl::SYSTEM_VALUES.keys.join(', ')}）")
            ok = false
          end
          next
        end
        unless ix[:items].key?(base)
          r.err(where, "項目 '#{base}' が存在しません")
          ok = false
        end
        if !ev.empty? && !ix[:events].key?(ev)
          r.err(where, "イベント '#{ev}' が存在しません")
          ok = false
        end
      end
      ok
    end

    # 評価中の Visit によって決まらない参照（DS-06 4.2）を警告する
    def check_visit_refs(ec, where, ix, r)
      form_t = ec["target"].split(".")[0]
      events = ix[:events].values
      ev_t = events.select { event_form_oids(_1).include?(form_t) }
      seen = Set.new
      %w[assert condition].each do |key|
        next unless ec.key?(key)

        refs = begin
          Ecdsl.parse(ec[key])[1]
        rescue Ecdsl::DslError
          next
        end
        refs.each do |ref|
          base, _, ev = ref.partition("@")
          next if !ev.empty? || base.start_with?("SYS.") || seen.include?(base)

          seen << base
          form = base.split(".")[0]
          next if form == form_t || ev_t.all? { event_form_oids(_1).include?(form) }

          ev_f = events.select { event_form_oids(_1).include?(form) }
          fixed = ev_f.size == 1 && !(t?(ev_f[0]["repeating"]) || ev_f[0]["type"] == "unscheduled")
          next if fixed

          lacking = ev_t.reject { event_form_oids(_1).include?(form) }.map { _1["oid"] }
          r.warn(where, "参照 '#{base}' は Visit #{lacking.join(', ')} で評価するとき値が決まらず、判定不能（skip）になります。" \
                        "'#{base}@<イベント>' と書いてください")
        end
      end
    end

    def uses_visit(ec)
      exprs = [ ec["assert"], ec.fetch("condition", "") ].join(" ")
      [ exprs.include?("in_window"), exprs.include?("SYS.RANDDT") ]
    end

    # ------------------------------------------------------------ 4. エディットチェックとテストケース
    def check_edit_checks(spec, ix, r)
      windows = spec["events"].select { t?(_1["window"]) }.to_h { [ _1["oid"], _1["window"] ] }
      groups = ix[:items].transform_values { _1[1]["oid"] } # 行の対応づけに使う（項目 → グループ）
      rz = Randomizations.designs(spec)
      (spec["edit_checks"] || []).each do |ec|
        where = "edit_checks/#{ec['oid']}"
        r.err(where, "target '#{ec['target']}' が存在しません") unless ix[:items].key?(ec["target"])
        need_ev, need_rand = uses_visit(ec)
        need_row = false
        n_err = r.errors.size
        %w[assert condition].each do |key|
          need_row = check_this(ec[key], "#{where}.#{key}", ec["target"], ix, r) || need_row if ec.key?(key)
        end
        this_ok = r.errors.size == n_err
        r.err(where, "割付日（SYS.RANDDT）を使うチェックですが、randomization が定義されていません") if need_rand && !t?(rz)
        [ ec["assert"], ec.fetch("condition", "") ].join(" ").scan(/SYS\.RANDDT([2-5])\b/).flatten.map(&:to_i).uniq.sort.each do |k|
          next unless t?(rz) && rz.none? { _1.stage == k }

          r.err(where, "#{k} 段目の割付日（SYS.RANDDT#{k}）を使うチェックですが、#{k} 段目の割付がありません")
        end
        if need_ev
          form = ec["target"].split(".")[0]
          evs = spec["events"].select { event_form_oids(_1).include?(form) && t?(_1["window"]) }.map { _1["oid"] }
          r.warn(where, "フォーム #{form} を含むイベントにウィンドウがなく、in_window() は常に判定不能（skip）になります") if evs.empty?
        end
        if ec["category"] == "visit_window" && !t?(ec["deviation"])
          r.warn(where, "Visit ウィンドウのチェックに deviation: true がありません（確認後に逸脱一覧へ載りません）")
        end
        ok = check_expr(ec["assert"], "#{where}.assert", ix, r)
        ok = check_expr(ec["condition"], "#{where}.condition", ix, r) && ok if ec.key?("condition")
        check_visit_refs(ec, where, ix, r) if ok && ix[:items].key?(ec["target"])
        r.ai_count["チェック"] += 1 if ec["origin"] == "ai"
        tests = ec["tests"] || []
        kinds = tests.map { _1["expect"] }.to_set
        r.warn(where, "テストケースに pass と fail の両方がありません（URS-EC-005）") unless %w[pass fail].all? { kinds.include?(_1) }
        next unless ok && this_ok

        tests.each.with_index(1) { |t, i| run_test(ec, t, i, where, ix, groups, windows, need_row, need_ev, r) }
      end
    end

    def run_test(ec, t, i, where, ix, groups, windows, need_row, need_ev, r)
      t["data"].each_key do |k|
        base = k.partition("@")[0]
        r.err("#{where}.tests[#{i}]", "データのキー '#{k}' が存在しない項目です") unless ix[:items].key?(base) || Ecdsl::SYSTEM_VALUES.key?(base)
      end
      data = t["data"].dup
      data[Ecdsl::CTX_GROUPS] = groups
      if t.key?("row")
        data.update(Ecdsl::CTX_ROW => t["row"], Ecdsl::CTX_TARGET_GROUP => groups[ec["target"]])
      elsif need_row
        r.err("#{where}.tests[#{i}]", "this() を使うチェックのテストには row（評価する行）が必要です")
      end
      if t.key?("event")
        form = ec["target"].split(".")[0]
        if !ix[:events].key?(t["event"])
          r.err("#{where}.tests[#{i}]", "event '#{t['event']}' が存在しません")
        elsif !event_form_oids(ix[:events][t["event"]]).include?(form)
          r.warn("#{where}.tests[#{i}]", "event #{t['event']} にフォーム #{form} がありません")
        end
        data.update(Ecdsl::CTX_EVENT => t["event"], Ecdsl::CTX_REPEAT => t.fetch("repeat", 1), Ecdsl::CTX_WINDOWS => windows)
      elsif need_ev
        r.err("#{where}.tests[#{i}]", "in_window() を使うチェックのテストには event（評価する Visit）が必要です")
      end
      label = t.fetch("name", "##{i}")
      got = begin
        Timeout.timeout(TEST_TIMEOUT) { Ecdsl.run_check(ec["condition"], ec["assert"], data) }
      rescue Timeout::Error
        r.err("#{where}.tests[#{label}]", "評価が #{(TEST_TIMEOUT * 1000).to_i} ms を超えました（DS-03 4.2）")
        return
      rescue StandardError => e
        r.err("#{where}.tests[#{label}]", "評価の誤り: #{e.message}")
        return
      end
      if got != t["expect"]
        r.err("#{where}.tests[#{label}]", "期待 #{t['expect']} に対して結果 #{got}")
      else
        r.info("#{where}.tests[#{label}]", "OK（#{got}）")
      end
    end

    # ------------------------------------------------------------ 割付（DS-09 4.2）
    RZ_CONST = %q{(-?[0-9]+(?:\.[0-9]+)?|'[^'|]*')}
    RZ_ITEM = '([A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})'
    # Python の re.match の ^…$（$ は末尾の改行の前でも合う）と同じ
    RZ_IN = /\A\s*#{RZ_ITEM}\s+in\s+\[(.*)\]\s*(?=\n?\z)/
    RZ_LIST = /\A\s*#{RZ_CONST}(\s*,\s*#{RZ_CONST})*\s*(?=\n?\z)/
    RZ_CMP = /\A\s*#{RZ_ITEM}\s*(==|!=|<=|>=|<|>)\s*#{RZ_CONST}\s*(?=\n?\z)/

    def rz_condition_ok?(item, cond)
      if (m = RZ_IN.match(cond))
        return m[1] == item && RZ_LIST.match?(m[2])
      end

      cond.split(/\s+and\s+/, -1).all? do |part|
        m = RZ_CMP.match(part)
        m && m[1] == item
      end
    end

    # 割付（DS-09 4 章）。割付ごとの設計と、複数の割付（randomizations。決定 22・23）の群の項目・群・決まった群・段と対象
    def check_randomization(spec, ix, r)
      if t?(spec["randomization"]) && t?(spec["randomizations"])
        r.err("randomizations", "randomization と randomizations は一緒に書けません（割付が 1 つなら randomization、群ごとの割付なら randomizations）")
      elsif t?(spec["randomizations"])
        check_rand_list(spec, ix, r)
      end
      designs = Randomizations.designs(spec)
      designs.each { check_rand_design(_1.design, _1.where, ix, r, _1.stage) }
      return unless designs.any? && spec["study"]["blinding"] != "open"

      r.info(designs.size == 1 ? designs.first.where : "randomizations", "盲検試験: 割付群は MCP・盲検ロールの出力から除外されます（URS-RND-008）")
    end

    # 複数の割付（DS-09 決定 22・23）: 割付の id、群の項目と 1 段目の群・決まった群、2 段目からの段と対象、段ごとの群のコード
    def check_rand_list(spec, ix, r)
      rs = spec["randomizations"]
      rs["list"].map { _1["id"] }.tally.select { |_, n| n > 1 }.keys.sort.each { r.err("randomizations", "割付の id '#{_1}' が重複しています") }
      if t?(rs["cohort_item"])
        check_cohorts(spec, ix, r)
      else
        check_no_cohort(spec, r)
      end
      check_stages(spec, ix, r)
      check_stage_arms(spec, r)
    end

    # 群ごとの割付（DS-09 決定 22）: 群の項目・1 段目の割付ごとの群・決まった群
    def check_cohorts(spec, ix, r)
      rs = spec["randomizations"]
      where = "randomizations"
      item = rs["cohort_item"]
      codes = cohort_codes(spec, ix, item, where, r)
      first = rs["list"].select { _1.fetch("stage", 1) == 1 }
      owner = check_cohort_lists(first, codes, item, r)
      fixed = check_fixed_cohorts(spec, codes, owner, item, r)
      (codes || []).each do |c|
        r.info(where, "群 '#{c}' には割付も決まった群もありません（出力の ARMCD・ARM は空）") unless owner.key?(c) || fixed.key?(c)
      end
      parts = first.map { "#{_1['id']}: #{Array(_1['cohorts']).join('・')}" } + Randomizations.fixed_arms(spec).map { "#{_1['cohort']} は #{_1['code']}" }
      r.info(where, "群ごとの割付: 群の項目 #{item}（#{parts.join('、')}）")
    end

    # 群の項目の確かめ。群のコード（コードリストのコード）を返す。分からなければ nil
    def cohort_codes(spec, ix, item, where, r)
      it = ix[:items][item]
      if item.start_with?("SYS.")
        r.err(where, "群の項目にシステム値は使えません（CRF の single_choice の項目にしてください）")
      elsif !it
        r.err(where, "群の項目 '#{item}' が存在しません")
      elsif t?(it[1]["repeating"])
        r.err(where, "繰り返すグループの項目は群の項目にできません（1 症例 1 値でないため）")
      elsif it[2]["data_type"] != "single_choice"
        r.err(where, "群の項目 '#{item}' は single_choice にしてください（値のコードが群）")
      else
        cl = (spec["codelists"] || []).find { _1["oid"] == it[2]["codelist"] }
        return cl && cl["items"].map { s(_1["code"]) }
      end
      nil
    end

    # 1 段目の割付ごとの群。群 → 割付の id を返す
    def check_cohort_lists(first, codes, item, r)
      owner = {}
      first.each do |e|
        w = "randomizations/#{e['id']}"
        r.err(w, "群の項目（cohort_item）のある試験では、1 段目の割付に cohorts（この割付で割り付ける群）が要ります") unless t?(e["cohorts"])
        Array(e["cohorts"]).each do |c|
          r.err(w, "群 '#{c}' が群の項目 #{item} のコードリストにありません") if codes && !codes.include?(c)
          if owner.key?(c)
            r.err(w, "群 '#{c}' が割付 #{owner[c]} にもあります（1 段目の割付は群ごとに 1 つ）")
          else
            owner[c] = e["id"]
          end
        end
      end
      owner
    end

    # 決まった群。群 → 決まった群を返す
    def check_fixed_cohorts(spec, codes, owner, item, r)
      fixed = {}
      Randomizations.fixed_arms(spec).each do |fa|
        c = fa["cohort"]
        w = "randomizations.fixed_arms[#{c}]"
        r.err(w, "群 '#{c}' が群の項目 #{item} のコードリストにありません") if codes && !codes.include?(c)
        r.err(w, "群 '#{c}' には割付 #{owner[c]} があるため、決まった群は書けません") if owner.key?(c)
        r.err(w, "群が重複しています") if fixed.key?(c)
        fixed[c] = fa
      end
      fixed
    end

    # 群の項目のない randomizations（群に分けずに再割付だけをする試験。決定 23）: 1 段目の割付は 1 つ、群・決まった群は書かない
    def check_no_cohort(spec, r)
      first = spec["randomizations"]["list"].select { _1.fetch("stage", 1) == 1 }
      if first.size != 1
        r.err("randomizations", "群の項目（cohort_item）がないときは、1 段目の割付を 1 つにしてください（群ごとに割り付けるなら cohort_item を書きます）")
      end
      first.each { r.err("randomizations/#{_1['id']}", "群の項目（cohort_item）がないため、cohorts は書けません") if _1.key?("cohorts") }
      r.err("randomizations.fixed_arms", "決まった群は群の項目（cohort_item）のある試験でだけ書けます") if Randomizations.fixed_arms(spec).any?
    end

    # 2 段目からの割付（同じ症例の再割付。決定 23）: 段の並び・群は書かない・対象（直前の段の群と 1 つの項目の条件）
    def check_stages(spec, ix, r)
      rs = spec["randomizations"]
      stages = rs["list"].map { _1.fetch("stage", 1) }.to_set
      blinded = spec["study"]["blinding"] != "open"
      rs["list"].each do |e|
        st = e.fetch("stage", 1)
        w = "randomizations/#{e['id']}"
        if st == 1
          r.err(w, "target（再割付の対象）は 2 段目からの割付だけに書けます") if e.key?("target")
          next
        end
        r.err(w, "cohorts は 1 段目の割付だけに書けます（2 段目からは target で対象を書きます）") if e.key?("cohorts")
        r.err(w, "#{st - 1} 段目の割付がないため、#{st} 段目の割付は書けません") unless stages.include?(st - 1)
        t = e["target"] || {}
        prev = rs["list"].select { _1.fetch("stage", 1) == st - 1 }.flat_map { Array(_1["arms"]).map { |a| s(a["code"]) } }.to_set
        Array(t["arms"]).each do |a|
          r.err(w, "target.arms の群 '#{a}' が #{st - 1} 段目の割付の群にありません") if prev.any? && !prev.include?(a)
        end
        check_target_condition(t["condition"], w, ix, r) if t.key?("condition")
        next unless t?(t["arms"]) && blinded

        r.warn(w, "盲検の試験で、前の段の群で #{st} 段目の対象を決めています。対象かどうか（割付待ちなど）で、" \
                  "盲検の人にも前の段の群が推測できます（画面は対象かだけを出し、理由と群は出しません。DS-09 決定 23）")
      end
      check_target_overlap(rs, r)
      stages.select { _1 > 1 }.sort.each do |st|
        parts = rs["list"].select { _1.fetch("stage", 1) == st }.map { "#{_1['id']}（#{Randomizations.target_text(_1['target'], st)}）" }
        r.info("randomizations", "#{st} 段目の割付（再割付）: #{parts.join('、')}")
      end
    end

    # 再割付の対象の条件: 1 つの項目（CRF の繰り返さないグループの項目）の条件
    def check_target_condition(cond, w, ix, r)
      item = Randomizations.target_item("condition" => cond)
      if !item || !rz_condition_ok?(item, cond)
        r.err(w, "target.condition「#{cond}」は使えない形です。1 つの項目と定数の比較を and でつなぐか、項目 in [...] にしてください" \
                 "（計算・関数・or・2 つ以上の項目は使えない。DS-09 4.5）")
      elsif item.start_with?("SYS.")
        r.err(w, "target.condition にシステム値は使えません（CRF の項目にしてください）")
      elsif !ix[:items].key?(item)
        r.err(w, "target.condition の項目 '#{item}' が存在しません")
      elsif t?(ix[:items][item][1]["repeating"])
        r.err(w, "繰り返すグループの項目は target.condition に使えません（1 症例 1 値でないため）")
      end
    end

    # 「項目 in [...]」の定数の集合（ほかの形は nil）
    def in_values(cond)
      m = RZ_IN.match(cond.to_s)
      m && m[2].scan(Regexp.new(RZ_CONST)).flatten.to_set
    end

    # 同じ段の 2 つの割付の対象が重なりうる（重なった症例は割り付けられない）。前の段の群が重ならないか、同じ項目の in [...] の値が
    # 重ならなければ重ならない。分かる範囲で警告する
    def check_target_overlap(rs, r)
      rs["list"].select { _1.fetch("stage", 1) > 1 }.group_by { _1.fetch("stage", 1) }.each do |st, es|
        es.each_with_index do |a, i|
          es.drop(i + 1).each do |b|
            ta = a["target"] || {}
            tb = b["target"] || {}
            next if t?(ta["arms"]) && t?(tb["arms"]) && !ta["arms"].intersect?(tb["arms"])

            va = in_values(ta["condition"])
            vb = in_values(tb["condition"])
            next if va && vb && Randomizations.target_item(ta) == Randomizations.target_item(tb) && !va.intersect?(vb)

            r.warn("randomizations/#{b['id']}", "#{st} 段目の割付 #{a['id']} と対象が重なるかもしれません" \
                                                "（両方に当たる症例は割り付けられません。target の群か条件で分けてください）")
          end
        end
      end
    end

    # 段ごとの群のコード（出力の ARMCD・ARMCD2…）が割付をまたいで重ならない。1 段目の決まった群は同じコードなら同じ名前
    def check_stage_arms(spec, r)
      owners = {}
      spec["randomizations"]["list"].each do |e|
        st = e.fetch("stage", 1)
        arm_owner = (owners[st] ||= {})
        col = st == 1 ? "ARMCD" : "ARMCD#{st}"
        e["arms"].each do |a|
          if arm_owner.key?(a["code"]) && arm_owner[a["code"]] != e["id"]
            r.err("randomizations/#{e['id']}", "群のコード '#{a['code']}' が割付 #{arm_owner[a['code']]} の群と重なっています" \
                                               "（出力の #{col} で見分けるため、#{st} 段目の群のコードは割付をまたいで別にしてください）")
          end
          arm_owner[a["code"]] ||= e["id"]
        end
      end
      arm_owner = owners[1] || {}
      names = {}
      Randomizations.fixed_arms(spec).each do |fa|
        w = "randomizations.fixed_arms[#{fa['cohort']}]"
        if arm_owner.key?(fa["code"])
          r.err(w, "群のコード '#{fa['code']}' が割付 #{arm_owner[fa['code']]} の群と重なっています")
        elsif names.key?(fa["code"]) && names[fa["code"]] != fa["name"]
          r.err(w, "群のコード '#{fa['code']}' がほかの決まった群と同じで、名前が違います（同じ群なら名前も同じにしてください）")
        end
        names[fa["code"]] ||= fa["name"]
      end
    end

    # 1 つの割付の設計（方式・Visit・群・ブロック・因子）。stage はその割付の段（前の段の群の因子を確かめる）
    def check_rand_design(rz, where, ix, r, stage = 1)
      r.err(where, "trigger_event '#{rz['trigger_event']}' が存在しません") unless ix[:events].key?(rz["trigger_event"])
      if t?(rz["eligibility_form"]) && !ix[:forms].key?(rz["eligibility_form"])
        r.err(where, "eligibility_form '#{rz['eligibility_form']}' が存在しません")
      end
      codes = rz["arms"].map { _1["code"] }
      r.err(where, "群のコードが重複しています") if codes.uniq.size != codes.size
      total = rz["arms"].sum { _1["ratio"] }
      (rz["block_sizes"] || []).each { |b| r.err(where, "ブロックサイズ #{b} が割付比の合計 #{total} の倍数ではありません") unless (b % total).zero? }
      seen = Set.new
      (rz["factors"] || []).each { |fct| check_factor(fct, ix, seen, where, r, stage) }
      r.info(where, "割付表方式: 割付表は非盲検統計担当者が画面から登録します（spec には書かない。URS-RND-010）") if rz["method"] == "list"
      return unless rz["method"] == "permuted_block" && t?(rz["factors"])

      r.warn(where, "permuted_block では factors を使いません（層別するなら stratified_block）")
    end

    def check_factor(fct, ix, seen, where, r, stage)
      item = fct["item"]
      w = "#{where}.factors[#{item}]"
      r.err(w, "因子が重複しています") if seen.include?(item)
      seen << item
      if (k = Randomizations.arm_factor_stage(item))
        if k >= stage
          r.err(w, "因子 #{item}（#{k} 段目の群）は #{k + 1} 段目からの割付でだけ使えます")
        elsif !fct.key?("levels")
          r.info(w, "#{k} 段目の群のコードを水準とします（盲検の人には水準を出しません。DS-09 決定 23）")
        end
      elsif item.start_with?("SYS.")
        if item != "SYS.SITE"
          r.err(w, "因子に使えるシステム値は SYS.SITE（症例の施設）と、2 段目からの割付の前の段の群（SYS.ARMCD・SYS.ARMCD2…）だけです")
        elsif !fct.key?("levels")
          r.info(w, "施設コードを水準とします")
        end
      else
        it = ix[:items][item]
        unless it
          r.err(w, "因子 '#{item}' が存在しません")
          return
        end
        r.err(w, "繰り返すグループの項目は因子にできません（1 症例 1 値でないため）") if t?(it[1]["repeating"])
        r.err(w, "因子 '#{item}' は single_choice ではないため levels が必要です") if !fct.key?("levels") && it[2]["data_type"] != "single_choice"
      end
      levels = fct["levels"] || []
      lcodes = levels.map { _1["code"] }
      r.err(w, "水準のコードが重複しています") if lcodes.uniq.size != lcodes.size
      levels.each do |lv|
        r.err("#{w}.#{lv['code']}", "水準のコードに | は使えません（層の名前の区切り）") if lv["code"].include?("|")
        next if rz_condition_ok?(item, lv["condition"])

        r.err("#{w}.#{lv['code']}",
              "条件「#{lv['condition']}」は使えない形です。因子の項目と定数の比較を and でつなぐか、#{item} in [...] にしてください" \
              "（計算・関数・or・ほかの項目は使えない。DS-09 4.2）")
      end
      r.err(w, "levels は 2 つ以上必要です") if fct.key?("levels") && fct["levels"].size < 2
    end

    # ------------------------------------------------------------ 電子署名と SDV（DS-10）
    def check_signatures(spec, ix, r)
      st = spec["study"]
      gcp = st["regulatory_category"] == "gcp"
      sg = st["signatures"] || {}
      sig_on = sg.fetch("enabled", gcp)
      r.warn("study.signatures", "GCP の試験で責任医師の署名を使わない設定です（URS-ESG。理由を記録してください）") if gcp && sg["enabled"] == false
      if t?(sig_on) && sg.fetch("level", "subject") == "form"
        (sg["forms"] || []).each do |oid|
          f = ix[:forms][oid]
          if !f
            r.err("study.signatures.forms", "フォーム '#{oid}' が存在しません")
          elsif t?(f["retired"])
            r.warn("study.signatures.forms", "フォーム '#{oid}' は使用終了です")
          end
        end
      end
      if t?(sig_on)
        how = sg.fetch("level", "subject") == "subject" ? "症例ごと（全フォームが入力完了の後）" : "フォームごと（#{(sg['forms'] || []).join('・')}）"
        r.info("study.signatures", "責任医師の署名: #{how}")
      end

      sd = st["sdv"] || {}
      sdv_on = sd.fetch("enabled", gcp)
      r.warn("study.sdv", "GCP の試験で SDV を使わない設定です（モニタリング計画と合っているか確認してください）") if gcp && sd["enabled"] == false
      flagged = spec["forms"].select { t?(_1["sdv"]) }.map { _1["oid"] } +
                spec["forms"].reject { t?(_1["sdv"]) }.flat_map do |f|
                  f["item_groups"].flat_map { |g| g["items"].select { t?(_1["sdv"]) }.map { |it| "#{f['oid']}/#{it['oid']}" } }
                end
      r.warn("study.sdv", "SDV を使わない試験では full_first_subjects は効きません") if sd.key?("full_first_subjects") && !t?(sdv_on)
      r.warn("forms", "SDV を使わない試験では sdv: true は効きません（study.sdv.enabled）") if flagged.any? && !t?(sdv_on)
      if t?(sdv_on) && flagged.empty? && !t?(sd["full_first_subjects"])
        r.warn("study.sdv", "SDV を使う設定ですが、対象（フォーム・項目の sdv: true、full_first_subjects）がありません")
      end
      return unless t?(sdv_on)

      extra = t?(sd["full_first_subjects"]) ? "、各施設の最初の #{sd['full_first_subjects']} 例は全項目" : ""
      r.info("study.sdv", "SDV の対象: 印 #{flagged.size} 件#{extra}")
    end

    # ------------------------------------------------------------ ロール（access_check.py）
    def sod_hits(perms)
      @sod.filter_map do |rule|
        left = (perms & rule["left"].to_set).sort
        right = (perms & rule["right"].to_set).sort
        [ left, right, rule["reason"] ] if left.any? && right.any?
      end
    end

    def check_roles(roles, r, blinding, prefix = "roles")
      roles.map { _1["code"] }.tally.each { |k, n| r.err(prefix, "ロール #{k} が #{n} 回定義されています") if n > 1 }
      roles.each_with_index do |role, i|
        where = "#{prefix}/#{i}（#{role['code']}）"
        perms = role["permissions"].to_set
        role["permissions"].each do |p|
          if !@scopes.key?(p)
            r.err(where, "権限 #{p} は DS-01 5.1 の一覧にありません")
          elsif @scopes[p] == "global"
            r.err(where, "権限 #{p} は範囲が「全体」で、試験のロールには入れられません（管理者権限だけ。DS-01 5.1）")
          end
        end
        blinded = role.fetch("blinded", true)
        if perms.include?("rand.unblinded_view") && t?(blinded)
          r.err(where, "rand.unblinded_view を持つロールは盲検ロールにできません。blinded: false を書いてください（DB の制約）")
        end
        r.warn(where, "blinded: false なのに rand.unblinded_view がありません（非盲検の区分だけが付きます）") if !t?(blinded) && !perms.include?("rand.unblinded_view")
        if blinding == "open" && perms.include?("rand.unblinded_view") && !role.key?("retired")
          r.info(where, "非盲検試験（blinding: open）で rand.unblinded_view を持つロールです")
        end
        sod_hits(perms).each do |left, right, why|
          r.err(where, "職務分離に反する権限の組 #{left.join('・')} と #{right.join('・')} を 1 つのロールに入れています（#{why}。DS-01 5.5）")
        end
        next unless t?(role["site_scoped"])

        study_only = perms.select { @scopes[_1] == "study" }.sort
        next if study_only.empty?

        r.err(where, "施設単位のロール（site_scoped: true）に範囲が「試験」の権限 #{study_only.join('・')} があります。" \
                     "施設を限った付与では使えません（付与時にエラー。DS-01 5.1）")
      end
    end

    def check_spec_access(spec, r)
      written = spec.key?("roles")
      roles = written ? spec["roles"] : @standard_roles
      blinding = (spec["study"] || {})["blinding"]
      if written
        check_roles(roles, r, blinding)
        have = roles.map { _1["code"] }.to_set
        missing = @standard_roles.map { _1["code"] }.reject { have.include?(_1) }
        if missing.any?
          r.err("roles", "標準のロール #{missing.join('・')} がありません。試験の作成時に EDC に入るため、spec に roles を書くなら" \
                         "すべて書きます（使わないものは retired。standard_roles.yaml）")
        end
      else
        r.info("roles", "roles がないため、標準のロール #{roles.size} 個（standard_roles.yaml）をそのまま使います")
      end
      n_active = roles.count { !_1.key?("retired") }
      r.info("roles", "ロール #{n_active} 個（使用終了 #{roles.size - n_active} 個）")
    end

    # ------------------------------------------------------------ 引用符のない値（Python と Rails で読み方が変わるもの）
    YAML_AMBIGUOUS = [
      [ /\A[-+]?[0-9][0-9_]*(?::[0-5]?[0-9])+(?:\.[0-9_]*)?(?=\n?\z)/,
        "時刻・60 進数の形（Python は 12:30 を 750、Rails は 45000 と読み、どちらも時刻にならない）" ],
      [ /\A[-+]?[0-9][0-9_]*(?:,[0-9_]*)+(?:\.[0-9_]*)?(?=\n?\z)/, "桁区切りの数の形（Python は文字列、Rails は数と読む）" ]
    ].freeze
    YAML_BOOL_NULL = %w[yes no true false on off null].freeze
    PYYAML_BOOL_NULL = YAML_BOOL_NULL.flat_map { [ _1, _1.capitalize, _1.upcase ] }.to_set.freeze

    def check_yaml_scalars(text, r)
      doc = begin
        Psych.parse(text)
      rescue Psych::SyntaxError
        return
      end
      return unless doc

      found = []
      doc.each do |n|
        next unless n.is_a?(Psych::Nodes::Scalar) && n.style == Psych::Nodes::Scalar::PLAIN

        why = YAML_AMBIGUOUS.find { |rx, _| rx.match?(n.value) }&.last
        if why.nil? && YAML_BOOL_NULL.include?(n.value.downcase) && !PYYAML_BOOL_NULL.include?(n.value)
          why = "大文字と小文字の混じった真偽値・null の形（Python は文字列、Rails は真偽値・null と読む）"
        end
        found << [ n.start_line + 1, n.start_column + 1, n.value, why ] if why
      end
      found.sort.each { |line, col, v, why| r.err("YAML #{line} 行 #{col} 桁", "値 #{v} は引用符で囲んでください: #{why}") }
    end
  end
end
