# frozen_string_literal: true

# YAML の読み込み（Python 版 specio.load_spec と同じく、日付・時刻を文字列のまま扱う）
require "yaml"
require "date"

module YamlData
  module_function

  def load_file(path)
    plain(YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [Date, Time], aliases: false))
  end

  # Date・Time を元の表記の文字列に戻す（2026-11-01 を date 型にしない）
  def plain(v)
    case v
    when Hash then v.to_h { |k, x| [k.to_s, plain(x)] }
    when Array then v.map { plain(_1) }
    when Date then v.iso8601
    when Time then v.strftime("%Y-%m-%d %H:%M:%S")
    else v
    end
  end
end
