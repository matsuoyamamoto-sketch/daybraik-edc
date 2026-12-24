# frozen_string_literal: true

module StudyBuild
  # 画面編集（DS-03 決定 3・10、11.1）: 正規化した spec に、画面で直した属性を当てる。何も書かない計算。
  # 直せるのは決定 3 の範囲だけ（式・構造は Claude Code か YAML の取り込みで直す。2026-12-12 のユーザーの選択）
  #
  #   edits = { "item:VS.WEIGHT" => { "label" => { "ja" => "体重（kg）", "en" => "Weight" }, "range" => { "min" => 20, "max" => 200 } },
  #             "codelist:CL.SEX" => { "order" => [ "F", "M" ] }, "event:SCR" => { "forms" => [ "IC", "IE", "DM", "VS", "ECOG" ] } }
  #   spec = StudyBuild::SpecEdits.new(version.spec_json).apply(edits)   # => 直した spec（正規化した JSON の形）
  #   StudyBuild::SpecEdits.new(version.spec_json).values                # => 画面の欄の今の値（多言語のテキストは {ja, en}）
  #
  # | 要素 | 属性 |
  # |---|---|
  # | 項目 `item:FORM.ITEM` | label、help、range（{min, max}。数値の項目だけ）、required、cutoff_date（日付の項目だけ。DS-12 決定 24） |
  # | フォーム `form:FORM` | name、instructions、groups（項目グループの見出し { グループの OID => { label } }） |
  # | Visit `event:OID` | name、forms（その Visit のフォームの並び。今のフォームを全部 1 回ずつ並べる。2026-12-18） |
  # | コードリスト `codelist:OID` | decodes（{ コード => 表示 }）、order（選択肢の並び。今のコードを全部 1 回ずつ並べる） |
  # | チェック `check:OID` | active、message |
  #
  # - 多言語のテキストは { ja, en }（ja は必須。en が空なら日本語の文字列だけにする）。help・instructions・グループの見出しは null で消す
  # - cutoff_date（カットオフの基準の日付）は真偽: true で印（すでに対応する項目（items）付きの印があればそのまま）、false で外す。
  #   対応する項目は画面では書かない（Claude Code か YAML の取り込み。2026-12-14 のユーザーの選択）
  # - Visit のフォームの並び（2026-12-18 のユーザーの選択。症例の画面・CRF 見本の順）は並べ替えるだけ。足す・消す・使用終了は YAML か
  #   Claude Code。この Visit だけで使用終了にしたフォーム（{form, retired}）もその形のまま並べ替える
  # - 範囲の外の属性・知らない要素・型の違う値は Error（呼ぶ側が INVALID_INPUT にする）。結果の検査（lint）は呼ぶ側が plan で行う
  class SpecEdits
    class Error < StandardError
      attr_reader :code, :params

      def initialize(code, **params)
        @code = code
        @params = params
        super(code.to_s)
      end
    end

    MAX_ELEMENTS = 300
    MAX_TEXT = 2000
    NUMERIC_TYPES = %w[integer float].freeze
    DATE_TYPES = %w[date partial_date datetime].freeze
    ATTRS = { "item" => %w[label help range required cutoff_date], "form" => %w[name instructions groups], "event" => %w[name forms],
              "codelist" => %w[decodes order], "check" => %w[active message] }.freeze

    def initialize(spec_json)
      @spec = JSON.parse(JSON.generate(spec_json))
    end

    def apply(edits)
      raise Error.new(:not_hash) unless edits.is_a?(Hash)
      raise Error.new(:empty) if edits.empty?
      raise Error.new(:too_many, max: MAX_ELEMENTS) if edits.size > MAX_ELEMENTS

      edits.each do |key, attrs|
        kind, name = key.to_s.split(":", 2)
        raise Error.new(:unknown_element, key:) unless ATTRS.key?(kind) && name.present?
        raise Error.new(:not_hash_attrs, key:) unless attrs.is_a?(Hash) && attrs.any?

        unknown = attrs.keys.map(&:to_s) - ATTRS[kind]
        raise Error.new(:unknown_attr, key:, attr: unknown.join(", ")) if unknown.any?

        send("edit_#{kind}", key, name, attrs.transform_keys(&:to_s))
      end
      @spec
    end

    # 画面の欄の今の値（DS-03 11.1 の属性だけ）
    def values
      { items: item_values, forms: form_values, events: event_values,
        codelists: codelist_values, checks: (@spec["edit_checks"] || []).to_h { [ _1["oid"], { active: _1["active"] != false, message: pair(_1["message"]) } ] } }
    end

    private

    # ------------------------------------------------------------ 当てる
    def edit_item(key, name, attrs)
      form_oid, item_oid = name.split(".", 2)
      item = find_form(key, form_oid)["item_groups"].flat_map { _1["items"] }.find { _1["oid"] == item_oid }
      raise Error.new(:unknown_element, key:) unless item

      set_text(item, "label", attrs["label"], key:) if attrs.key?("label")
      set_text(item, "help", attrs["help"], key:, optional: true) if attrs.key?("help")
      set_range(item, attrs["range"], key) if attrs.key?("range")
      item["required"] = bool!(attrs["required"], key, "required") if attrs.key?("required")
      set_cutoff(item, attrs["cutoff_date"], key) if attrs.key?("cutoff_date")
    end

    def set_cutoff(item, value, key)
      on = bool!(value, key, "cutoff_date")
      raise Error.new(:invalid_value, key:, attr: "cutoff_date") if on && !DATE_TYPES.include?(item["data_type"])

      if on then item["cutoff_date"] ||= true
      else item.delete("cutoff_date")
      end
    end

    def edit_form(key, name, attrs)
      form = find_form(key, name)
      set_text(form, "name", attrs["name"], key:) if attrs.key?("name")
      set_text(form, "instructions", attrs["instructions"], key:, optional: true) if attrs.key?("instructions")
      return unless attrs.key?("groups")

      raise Error.new(:invalid_value, key:, attr: "groups") unless attrs["groups"].is_a?(Hash)

      attrs["groups"].each do |oid, g|
        group = form["item_groups"].find { _1["oid"] == oid.to_s } or raise Error.new(:unknown_group, key:, group: oid)
        raise Error.new(:invalid_value, key:, attr: "groups") unless g.is_a?(Hash) && g.keys.map(&:to_s) == [ "label" ]

        set_text(group, "label", g.transform_keys(&:to_s)["label"], key:, optional: true)
      end
    end

    def edit_event(key, name, attrs)
      event = (@spec["events"] || []).find { _1["oid"] == name } or raise Error.new(:unknown_element, key:)
      set_text(event, "name", attrs["name"], key:) if attrs.key?("name")
      set_form_order(event, attrs["forms"], key) if attrs.key?("forms")
    end

    # Visit のフォームは並べ替えるだけ（2026-12-18）。forms は今のフォームの OID を全部 1 回ずつ並べたもの。足りない・多い・重なるものは断る
    # （基準の改訂は検査済みで、Visit の中で同じフォームは重ならない）。並べ替えは表示の変更（EdcSpec::Diff の relabel「forms の順」。
    # データの移行はない）
    def set_form_order(event, order, key)
      raise Error.new(:invalid_value, key:, attr: "forms") unless order.is_a?(Array) && order.all?(String)

      refs = event["forms"] || []
      by_form = refs.index_by { ref_form(_1) }
      raise Error.new(:form_order_mismatch, key:) unless order.sort == by_form.keys.sort

      event["forms"] = order.map { by_form.fetch(_1) }
    end

    def ref_form(ref) = ref.is_a?(Hash) ? ref["form"] : ref

    def edit_codelist(key, name, attrs)
      codelist = (@spec["codelists"] || []).find { _1["oid"] == name } or raise Error.new(:unknown_element, key:)
      if attrs.key?("decodes")
        raise Error.new(:invalid_value, key:, attr: "decodes") unless attrs["decodes"].is_a?(Hash)

        attrs["decodes"].each do |code, text|
          item = codelist["items"].find { _1["code"].to_s == code.to_s } or raise Error.new(:unknown_code, key:, code:)
          set_text(item, "decode", text, key:)
        end
      end
      set_order(codelist, attrs["order"], key) if attrs.key?("order")
    end

    def edit_check(key, name, attrs)
      check = (@spec["edit_checks"] || []).find { _1["oid"] == name } or raise Error.new(:unknown_element, key:)
      check["active"] = bool!(attrs["active"], key, "active") if attrs.key?("active")
      set_text(check, "message", attrs["message"], key:) if attrs.key?("message")
    end

    def find_form(key, oid)
      (@spec["forms"] || []).find { _1["oid"] == oid } or raise Error.new(:unknown_element, key:)
    end

    # 選択肢は並べ替えるだけ（足す・消すは画面ではできず、YAML か Claude Code で行う。2026-12-13 のユーザーの選択）。
    # order は今の選択肢のコードを全部 1 回ずつ並べたもの。足りない・多い・重なるコードは断る
    def set_order(codelist, order, key)
      raise Error.new(:invalid_value, key:, attr: "order") unless order.is_a?(Array) && order.all? { _1.is_a?(String) || _1.is_a?(Integer) }

      by_code = codelist["items"].index_by { _1["code"].to_s }
      order = order.map(&:to_s)
      raise Error.new(:order_mismatch, key:) unless order.sort == by_code.keys.sort # コードリストのコードは重ならない（lint）ため、並べ替えだけが通る

      codelist["items"] = order.map { by_code.fetch(_1) }
    end

    # 多言語のテキスト。{ ja, en }（en が空なら文字列）。optional なら null・空で属性を消す
    def set_text(node, attr, value, key:, optional: false)
      if value.nil? || (value.is_a?(Hash) && value.values.all? { _1.to_s.strip.empty? })
        raise Error.new(:text_required, key:, attr:) unless optional

        return node.delete(attr)
      end
      raise Error.new(:invalid_value, key:, attr:) unless value.is_a?(Hash) && (value.keys.map(&:to_s) - %w[ja en]).empty?

      value = value.transform_keys(&:to_s)
      ja = value["ja"].to_s.strip
      en = value["en"].to_s.strip
      raise Error.new(:text_required, key:, attr:) if ja.empty?
      raise Error.new(:text_too_long, key:, attr:, max: MAX_TEXT) if [ ja, en ].any? { _1.length > MAX_TEXT }
      raise Error.new(:invalid_value, key:, attr:) unless [ value["ja"], value["en"] ].all? { _1.nil? || _1.is_a?(String) }

      node[attr] = en.empty? ? ja : { "ja" => ja, "en" => en }
    end

    def set_range(item, value, key)
      raise Error.new(:range_not_numeric, key:) unless NUMERIC_TYPES.include?(item["data_type"])
      return item.delete("range") if value.nil?
      raise Error.new(:invalid_value, key:, attr: "range") unless value.is_a?(Hash) && (value.keys.map(&:to_s) - %w[min max]).empty?

      range = value.transform_keys(&:to_s).compact
      raise Error.new(:invalid_value, key:, attr: "range") unless range.values.all? { _1.is_a?(Numeric) && _1.to_f.finite? }

      # 最小が最大より大きい範囲は、spec の検査（lint）が見ていないため、ここで断る
      raise Error.new(:range_order, key:) if range.key?("min") && range.key?("max") && range["min"] > range["max"]

      range.empty? ? item.delete("range") : item["range"] = range
    end

    def bool!(value, key, attr)
      raise Error.new(:invalid_value, key:, attr:) unless [ true, false ].include?(value)

      value
    end

    # ------------------------------------------------------------ 今の値
    def pair(value)
      case value
      when Hash then { ja: value["ja"].to_s, en: value["en"].to_s }
      when nil then nil
      else { ja: value.to_s, en: "" }
      end
    end

    def item_values
      (@spec["forms"] || []).each_with_object({}) do |f, h|
        f["item_groups"].each do |g|
          g["items"].each do |it|
            cutoff = it["cutoff_date"]
            h["#{f['oid']}.#{it['oid']}"] = { label: pair(it["label"]), help: pair(it["help"]), range: it["range"],
                                              required: it["required"] == true, numeric: NUMERIC_TYPES.include?(it["data_type"]),
                                              date: DATE_TYPES.include?(it["data_type"]), cutoff_date: !cutoff.nil?,
                                              cutoff_items: cutoff.is_a?(Hash) ? cutoff["items"] : nil }
          end
        end
      end
    end

    def form_values
      (@spec["forms"] || []).to_h do |f|
        [ f["oid"], { name: pair(f["name"]), instructions: pair(f["instructions"]),
                      groups: f["item_groups"].map { { oid: _1["oid"], label: pair(_1["label"]) } } } ]
      end
    end

    # Visit の名称と、その Visit のフォームの並び（名称は表示の言語。この Visit かフォームで使用終了なら印）
    def event_values
      forms = (@spec["forms"] || []).index_by { _1["oid"] }
      (@spec["events"] || []).to_h do |e|
        list = (e["forms"] || []).map do |ref|
          oid = ref_form(ref)
          { oid:, name: DataCapture::Presenter.text(forms.dig(oid, "name")).to_s,
            retired: (ref.is_a?(Hash) && ref.key?("retired")) || forms[oid]&.key?("retired") || false }
        end
        [ e["oid"], { name: pair(e["name"]), forms: list } ]
      end
    end

    def codelist_values
      (@spec["codelists"] || []).to_h do |c|
        [ c["oid"], { data_type: c["data_type"], items: c["items"].map { { code: _1["code"].to_s, decode: pair(_1["decode"]) } } } ]
      end
    end
  end
end
