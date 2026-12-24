# frozen_string_literal: true

require "bigdecimal"

module DataCapture
  # 値の正規化と検証（DS-05 5.1、基本設計書 2.2）。フォームの定義の版の項目で行う。DB は値の形の最低限だけを検査する。
  #
  #   value, error = DataCapture::Normalize.call(item, defn, raw, stored: "N")
  #   # => [Value(value:, num:, lo:, hi:), nil] / [nil, nil]（空欄） / [nil, "エラーの文言"]
  #
  # - 数字・日付・時刻は全角を半角にする（NFKC）。日付の区切りは / も受け付ける。
  # - integer / float は入力どおりの桁を保つ（float の小数点以下の 0 も保つ。整数部の先頭の 0 は除く）。
  #   significant_digits は小数点以下の桁数の上限、range はハードレンジ（範囲外は保存できない）。
  # - partial_date は 2027-03-15 / 2027-03（日が不明なら UN と入力できる: 2027-03-UN → 2027-03）。spec の allow_unknown: month_day の
  #   項目だけ、月も不明にできる（2027 / 2027-UN-UN → 2027。2026-12-13 のユーザーの選択で、省略時は日だけ）。lo / hi は取りうる範囲。
  # - datetime は施設の現地時刻 2027-03-15T09:30（時刻帯は持たない）。lo = hi = 日付の部分。
  # - single_choice はコード。multi_choice はコードを定義の順に , でつなぐ。使用終了のコードは、保存済みの値のままなら受け付ける。
  module Normalize
    Value = Data.define(:value, :num, :lo, :hi)

    MAX_TEXT = 4000
    MAX_DIGITS = 30
    UNKNOWN = "UN"

    module_function

    def call(item, defn, raw, stored: nil)
      return [ nil, nil ] if blank?(raw)

      case item.data_type
      when "text" then text(item, raw)
      when "integer" then integer(item, raw)
      when "float" then float(item, raw)
      when "date" then date(raw)
      when "partial_date" then partial_date(item, raw)
      when "datetime" then datetime(raw)
      when "time" then time(raw)
      when "single_choice" then single_choice(item, defn, raw, stored)
      when "multi_choice" then multi_choice(item, defn, raw, stored)
      else [ nil, error(:unknown_type, type: item.data_type) ]
      end
    end

    def blank?(raw) = raw.is_a?(Array) ? raw.all? { _1.to_s.strip.empty? } : raw.to_s.strip.empty?

    def error(key, **vars) = I18n.t("data_capture.errors.#{key}", **vars)

    def half(raw) = raw.to_s.unicode_normalize(:nfkc).strip

    def text(item, raw)
      s = raw.to_s.gsub("\r\n", "\n").strip
      limit = [ item.spec["length"] || MAX_TEXT, MAX_TEXT ].min
      return [ nil, error(:too_long, max: limit) ] if s.length > limit
      return [ nil, error(:control_chars) ] if s.match?(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/)

      [ Value.new(value: s, num: nil, lo: nil, hi: nil), nil ]
    end

    def integer(item, raw)
      s = half(raw)
      return [ nil, error(:not_integer) ] unless s.match?(/\A[+-]?\d+\z/)
      return [ nil, error(:too_many_digits) ] if s.delete("+-").length > MAX_DIGITS

      n = Integer(s, 10)
      in_range(item, BigDecimal(n)) || [ Value.new(value: n.to_s, num: BigDecimal(n), lo: nil, hi: nil), nil ]
    end

    def float(item, raw)
      s = half(raw)
      m = s.match(/\A([+-]?)(\d+)(?:\.(\d+))?\z/) or return [ nil, error(:not_number) ]
      sign, int, frac = m.captures
      return [ nil, error(:too_many_digits) ] if int.length + frac.to_s.length > MAX_DIGITS

      digits = item.spec["significant_digits"]
      return [ nil, error(:too_many_decimals, digits:) ] if digits && frac.to_s.length > digits

      int = int.sub(/\A0+(?=\d)/, "")
      sign = "" if sign == "+" || "#{int}#{frac}".delete("0").empty?
      value = "#{sign}#{int}#{frac ? ".#{frac}" : ''}"
      num = BigDecimal(value)
      in_range(item, num) || [ Value.new(value:, num:, lo: nil, hi: nil), nil ]
    end

    # 範囲外なら [nil, エラー]、範囲内なら nil
    def in_range(item, num)
      range = item.spec["range"] or return nil
      min = range["min"] && BigDecimal(range["min"].to_s)
      max = range["max"] && BigDecimal(range["max"].to_s)
      return nil if (min.nil? || num >= min) && (max.nil? || num <= max)

      [ nil, error(:out_of_range, min: range["min"] || "", max: range["max"] || "") ]
    end

    def ymd(y, m, d)
      Date.new(Integer(y, 10), Integer(m, 10), Integer(d, 10))
    rescue Date::Error, ArgumentError
      nil
    end

    def date(raw)
      m = half(raw).tr("/", "-").match(/\A(\d{4})-(\d{1,2})-(\d{1,2})\z/) or return [ nil, error(:not_date) ]
      d = ymd(*m.captures) or return [ nil, error(:not_date) ]
      [ Value.new(value: d.iso8601, num: nil, lo: d, hi: d), nil ]
    end

    def partial_date(item, raw)
      month_day = item.spec["allow_unknown"] == "month_day"
      bad = error(month_day ? :not_partial_date : :not_partial_date_day)
      parts = half(raw).tr("/", "-").upcase.split("-", -1)
      return [ nil, bad ] unless parts.size.between?(1, 3) && parts[0].match?(/\A\d{4}\z/)

      # 不明（UN）は後ろだけ: 2027-03-UN、2027-UN-UN、2027-UN。2027-UN-15 は不可
      known = parts.take_while { _1 != UNKNOWN }
      return [ nil, bad ] unless parts.drop(known.size).all?(UNKNOWN)
      return [ nil, bad ] unless known.drop(1).all? { _1.match?(/\A\d{1,2}\z/) }

      y = Integer(known[0], 10)
      case known.size
      when 1
        return [ nil, error(:partial_month_required) ] unless month_day

        lo = Date.new(y, 1, 1)
        [ Value.new(value: format("%04d", y), num: nil, lo:, hi: Date.new(y, 12, 31)), nil ]
      when 2
        mon = Integer(known[1], 10)
        return [ nil, bad ] unless mon.between?(1, 12)

        lo = Date.new(y, mon, 1)
        [ Value.new(value: format("%04d-%02d", y, mon), num: nil, lo:, hi: lo.next_month - 1), nil ]
      else
        d = ymd(*known) or return [ nil, bad ]
        [ Value.new(value: d.iso8601, num: nil, lo: d, hi: d), nil ]
      end
    end

    def datetime(raw)
      m = half(raw).tr("/", "-").match(/\A(\d{4})-(\d{1,2})-(\d{1,2})[T ](\d{1,2}):(\d{2})\z/) or return [ nil, error(:not_datetime) ]
      d = ymd(*m.captures[0, 3]) or return [ nil, error(:not_datetime) ]
      hh, mm = m.captures[3, 2].map { Integer(_1, 10) }
      return [ nil, error(:not_datetime) ] unless hh.between?(0, 23) && mm.between?(0, 59)

      [ Value.new(value: format("%sT%02d:%02d", d.iso8601, hh, mm), num: nil, lo: d, hi: d), nil ]
    end

    def time(raw)
      m = half(raw).match(/\A(\d{1,2}):(\d{2})\z/) or return [ nil, error(:not_time) ]
      hh, mm = m.captures.map { Integer(_1, 10) }
      return [ nil, error(:not_time) ] unless hh.between?(0, 23) && mm.between?(0, 59)

      [ Value.new(value: format("%02d:%02d", hh, mm), num: nil, lo: nil, hi: nil), nil ]
    end

    def single_choice(item, defn, raw, stored)
      code = raw.to_s.strip
      choice = defn.codes(item.codelist).find { _1["code"] == code } or return [ nil, error(:not_choice) ]
      return [ nil, error(:retired_choice) ] if choice["retired"] && code != stored

      [ Value.new(value: code, num: nil, lo: nil, hi: nil), nil ]
    end

    def multi_choice(item, defn, raw, stored)
      picked = (raw.is_a?(Array) ? raw : raw.to_s.split(",")).map { _1.to_s.strip }.reject(&:empty?).uniq
      codes = defn.codes(item.codelist)
      kept = stored.to_s.split(",")
      picked.each do |code|
        choice = codes.find { _1["code"] == code } or return [ nil, error(:not_choice) ]
        return [ nil, error(:retired_choice) ] if choice["retired"] && !kept.include?(code)
      end
      return [ nil, error(:not_choice) ] if picked.any? { _1.include?(",") }

      ordered = codes.map { _1["code"] } & picked
      [ Value.new(value: ordered.join(","), num: nil, lo: nil, hi: nil), nil ]
    end
  end
end
