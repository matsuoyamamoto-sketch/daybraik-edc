# frozen_string_literal: true

require "set"

module StudyBuild
  # レビューの差し戻し（DS-03 決定 13）で、要素を「前」の内容（前にレビューで承認した内容か、AI が変える前の内容。ReviewHistory）に
  # 戻した spec を作る。何も書かない計算。追加された要素は消し、変更された要素は前の内容にし、削除された要素は前にあった位置に戻す
  #
  #   result = StudyBuild::RevertSpec.new(spec_json, unreviewed: キーの集合, baseline: ->(keys) { { キー => [内容, その版の spec_json] } })
  #                                  .call("check:EC.VS.004")
  #   result.spec   # => 戻した spec（正規化した JSON の形）
  #   result.keys   # => 差し戻す要素のキー（指定した要素と、いっしょに戻る未レビューの項目）
  #
  # - フォームを戻すと、そのフォームで AI が足した未レビューの項目は消し、AI が消した未レビューの項目は前の内容で戻す（いっしょに差し戻す）。
  #   人が足した・承認済みの項目は残す（置き場所の項目グループがなくなるなら Error）
  # - 項目を戻すとき、フォームがなければ Error（先にフォームを戻す）。項目グループがなければ Error
  # - 戻した結果の検査（スキーマ・参照）は、呼ぶ側が plan（PlanSpec）で行う
  class RevertSpec
    Result = Data.define(:spec, :keys)

    class Error < StandardError
      attr_reader :code, :params

      def initialize(code, **params)
        @code = code
        @params = params
        super(code.to_s)
      end
    end

    # 一覧で持つ要素: spec のキー・識別の属性
    LISTS = { "codelist" => %w[codelists oid], "event" => %w[events oid], "check" => %w[edit_checks oid],
              "role" => %w[roles code] }.freeze

    def initialize(spec_json, unreviewed:, baseline:)
      @spec = JSON.parse(JSON.generate(spec_json))
      @unreviewed = unreviewed.to_set
      @baseline = baseline
    end

    def call(key)
      kind = EdcSpec::Elements.kind_of(key)
      name = key.split(":", 2)[1]
      content, base_spec = @baseline.call([ key ])[key]
      keys = [ key ]
      case kind
      when "study" then @spec["study"] = content if content
      when "randomization" then revert_randomization(content)
      when *LISTS.keys then revert_list(*LISTS[kind], name, content, base_spec)
      when "item" then revert_item(name, content, base_spec)
      when "form" then keys += revert_form(name, content, base_spec)
      else raise Error.new(:unsupported, key:)
      end
      Result.new(spec: @spec, keys: keys.uniq)
    end

    private

    # 割付の要素（DS-09 決定 22）: 中身に list があれば群ごとの形（randomizations）、なければ 1 つの形（randomization）
    def revert_randomization(content)
      @spec.delete("randomization")
      @spec.delete("randomizations")
      @spec[content.key?("list") ? "randomizations" : "randomization"] = content if content
    end

    def revert_list(list_key, id_key, id, content, base_spec)
      list = (@spec[list_key] ||= [])
      index = list.index { _1[id_key] == id }
      if content.nil?
        list.delete_at(index) if index
      elsif index
        list[index] = content
      else
        list.insert(position(list, base_spec[list_key] || [], id_key, id), content)
      end
    end

    def revert_item(name, content, base_spec)
      form_oid, item_oid = name.split(".", 2)
      form = find_form(@spec, form_oid)
      group, index = locate(form, item_oid)
      if content.nil?
        group["items"].delete_at(index) if group
        return
      end
      raise Error.new(:form_missing, form: form_oid) unless form

      target = form["item_groups"].find { _1["oid"] == content["item_group"] } or
        raise Error.new(:group_missing, form: form_oid, group: content["item_group"])
      item = content.except("item_group")
      if group.equal?(target)
        group["items"][index] = item
      else
        group["items"].delete_at(index) if group
        base_group = find_form(base_spec, form_oid)["item_groups"].find { _1["oid"] == content["item_group"] }
        target["items"].insert(position(target["items"], base_group["items"], "oid", item_oid), item)
      end
    end

    # フォームを前の内容にする。いっしょに差し戻す項目のキーを返す
    def revert_form(form_oid, content, base_spec)
      forms = (@spec["forms"] ||= [])
      index = forms.index { _1["oid"] == form_oid }
      current = index && forms[index]
      if content.nil?
        return [] unless current

        forms.delete_at(index)
        return item_keys(current).select { @unreviewed.include?(_1) }
      end

      cascade = []
      present = current ? current["item_groups"].flat_map { |g| g["items"].map { [ _1["oid"], [ _1, g["oid"] ] ] } }.to_h : {}
      restored = restored_items(form_oid, content, present, whole: current.nil?)
      groups = content["item_groups"].map do |g|
        items = g["items"].filter_map do |oid|
          next present.delete(oid).first if present.key?(oid)
          next unless restored.key?(oid)

          cascade << item_key(form_oid, oid) if @unreviewed.include?(item_key(form_oid, oid))
          restored[oid]
        end
        g.merge("items" => items)
      end
      # 前のフォームにない今の項目: 未レビュー（AI が足した）なら消していっしょに差し戻し、ほかは今の項目グループに残す
      present.each do |oid, (item, group_oid)|
        key = item_key(form_oid, oid)
        next cascade << key if @unreviewed.include?(key)

        group = groups.find { _1["oid"] == group_oid } or raise Error.new(:item_placement, form: form_oid, item: oid)
        group["items"] << item
      end
      form = content.except("item_groups").merge("item_groups" => groups)
      index ? forms[index] = form : forms.insert(position(forms, base_spec["forms"] || [], "oid", form_oid), form)
      cascade
    end

    # 前のフォームにあって今ない項目のうち、戻すもの: フォームごと消えていたとき（AI が消したフォーム）か、項目の削除が未レビューのとき。
    # 内容は項目の「前」の内容（なければ前のフォームの版の内容）
    def restored_items(form_oid, content, present, whole:)
      missing = content["item_groups"].flat_map { _1["items"] }.reject { present.key?(_1) }
      return {} if missing.empty?

      keys = missing.map { item_key(form_oid, _1) }
      wanted = whole ? keys : keys.select { @unreviewed.include?(_1) }
      found = @baseline.call(wanted)
      wanted.filter_map do |key|
        item, = found[key]
        item && [ key.split(".", 2)[1], item.except("item_group") ]
      end.to_h
    end

    # 前の並びで、直前（なければ直後）にあって今もある要素の隣。どれもなければ最後
    def position(list, base_list, id_key, id)
      ids = base_list.map { _1[id_key] || _1 }
      at = ids.index(id) or return list.size
      current = list.map { _1[id_key] }
      ids[0...at].reverse_each { |prev| (i = current.index(prev)) and return i + 1 }
      ids[(at + 1)..].each { |nxt| (i = current.index(nxt)) and return i }
      list.size
    end

    def find_form(spec, oid) = (spec["forms"] || []).find { _1["oid"] == oid }

    def locate(form, item_oid)
      return [ nil, nil ] unless form

      form["item_groups"].each do |g|
        i = g["items"].index { _1["oid"] == item_oid }
        return [ g, i ] if i
      end
      [ nil, nil ]
    end

    def item_keys(form) = form["item_groups"].flat_map { |g| g["items"].map { item_key(form["oid"], _1["oid"]) } }
    def item_key(form_oid, item_oid) = "item:#{form_oid}.#{item_oid}"
  end
end
