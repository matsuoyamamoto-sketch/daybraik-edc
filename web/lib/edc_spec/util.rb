# frozen_string_literal: true

require "json"
require_relative "ecdsl"

module EdcSpec
  # spec を読むための共通の部品（Python の spec/tools/specio.py と同じ）
  module Util
    module_function

    # イベントの forms[] を [フォーム OID, この Visit での使用終了 or nil] の組の一覧にする（DS-03 6.2）
    def event_form_refs(e)
      (e["forms"] || []).map { |x| x.is_a?(Hash) ? [ x["form"], x["retired"] ] : [ x, nil ] }
    end

    def event_form_oids(e) = event_form_refs(e).map(&:first)

    # OID で引ける辞書（items は "FORM.ITEM" → [フォーム, 項目グループ, 項目]）
    def index(spec)
      forms = (spec["forms"] || []).to_h { [ _1["oid"], _1 ] }
      items = {}
      (spec["forms"] || []).each do |f|
        f["item_groups"].each { |g| g["items"].each { |it| items["#{f['oid']}.#{it['oid']}"] = [ f, g, it ] } }
      end
      { forms:, items:, events: (spec["events"] || []).to_h { [ _1["oid"], _1 ] },
        codelists: (spec["codelists"] || []).to_h { [ _1["oid"], _1 ] } }
    end

    # 出力のデータセット（DS-12 6.1）: [名前, フォーム OID, [項目グループ OID…]] の一覧。繰り返さない項目グループはまとめて
    # フォーム OID、繰り返す項目グループは 1 つずつ（フォーム OID の先頭 6 文字 + R + 順番。繰り返すグループだけが 1 つならフォーム OID）。
    # spec_lint の名前の検査と、aCRF のデータセットの注釈（StudyBuild::CrfSample）が使う
    def export_datasets(spec)
      out = []
      (spec["forms"] || []).each do |f|
        flat = f["item_groups"].reject { t?(_1["repeating"]) }
        rep = f["item_groups"].select { t?(_1["repeating"]) }
        out << [ f["oid"], f["oid"], flat.map { _1["oid"] } ] if flat.any?
        rep.each.with_index(1) do |g, n|
          out << [ flat.empty? && rep.size == 1 ? f["oid"] : "#{f['oid'][0, 6]}R#{n}", f["oid"], [ g["oid"] ] ]
        end
      end
      out
    end

    # Python の真偽（None・False・0・空の文字列・空のリスト・空の辞書が偽）
    def t?(v)
      !(v.nil? || v == false || v == 0 || v == "" || v == [] || v == {}) # rubocop:disable Style/NumericPredicate
    end

    # JSON の値にする（キーは文字列。Python の json と同じく、数・真偽のキーは文字列になる）
    def json_data(v)
      case v
      when Hash then v.to_h { |k, x| [ key_string(k), json_data(x) ] }
      when Array then v.map { json_data(_1) }
      else v
      end
    end

    def key_string(k)
      case k
      when String then k
      when nil then "null"
      when true then "true"
      when false then "false"
      else Ecdsl.py_str(k)
      end
    end
  end
end
