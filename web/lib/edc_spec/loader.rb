# frozen_string_literal: true

require "psych"
require_relative "spec_yaml"

module EdcSpec
  # spec YAML の安全な読み込み（DS-03 4.2）
  #
  #   spec, errors = EdcSpec::Loader.load(text)   # errors は lint と同じ形 [{ "level" => "error", "where", "msg" }]
  #
  # - 大きさ 2 MB まで、UTF-8 だけ
  # - 別名（& / *）は使えない（展開による爆発を防ぐ）。キーの重複はエラー（Psych は後勝ちにするため、ここで見つける）
  # - 任意のクラスを作らない（SpecYaml。Psych の safe_load と同じ制限。型の印は基本の型だけ）。日付・時刻は書いたとおりの文字列
  module Loader
    MAX_BYTES = 2 * 1024 * 1024

    module_function

    def load(text)
      errors = []
      text = text.to_s
      if text.bytesize > MAX_BYTES
        return [ nil, [ error("YAML", "spec が #{MAX_BYTES / 1024 / 1024} MB を超えています（#{text.bytesize} バイト）") ] ]
      end

      text = text.dup.force_encoding(Encoding::UTF_8)
      return [ nil, [ error("YAML", "文字コードが UTF-8 ではありません") ] ] unless text.valid_encoding?
      return [ nil, [ error("YAML", "NUL 文字（U+0000）は使えません") ] ] if text.include?("\u0000")

      doc = begin
        Psych.parse(text)
      rescue Psych::SyntaxError => e
        return [ nil, [ error("YAML #{e.line} 行 #{e.column} 桁", "YAML の文法エラー: #{e.problem}。" \
                                                           "1 行形式（{ja: ..., en: ...}）の値に「, 」や「: 」があると区切りとして読まれます。値を引用符で囲んでください") ] ]
      end
      return [ nil, [ error("YAML", "spec が空です") ] ] unless doc # 空の文書は nil か false

      check_nodes(doc, errors)
      return [ nil, errors ] if errors.any?

      spec = begin
        SpecYaml.load(text)
      rescue Psych::Exception => e
        return [ nil, [ error("YAML", "YAML を値にできません: #{e.message}") ] ]
      end
      return [ nil, [ error("YAML", "spec の最上位は「キー: 値」の形にしてください") ] ] unless spec.is_a?(Hash)

      [ spec, [] ]
    end

    # 明示できる型の印（タグ）は YAML の基本の型だけ（!ruby/object・!!binary・!!set などは使わない）
    ALLOWED_TAGS = %w[str int float bool null seq map].map { "tag:yaml.org,2002:#{_1}" }.freeze

    def check_nodes(doc, errors)
      doc.each do |n|
        where = position(n)
        if n.is_a?(Psych::Nodes::Alias)
          errors << error(where, "別名（*#{n.anchor}）は使えません。値を書き並べてください")
        elsif n.respond_to?(:anchor) && n.anchor
          errors << error(where, "アンカー（&#{n.anchor}）は使えません。値を書き並べてください")
        end
        if n.respond_to?(:tag) && n.tag && !ALLOWED_TAGS.include?(n.tag)
          errors << error(where, "型の印（#{n.tag}）は使えません")
        end
        next unless n.is_a?(Psych::Nodes::Mapping)

        keys = n.children.each_slice(2).map(&:first)
        keys.select { _1.is_a?(Psych::Nodes::Scalar) }.group_by(&:value).each do |k, nodes|
          next if nodes.size < 2

          dup = nodes[1]
          errors << error(position(dup), "キー #{k} が重複しています（#{nodes.size} 回）")
        end
      end
    end

    def error(where, msg) = { "level" => "error", "where" => where, "msg" => msg }

    # Psych の位置は 0 始まり（文書の節点は位置を持たないことがある）
    def position(node)
      return "YAML" if node.start_line.nil?

      "YAML #{node.start_line + 1} 行 #{node.start_column.to_i + 1} 桁"
    end
  end
end
