# frozen_string_literal: true

# AI に返す値の変換（URS-MCP-007 / URS-AI-002）の Ruby 版。
# 参照実装は mcp/tools/ai_view.py。mcp/tests/ai_view_cases.yaml の全ケースで同じ結果を返すこと（基本設計 8 章）。
#
# Python の正規表現は \d・\w・\s・\b が Unicode 対応（全角数字・全角空白・漢字も含む）。Ruby は既定で ASCII だけのため、
# 全パターンに (?u) を付けて Python と同じ意味にする。
require "date"

module AiView
  module_function

  DATE_TYPES = %w[date partial_date datetime].freeze
  UNKNOWN_TOKENS = %w[UNK UN UNKN UN-UN-UN UNK-UN-UN].freeze

  # 自由記載（ai_exposure: pass）から伏せる表現。上から順に置換する
  SCRUB_RULES = [
    ["[メール]", /(?u)[\w.+-]+@[\w-]+(\.[\w-]+)+/],
    ["[電話]", /(?u)(?<![\d-])0\d{1,4}-\d{1,4}-\d{3,4}(?![\d-])/],      # 日付より先に置換する
    ["[日付]", /(?u)(令和|平成|昭和|R|H|S)\s?\d{1,2}\s?[年.\/-]\s?\d{1,2}\s?[月.\/-]\s?\d{1,2}\s?日?/],
    ["[日付]", /(?u)(?<![\d-])\d{4}\s?[年.\/-]\s?\d{1,2}\s?[月.\/-]\s?\d{1,2}\s?日?/],
    ["[日付]", /(?u)(?<![\d-])\d{4}\s?[年.\/-]\s?\d{1,2}\s?月?(?![\d-])/],
    ["[日付]", /(?u)(?<![\d\/])\d{1,2}\s?月\s?\d{1,2}\s?日/],
    ["[日付]", /(?u)(?<![\d\/.-])\d{1,2}\/\d{1,2}(?![\d\/])/],
    ["[番号]", /(?u)(?<!\d)\d{6,}(?!\d)/]
  ].freeze

  def scrub(text)
    SCRUB_RULES.reduce(text) { |t, (repl, pat)| t.gsub(pat, repl) }
  end

  # ---------------------------------------------------------- クエリ下書きの文面の検査
  DAY_PATTERNS = [
    /(?ui)\bday\s?-?\d+\b/,
    /(?u)第\s?-?\d+\s?日/,
    /(?u)(?<![A-Za-z0-9])D-?\d{1,4}(?![\d.])/
  ].freeze
  BLINDED_WORDS = %w[プラセボ placebo 実薬 割付群 割付け群 割り付け群 投与群 対照群].freeze

  def check_query_text(text, blinded, arm_terms = nil)
    issues = []
    issues << "real_date_in_text" if scrub(text).scan("[日付]").size > text.scan("[日付]").size
    issues << "day_in_text" if DAY_PATTERNS.any? { |p| p.match?(text) }
    if blinded
      words = BLINDED_WORDS + (arm_terms || []).select { |t| t.length >= 3 }
      low = text.downcase
      issues << "blinded_term" if words.any? { |w| low.include?(w.downcase) }
    end
    issues
  end

  # ---------------------------------------------------------- 起点
  def default_reference(has_randomization)
    has_randomization ? "SYS.RANDDT" : "SYS.ENRLDT"
  end

  # values には SYS.* と起点に使う FORM.ITEM の値（YYYY-MM-DD）を入れる。戻り値: [Date | nil, "reference" | "fallback" | "none"]
  def resolve_anchor(study_ai, has_randomization, values)
    ref = study_ai["reference_date"] || default_reference(has_randomization)
    fb = study_ai["reference_fallback"]
    [[ref, "reference"], [fb, "fallback"]].each do |key, basis|
      v = key && values[key]
      return [Date.iso8601(v), basis] if v && v != ""
    end
    [nil, "none"]
  end

  # ---------------------------------------------------------- 相対日
  # Day 1 = 起点。Day 0 はない（起点の前日は Day -1）。SDTM の --DY と同じ
  def study_day(d, anchor)
    delta = (d - anchor).to_i
    delta >= 0 ? delta + 1 : delta
  end

  def digits?(s) = s.match?(/\A\p{Nd}+\z/)

  def relative(value, anchor, data_type)
    v = value.strip
    return { "unknown" => true } if UNKNOWN_TOKENS.include?(v.upcase)
    return { "masked" => true, "reason" => "no_anchor" } if anchor.nil?

    time = nil
    v, time = v.split("T", 2).then { |d, t| [d, t[0, 5]] } if v.include?("T")
    parts = v.split("-", -1)
    if parts.size == 3 && parts.all? { digits?(_1) }
      out = { "dy" => study_day(Date.iso8601(v), anchor) }
      out["time"] = time if time && data_type == "datetime" && time.match?(/\A[0-2]\d:[0-5]\d\z/)
      return out
    end
    if parts.size == 2 && parts.all? { digits?(_1) }        # YYYY-MM
      y, m = parts.map(&:to_i)
      return { "dy_min" => study_day(Date.new(y, m, 1), anchor), "dy_max" => study_day(Date.new(y, m, -1), anchor),
               "precision" => "month" }
    end
    if parts.size == 1 && digits?(parts[0]) && parts[0].length == 4  # YYYY
      y = parts[0].to_i
      return { "dy_min" => study_day(Date.new(y, 1, 1), anchor), "dy_max" => study_day(Date.new(y, 12, 31), anchor),
               "precision" => "year" }
    end
    raise ArgumentError, "日付として解釈できません: #{value.inspect}"
  end

  # ---------------------------------------------------------- 値の変換
  # ai_exposure の実効値。日付項目は pass を指定されても相対日にする（多重防御）
  def exposure_of(item)
    exp = item["ai_exposure"]
    dtp = item["data_type"]
    return "relative_date" if DATE_TYPES.include?(dtp) && [nil, "pass"].include?(exp)
    return exp if exp && exp != ""
    return "mask" if item["identifiable"]
    return "redact" if dtp == "text"

    "pass"
  end

  def decode(code, codelist, lang)
    codelist["items"].each do |c|
      next unless c["code"].to_s == code.to_s

      d = c["decode"]
      text = d.is_a?(Hash) ? (blank_py?(d[lang]) ? d["ja"] : d[lang]) : d
      return { "code" => c["code"], "decode" => text }
    end
    { "code" => code, "decode" => "（コードリストにない値）" }
  end

  # Python の「偽」（None・空文字・空配列・0・False）
  def blank_py?(v) = v.nil? || v == false || v == 0 || (v.respond_to?(:empty?) && v.empty?)

  # state は item_data.state（value / not_done。DS-05 6.2）
  def to_ai(value, item, codelists, anchor, lang = "ja", state = "value")
    exp = exposure_of(item)
    return { "masked" => true, "reason" => item["identifiable"] ? "identifiable" : "ai_exposure" } if exp == "mask"
    return { "not_done" => true } if state == "not_done"
    return { "redacted" => true, "present" => !(value.nil? || value == "" || value == []) } if exp == "redact"
    return nil if value.nil? || value == ""
    return relative(value.to_s, anchor, item["data_type"]) if exp == "relative_date"

    case item["data_type"]
    when "single_choice" then decode(value, codelists[item["codelist"]], lang)
    when "multi_choice" then value.map { decode(_1, codelists[item["codelist"]], lang) }
    when "text" then scrub(value.to_s)
    else value
    end
  end
end
