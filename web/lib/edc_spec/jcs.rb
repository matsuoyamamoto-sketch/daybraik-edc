# frozen_string_literal: true

require "digest"

module EdcSpec
  # JSON の正規形（RFC 8785 JCS）。キーを UTF-16 の符号単位の順に並べ、空白を入れず、数は ECMAScript の表記にする。
  # 配列の順序は保つ（項目の並び順・選択肢の順は意味を持つ。DS-03 4.3）
  module Jcs
    module_function

    def dump(v)
      case v
      when Hash
        pairs = v.map { |k, x| [ k.to_s, x ] }.sort_by { |k, _| k.encode("UTF-16BE").bytes }
        "{#{pairs.map { |k, x| "#{string(k)}:#{dump(x)}" }.join(',')}}"
      when Array then "[#{v.map { dump(_1) }.join(',')}]"
      when String then string(v)
      when Integer then v.to_s
      when Float then number(v)
      when true then "true"
      when false then "false"
      when nil then "null"
      else raise ArgumentError, "JSON にできない値です: #{v.class}"
      end
    end

    def sha256(v) = Digest::SHA256.digest(dump(v))
    def sha256_hex(v) = Digest::SHA256.hexdigest(dump(v))

    ESCAPES = { '"' => '\\"', "\\" => "\\\\", "\b" => "\\b", "\f" => "\\f", "\n" => "\\n", "\r" => "\\r", "\t" => "\\t" }.freeze

    def string(s)
      body = s.encode(Encoding::UTF_8).gsub(/["\\\x00-\x1f]/) { ESCAPES[_1] || format("\\u%04x", _1.ord) }
      "\"#{body}\""
    end

    # ECMAScript の Number.prototype.toString と同じ表記（RFC 8785 3.2.2.3）
    def number(f)
      raise ArgumentError, "NaN・無限大は JSON にできません" unless f.finite?
      return "0" if f.zero?
      return "-#{number(-f)}" if f.negative?

      digits, n = decimal(f) # f = 0.digits × 10^n
      k = digits.length
      if k <= n && n <= 21 then digits + ("0" * (n - k))
      elsif n.positive? && n <= 21 then "#{digits[0, n]}.#{digits[n..]}"
      elsif n > -6 && n <= 0 then "0.#{'0' * -n}#{digits}"
      else
        e = n - 1
        mant = k == 1 ? digits : "#{digits[0]}.#{digits[1..]}"
        "#{mant}e#{e.negative? ? '-' : '+'}#{e.abs}"
      end
    end

    # 最短の往復できる 10 進の桁と小数点の位置（Ruby の Float#to_s は最短の桁を出す）
    def decimal(f)
      mant, exp = f.to_s.split("e")
      int, frac = mant.split(".")
      all = int + frac.to_s
      lead = all[/\A0*/].length
      digits = all[lead..].sub(/0+\z/, "")
      [ digits, int.length - lead + exp.to_i ]
    end
  end
end
