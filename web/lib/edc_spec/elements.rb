# frozen_string_literal: true

require "digest"
require_relative "jcs"

module EdcSpec
  # 要素とハッシュ（DS-03 5 章）。正規化した spec（Normalize）を、差分・レビュー・移行の単位に分ける
  #
  #   EdcSpec::Elements.split(spec_json)   # => [Element, ...]（study → codelist → event → form → item → check → randomization → role）
  #
  # - form は、フォームの属性と項目グループの属性、項目の並び（OID の列）。項目の中身は含まない
  # - item は、項目の属性すべてと、属する項目グループの OID（item_group）
  # - ハッシュは要素の内容の JCS の SHA-256。origin・source も含む（出典・申告の変更もレビューの対象）
  # - 前の改訂にあって今の spec にない要素は「削除の印」（removed: true、ハッシュは SHA-256("removed:" + キー)）
  module Elements
    Element = Data.define(:key, :kind, :path, :content, :sha256, :removed, :declared_origin) do
      def sha256_hex = sha256.unpack1("H*")
    end

    ORIGIN_KINDS = %w[form item check].freeze
    # DB の検査制約 se_key と同じ形（キーの長さ。OID は spec のスキーマが形を決める）
    KEY_FORMAT = /\A(study|randomization|(codelist|event|form|check|role):[A-Za-z0-9_.-]{1,40}|item:[A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})\z/

    module_function

    def split(spec)
      out = []
      out << build("study", "study", "study", spec["study"])
      (spec["codelists"] || []).each { out << build("codelist", "codelist:#{_1['oid']}", "codelists/#{_1['oid']}", _1) }
      (spec["events"] || []).each { out << build("event", "event:#{_1['oid']}", "events/#{_1['oid']}", _1) }
      (spec["forms"] || []).each do |f|
        out << build("form", "form:#{f['oid']}", "forms/#{f['oid']}", form_content(f))
      end
      (spec["forms"] || []).each do |f|
        f["item_groups"].each do |g|
          g["items"].each do |it|
            out << build("item", "item:#{f['oid']}.#{it['oid']}", "forms/#{f['oid']}/items/#{it['oid']}", it.merge("item_group" => g["oid"]))
          end
        end
      end
      (spec["edit_checks"] || []).each { out << build("check", "check:#{_1['oid']}", "edit_checks/#{_1['oid']}", _1) }
      # 割付の要素は 1 つ（割付が 1 つの形でも群ごとの形でも。中身はその属性の値。DS-09 決定 22）
      if spec["randomization"]
        out << build("randomization", "randomization", "randomization", spec["randomization"])
      elsif spec["randomizations"]
        out << build("randomization", "randomization", "randomizations", spec["randomizations"])
      end
      (spec["roles"] || []).each { out << build("role", "role:#{_1['code']}", "roles/#{_1['code']}", _1) }
      out
    end

    def form_content(f)
      groups = f["item_groups"].map { |g| g.merge("items" => g["items"].map { _1["oid"] }) }
      f.merge("item_groups" => groups)
    end

    def build(kind, key, path, content)
      origin = ORIGIN_KINDS.include?(kind) ? content["origin"] : nil
      Element.new(key:, kind:, path:, content:, sha256: Jcs.sha256(content), removed: false, declared_origin: origin)
    end

    # 削除の印
    def removed(key, kind, path)
      Element.new(key:, kind:, path:, content: nil, sha256: Digest::SHA256.digest("removed:#{key}"), removed: true, declared_origin: nil)
    end

    def kind_of(key) = key.split(":", 2).first
  end
end
