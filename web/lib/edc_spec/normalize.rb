# frozen_string_literal: true

require_relative "util"

module EdcSpec
  # spec の正規化（DS-03 4.3）。検査（Lint）に通った spec を、比べられる形にする
  #
  #   spec_json = EdcSpec::Normalize.call(spec, schema)
  #
  # 1. スキーマの既定値（default）を補う。補うのは、書かれているオブジェクトの中の属性だけ（ないオブジェクトは作らない）。
  #    既定値はすべて properties の下にある（anyOf・if の下にはない）ため、properties・items・allOf・$ref だけをたどる。
  # 2. スキーマにない既定: 項目の origin はフォームの値を継承する（spec ガイド 5.3）。項目の ai_exposure は
  #    spec ガイド 6 章の既定（日付は relative_date、identifiable は mask、自由記載は redact、ほかは pass。
  #    mcp/tools/ai_view.py の exposure_of と同じ）
  # 3. JSON の値にする（キーは文字列）。並べ替え（JCS）はハッシュを計算するときに行う（Jcs）
  module Normalize
    DATE_TYPES = %w[date partial_date datetime].freeze

    module_function

    def call(spec, schema)
      data = Util.json_data(spec)
      fill(data, schema, schema)
      inherit(data)
      data
    end

    def fill(node, sub, root)
      return unless sub.is_a?(Hash)

      fill(node, resolve(sub["$ref"], root), root) if sub["$ref"]
      (sub["allOf"] || []).each { fill(node, _1, root) }
      if node.is_a?(Hash) && sub["properties"]
        sub["properties"].each do |name, psub|
          target = psub["$ref"] ? resolve(psub["$ref"], root).merge(psub.except("$ref")) : psub
          if node.key?(name)
            fill(node[name], target, root)
          elsif target.key?("default")
            node[name] = Marshal.load(Marshal.dump(target["default"]))
          end
        end
      end
      node.each { fill(_1, sub["items"], root) } if node.is_a?(Array) && sub["items"].is_a?(Hash)
    end

    def resolve(ref, root)
      raise ArgumentError, "スキーマの外の参照は扱えません: #{ref}" unless ref.start_with?("#/")

      ref.delete_prefix("#/").split("/").reduce(root) { |n, k| n.fetch(k.gsub("~1", "/").gsub("~0", "~")) }
    end

    def inherit(data)
      (data["forms"] || []).each do |f|
        f["item_groups"].each do |g|
          g["items"].each do |it|
            it["origin"] = f["origin"] if !it.key?("origin") && f.key?("origin")
            it["ai_exposure"] ||= default_exposure(it)
          end
        end
      end
    end

    def default_exposure(it)
      if DATE_TYPES.include?(it["data_type"]) then "relative_date"
      elsif it["identifiable"] then "mask"
      elsif it["data_type"] == "text" then "redact"
      else "pass"
      end
    end
  end
end
