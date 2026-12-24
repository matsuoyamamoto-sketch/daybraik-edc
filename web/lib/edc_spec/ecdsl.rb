# frozen_string_literal: true

# EC-DSL の評価エンジン（Ruby 版の試作 v0.1。Rails の lib/ecdsl/ の元）
#
# Python の参照実装 spec/tools/ecdsl.py（v0.2）と同じ文法・関数・三値論理・部分日付の比較・値の型の規則
# （spec ガイド 8 章、基本設計 5.2）。一致は次の 2 つで確かめる（基本設計 5.3）。
#   ruby spec/ruby/test_ecdsl.rb          … 共通のテストケースと、spec の edit_checks[].tests
#   python spec/tests/test_ecdsl_diff.py  … 式とデータをランダムに作り、Python 版と結果を突き合わせる
#
# 構文木は配列で表す: [:lit, 値] [:ref, "VS.WEIGHT"] [:call, 名前, [引数...]] [:list, [要素...]]
# [:where, 参照, 条件] [:not, x] [:and, a, b] [:or, a, b] [:cmp, 演算子, a, b] [:arith, 演算子, a, b] [:neg, x]
# 値: nil（不明・空欄）、Integer、Float、String、true / false、Array（全行の値）。外部の gem は使わない。
require "date"
require "strscan"

module Ecdsl
  class DslError < StandardError; end

  TOKEN_RE = /
      (?<ws>[\x20\t\n\r\f\v]+)
    | (?<num>[0-9]+(?:\.[0-9]+)?)
    | (?<str>'(?:[^'\\]|\\.)*')
    | (?<ref>[A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31}(?:@[A-Z][A-Z0-9_]{0,19})?)
    | (?<op>==|!=|<=|>=|<|>|\+|-|\*|\/|\(|\)|\[|\]|,)
    | (?<ident>[a-z_][a-z0-9_]*)
  /x
  TOKEN_KINDS = %w[ws num str ref op ident].freeze

  KEYWORDS = %w[and or not in where null true false].freeze
  FUNCTIONS = {
    "is_blank" => 1, "is_present" => 1, "abs" => 1, "round" => 2, "pow" => 2,
    "days_between" => 2, "age" => 2, "count" => 1, "sum" => 1,
    "study_day" => 2, "in_window" => 1, "max_freq" => 1, "is_unique" => 1, "this" => 1
  }.freeze

  SYSTEM_VALUES = {
    "SYS.RANDDT" => "割付日（割付モジュールが記録。Day 1）",
    "SYS.ENRLDT" => "登録日（症例登録時に EDC が記録）",
    # 2 段目からの割付日（同じ症例の再割付。DS-09 決定 23）。その段の割付のある試験でだけ使える
    **(2..5).to_h { [ "SYS.RANDDT#{_1}", "#{_1} 段目の割付日（再割付。割付モジュールが記録）" ] }
  }.freeze

  # 評価の文脈（data の予約キー）
  CTX_EVENT = "_event"
  CTX_REPEAT = "_repeat"
  CTX_WINDOWS = "_windows"
  CTX_GROUPS = "_groups"
  CTX_ROW = "_row"
  CTX_TARGET_GROUP = "_target_group"
  CTX_OUTER = "_outer"

  Tok = Struct.new(:kind, :val, :pos)

  module_function

  # ------------------------------------------------------------ 字句解析
  def tokenize(src)
    out = []
    ss = StringScanner.new(src)
    until ss.eos?
      pos = ss.charpos
      raise DslError, "不正な文字 '#{src[pos]}'（位置 #{pos}）" unless ss.scan(TOKEN_RE)

      kind = TOKEN_KINDS.find { |k| ss[k] }
      next if kind == "ws"

      val = ss[kind]
      kind = "kw" if kind == "ident" && KEYWORDS.include?(val)
      out << Tok.new(kind, val, pos)
    end
    out << Tok.new("eof", "", src.length)
  end

  # ------------------------------------------------------------ 構文解析（Python 版の Parser と同じ形・同じ文言）
  class Parser
    attr_reader :refs

    def initialize(src)
      @src = src
      @toks = Ecdsl.tokenize(src)
      @i = 0
      @refs = []
    end

    def peek = @toks[@i]

    def take(kind = nil, val = nil)
      t = peek
      if (kind && t.kind != kind) || (val && t.val != val)
        want = val || kind
        raise DslError, "'#{want}' が必要です（位置 #{t.pos}、実際: '#{t.val.empty? ? 'EOF' : t.val}'）"
      end
      @i += 1
      t
    end

    def accept(kind, val = nil)
      t = peek
      if t.kind == kind && (val.nil? || t.val == val)
        @i += 1
        return t
      end
      nil
    end

    def parse
      node = or_expr
      if peek.val == "where"
        raise DslError, "where は関数の引数か括弧の中でだけ使えます（例: count(AE.AETERM where AE.AETOXGR >= 3)）（位置 #{peek.pos}）"
      end

      take("eof")
      node
    end

    def or_expr
      n = and_expr
      n = [:or, n, and_expr] while accept("kw", "or")
      n
    end

    def and_expr
      n = not_expr
      n = [:and, n, not_expr] while accept("kw", "and")
      n
    end

    def not_expr
      return [:not, not_expr] if accept("kw", "not")

      cmp
    end

    CMP_OPS = %w[== != < <= > >=].freeze

    def cmp
      n = add
      t = peek
      if (t.kind == "op" && CMP_OPS.include?(t.val)) || (t.kind == "kw" && t.val == "in")
        @i += 1
        n = [:cmp, t.val, n, add]
      end
      n
    end

    def add
      n = mul
      while (t = peek).kind == "op" && %w[+ -].include?(t.val)
        @i += 1
        n = [:arith, t.val, n, mul]
      end
      n
    end

    def mul
      n = unary
      while (t = peek).kind == "op" && %w[* /].include?(t.val)
        @i += 1
        n = [:arith, t.val, n, unary]
      end
      n
    end

    def unary
      return [:neg, unary] if accept("op", "-")

      primary
    end

    def primary
      t = peek
      case t.kind
      when "num"
        @i += 1
        return [:lit, t.val.include?(".") ? t.val.to_f : t.val.to_i]
      when "str"
        @i += 1
        return [:lit, t.val[1..-2].gsub("\\'", "'")]
      when "kw"
        if %w[null true false].include?(t.val)
          @i += 1
          return [:lit, { "null" => nil, "true" => true, "false" => false }[t.val]]
        end
      when "ref"
        @i += 1
        @refs << t.val
        return [:ref, t.val]
      when "ident"
        @i += 1
        unless FUNCTIONS.key?(t.val)
          raise DslError, "未定義の関数 '#{t.val}'（使用可能: #{FUNCTIONS.keys.sort.join(', ')}）"
        end

        take("op", "(")
        args = []
        unless accept("op", ")")
          args << filtered
          args << filtered while accept("op", ",")
          take("op", ")")
        end
        if args.size != FUNCTIONS[t.val]
          raise DslError, "関数 #{t.val} の引数は #{FUNCTIONS[t.val]} 個です（#{args.size} 個指定）"
        end

        return [:call, t.val, args]
      end
      if accept("op", "(")
        n = filtered
        take("op", ")")
        return n
      end
      if accept("op", "[")
        items = []
        unless accept("op", "]")
          items << or_expr
          items << or_expr while accept("op", ",")
          take("op", "]")
        end
        return [:list, items]
      end
      raise DslError, "式が不正です（位置 #{t.pos}、'#{t.val.empty? ? 'EOF' : t.val}'）"
    end

    # 関数の引数と括弧の中だけで使える行の絞り込み: REF where 条件
    def filtered
      n = or_expr
      t = peek
      if accept("kw", "where")
        raise DslError, "where の左側は繰り返し項目の参照にしてください（位置 #{t.pos}）" unless n[0] == :ref

        n = [:where, n, or_expr]
      end
      n
    end
  end

  # 構文解析して [構文木, 参照の一覧] を返す。構文の誤りは DslError
  def parse(src)
    p = Parser.new(src)
    [p.parse, p.refs]
  end

  def node?(x) = x.is_a?(Array) && x[0].is_a?(Symbol)

  # 構文木に含まれる参照の一覧（出てくる順）
  def refs_of(node)
    return [] unless node?(node)
    return [node[1]] if node[0] == :ref

    node[1..].flat_map do |x|
      if node?(x) then refs_of(x)
      elsif x.is_a?(Array) then x.flat_map { refs_of(_1) }
      else []
      end
    end
  end

  # 構文木の全ノード（深さ優先、親が先）
  def walk(node, &blk)
    return enum_for(:walk, node) unless blk
    return unless node?(node)

    yield node
    node[1..].each do |x|
      if node?(x) then walk(x, &blk)
      elsif x.is_a?(Array) then x.each { walk(_1, &blk) }
      end
    end
  end

  # ------------------------------------------------------------ 部分日付
  DATE_RE = /\A([0-9]{4})(?:-([0-9]{2}|UN))?(?:-([0-9]{2}|UN))?\z/

  PDate = Struct.new(:y, :m, :d) do
    def complete? = !m.nil? && !d.nil?
    def parts = [y, m, d].compact

    # 暦にない日付（2027-02-30 など）は誤り。紀元前・グレゴリオ暦の前も Python の date と同じく先発グレゴリオ暦で扱う
    def to_date
      raise DslError, format("日付として正しくありません: %04d-%02d-%02d", y, m, d) unless y >= 1 && Date.valid_date?(y, m, d, Date::GREGORIAN)

      Date.new(y, m, d, Date::GREGORIAN)
    end
  end

  def pdate(s)
    return nil unless s.is_a?(String)

    mm = DATE_RE.match(s)
    return nil unless mm

    y, m, d = mm.captures
    m = m.nil? || m == "UN" ? nil : m.to_i
    d = d.nil? || d == "UN" || m.nil? ? nil : d.to_i
    PDate.new(y.to_i, m, d)
  end

  # 共通の精度で比較。-1 / 0 / 1、判定できなければ nil
  def cmp_dates(a, b)
    pa = a.parts
    pb = b.parts
    n = [pa.size, pb.size].min
    pa.first(n).zip(pb.first(n)).each do |x, y|
      return x < y ? -1 : 1 if x != y
    end
    pa.size == pb.size ? 0 : nil
  end

  # CDISC の試験日（--DY）。Day 1 が起点で Day 0 はない。完全な日付でなければ nil
  def study_day(date_s, day1_s)
    a = pdate(day1_s)
    b = pdate(date_s)
    return nil unless a && b && a.complete? && b.complete?

    diff = (b.to_date - a.to_date).to_i
    diff >= 0 ? diff + 1 : diff
  end

  # 今の Visit のウィンドウ [下限, 上限, 起点]。ウィンドウがなければ nil。起点は window.anchor（SYS.RANDDT・項目など）
  def window_of(data)
    w = (data[CTX_WINDOWS] || {})[data[CTX_EVENT]]
    return nil if w.nil? || w.empty?

    n = data.fetch(CTX_REPEAT, 1)
    target = w["target_day"] + ((n - 1) * w.fetch("interval_days", 0))
    [target - w.fetch("minus", 0), target + w.fetch("plus", 0), w["anchor"]]
  end

  # ------------------------------------------------------------ 値の扱い（Python の参照実装と同じ意味にする）
  def blank?(v) = v.nil? || v == "" || v == []

  def num?(v) = v.is_a?(Integer) || v.is_a?(Float)

  # 比較での数値（Python の参照実装と同じく真偽値は 1 / 0 として比べる）
  def cmp_num?(v) = num?(v) || v == true || v == false

  def as_cmp_num(v)
    return 1 if v == true
    return 0 if v == false

    v
  end

  def num!(v, what)
    raise DslError, "#{what} は数値だけを扱えます（値の型: #{type_name(v)}）" unless num?(v)

    v
  end

  def type_name(v)
    case v
    when nil then "NoneType"
    when true, false then "bool"
    when Integer then "int"
    when Float then "float"
    when String then "str"
    when Array then "list"
    else v.class.name
    end
  end

  # 値の真偽（Python と同じく、false・nil・0・0.0・空の文字列・空のリストが偽）
  def truthy?(v)
    !(v.nil? || v == false || (num?(v) && v.zero?) || v == "" || v == [])
  end

  # 型の違う値を比べるときの文字列（Python の str() と同じ表記）
  def py_str(v)
    case v
    when true then "True"
    when false then "False"
    when Float then py_float_repr(v)
    else v.to_s
    end
  end

  def py_float_repr(f)
    return "nan" if f.nan?
    return f.positive? ? "inf" : "-inf" if f.infinite?

    s = f.to_s # 最短の往復できる桁。指数表記の境目（1e16 以上、1e-4 未満）は Python と同じ
    return s unless s.include?("e")

    mant, exp = s.split("e")
    "#{mant.delete_suffix('.0')}e#{exp}"
  end

  # Python の == と同じ等しさ（in で使う。1 == 1.0 == true、文字列と数値は等しくない）
  def py_eq?(a, b)
    if cmp_num?(a) && cmp_num?(b)
      x = as_cmp_num(a)
      y = as_cmp_num(b)
      return false if (x.is_a?(Float) && x.nan?) || (y.is_a?(Float) && y.nan?)

      x == y
    elsif a.is_a?(Array) && b.is_a?(Array)
      a.size == b.size && a.zip(b).all? { |x, y| x.equal?(y) || py_eq?(x, y) }
    else
      a == b
    end
  end

  # max_freq・is_unique で同じ値とみなすためのキー（1 と 1.0 と true は同じ）
  def hash_key(v)
    return 1 if v == true
    return 0 if v == false
    return v.to_i if v.is_a?(Float) && v.finite? && v == v.truncate

    v
  end

  def scalars!(vals, what)
    raise DslError, "#{what} の値にリストは使えません" if vals.any? { _1.is_a?(Array) }

    vals
  end

  # 整数を浮動小数点数にする。範囲を超える整数は nil（Python の float(int) は OverflowError）
  def flo(x)
    return x if x.is_a?(Float)
    return nil if x.bit_length > 1024

    f = x.to_f
    f.infinite? ? nil : f
  end

  def finite?(x) = !x.is_a?(Float) || x.finite?

  # 有限の値どうしの計算が浮動小数点数の範囲を超えた（桁あふれは不明にする）
  def overflowed?(r, *inputs) = r.is_a?(Float) && r.infinite? && inputs.all? { finite?(_1) }

  # 合計: 整数だけなら整数の和、小数を含めば正確に丸めた和（Python の math.fsum と同じ）。桁あふれは nil
  def sum_of(vals)
    vals.each { num!(_1, "sum") }
    return vals.sum if vals.all? { _1.is_a?(Integer) }

    fs = vals.map { flo(_1) }
    return nil if fs.any?(&:nil?)
    return Float::NAN if fs.any?(&:nan?)

    infs = fs.select(&:infinite?)
    unless infs.empty?
      raise DslError, "sum の値に +inf と -inf があります" if infs.uniq.size > 1

      return infs.first
    end
    exact = fs.sum(Rational(0)) { _1.to_r } # 浮動小数点数はすべて 2 進の有理数で、和は正確
    r = dyadic_to_f(exact)
    r.infinite? ? nil : r
  end

  # 分母が 2 の累乗の有理数を、最も近い浮動小数点数にする（偶数への丸め）。
  # 分子を先に Float にすると、和は範囲内でも分子があふれる（1e308 + 0.0001 など）ため、53 ビットに丸めてから戻す
  def dyadic_to_f(r)
    return 0.0 if r.zero?

    k = r.denominator.bit_length - 1
    n = r.numerator.abs
    shift = n.bit_length - 53
    if shift.positive?
      q = n >> shift
      rem = n - (q << shift)
      half = 1 << (shift - 1)
      q += 1 if rem > half || (rem == half && q.odd?)
    else
      q = n
      shift = 0
    end
    f = Math.ldexp(q.to_f, shift - k)
    r.negative? ? -f : f
  end

  NDIGITS_MAX = 323   # Python の round と同じ。これより細かい桁の丸めは値を変えない
  NDIGITS_MIN = -308

  # 丸め: 2 進の値をそのまま、偶数への丸めで n 桁にする（Python の round(x, n) と同じ。round(2.675, 2) = 2.67）
  def py_round(x, n)
    if x.is_a?(Integer)
      return x if n >= 0

      m = 10**-n
      return Rational(x, m).round(half: :even) * m
    end
    return x if x.nan? || x.infinite? || x.zero?
    return x if n > NDIGITS_MAX
    return 0.0 * x if n < NDIGITS_MIN

    k = (x.to_r * (Rational(10)**n)).round(half: :even)
    return x.negative? ? -0.0 : 0.0 if k.zero?

    r = Float("#{k}e#{-n}") # 10 進の文字列から最も近い浮動小数点数（Python と同じく正確に丸める）
    r.infinite? ? nil : r   # 桁あふれは不明
  end

  # 累乗。値が決まらないとき（0 の負の累乗、負の数の小数乗、桁あふれ）は nil
  def py_pow(a, b)
    num!(a, "pow")
    num!(b, "pow")
    return nil if a.zero? && b.negative?
    return nil if a.negative? && b.is_a?(Float) && !(b.finite? && b == b.floor)
    return a**b if a.is_a?(Integer) && b.is_a?(Integer) && b >= 0

    x = flo(a)
    y = flo(b)
    return nil if x.nil? || y.nil?

    r = x**y
    overflowed?(r, a, b) ? nil : r
  end

  # 四則演算。整数どうし（割り算を除く）は正確に、小数を含めば浮動小数点数で計算する（Python と同じ）
  def arith(op, a, b)
    num!(a, op)
    num!(b, op)
    return nil if op == "/" && b.zero?

    r = if a.is_a?(Integer) && b.is_a?(Integer)
          op == "/" ? a.fdiv(b) : a.send(op, b)
        else
          x = flo(a)
          y = flo(b)
          return nil if x.nil? || y.nil?

          x.send(op, y)
        end
    overflowed?(r, a, b) ? nil : r
  end

  # ------------------------------------------------------------ 繰り返し項目
  UNKNOWN = Object.new.freeze # 行の絞り込みの結果が判定不能

  # 項目が属する繰り返しグループ。情報がなければフォーム名で代用する
  def group_of(data, base)
    g = (data[CTX_GROUPS] || {})[base]
    g.nil? || g == "" ? base.split(".")[0] : g
  end

  def partition_ref(ref)
    base, _, ev = ref.partition("@")
    [base, ev]
  end

  # REF where 条件 を評価し、条件が真の行の値の配列を返す。どれかの行で判定できなければ UNKNOWN
  def filter_rows(node, data)
    src = node[1][1]
    cond = node[2]
    base, ev = partition_ref(src)
    col = data[src]
    vals = if blank?(col) && !col.is_a?(Array) then []
           elsif col.is_a?(Array) then col
           else [col]
           end
    g = group_of(data, base)
    bound = refs_of(cond).select { group_of(data, partition_ref(_1)[0]) == g }
    # this() を使う絞り込みが評価中の行と同じグループなら、評価中の行自身は除く（「他の行」との比較）
    skip = nil
    skip = data[CTX_ROW] - 1 if uses_this?(cond) && truthy?(data[CTX_ROW]) && g == data[CTX_TARGET_GROUP]
    out = []
    vals.each_index do |i|
      next if i == skip

      row = data.dup
      row[CTX_OUTER] = data.fetch(CTX_OUTER, data)
      bound.each do |r|
        b = partition_ref(r)[0]
        c = data[ev.empty? ? b : "#{b}@#{ev}"]
        row[r] = if c.is_a?(Array) then (i < c.size ? c[i] : nil)
                 else c
                 end
      end
      c = evaluate(cond, row)
      return UNKNOWN if c.nil?

      out << vals[i] if truthy?(c)
    end
    out
  end

  def uses_this?(node) = walk(node).any? { _1[0] == :call && _1[1] == "this" }

  # 集計関数の引数を値の配列にする（参照は全行、where は絞り込んだ行）
  def as_list(arg, data)
    return filter_rows(arg, data) if arg[0] == :where

    v = arg[0] == :ref ? data[arg[1]] : evaluate(arg, data)
    return [] if blank?(v) && !v.is_a?(Array)

    v.is_a?(Array) ? v : [v]
  end

  # Python の負の添字（v[-1] は最後）と同じ。範囲外は誤り
  def row_value(list, i)
    return (i < list.size ? list[i] : nil) if i >= 0
    raise DslError, "評価する行が範囲外です" if -i > list.size

    list[i]
  end

  # ------------------------------------------------------------ 評価
  def evaluate(node, data)
    k = node[0]
    case k
    when :lit then node[1]
    when :ref
      v = data[node[1]]
      if v.is_a?(Array) && truthy?(data[CTX_ROW]) &&
         group_of(data, partition_ref(node[1])[0]) == data[CTX_TARGET_GROUP]
        v = row_value(v, data[CTX_ROW] - 1) # 評価中の行と同じグループ → その行の値
      end
      blank?(v) && !v.is_a?(Array) ? nil : v
    when :list then node[1].map { evaluate(_1, data) }
    when :where
      v = filter_rows(node, data)
      v.equal?(UNKNOWN) ? nil : v
    when :not
      v = evaluate(node[1], data)
      v.nil? ? nil : !truthy?(v)
    when :and, :or
      a = evaluate(node[1], data)
      b = evaluate(node[2], data)
      if k == :and
        return false if a.equal?(false) || b.equal?(false)

        a.nil? || b.nil? ? nil : true
      else
        return true if a.equal?(true) || b.equal?(true)

        a.nil? || b.nil? ? nil : false
      end
    when :neg
      v = evaluate(node[1], data)
      v.nil? ? nil : -num!(v, "-（符号）")
    when :arith
      a = evaluate(node[2], data)
      b = evaluate(node[3], data)
      return nil if a.nil? || b.nil?

      arith(node[1], a, b)
    when :cmp then compare(node[1], evaluate(node[2], data), evaluate(node[3], data))
    when :call then call(node[1], node[2], data)
    else raise DslError, "評価できないノード #{node.inspect}"
    end
  end

  def compare(op, a, b)
    if op == "in"
      return nil if a.nil? || b.nil?
      raise DslError, "in の右側はリスト（[...] か繰り返し項目）にしてください" unless b.is_a?(Array)

      return b.any? { |x| x.equal?(a) || py_eq?(x, a) }
    end
    return nil if a.nil? || b.nil?
    return nil if a.is_a?(Array) || b.is_a?(Array) # 全行のリストと値は比べられない（集計関数か in を使う）

    da = pdate(a)
    db = pdate(b)
    if da && db
      c = cmp_dates(da, db)
      return nil if c.nil?
    else
      if cmp_num?(a) != cmp_num?(b)
        a = py_str(a)
        b = py_str(b)
      elsif cmp_num?(a)
        a = as_cmp_num(a)
        b = as_cmp_num(b)
      end
      c = (a > b ? 1 : 0) - (a < b ? 1 : 0)
    end
    case op
    when "==" then c.zero?
    when "!=" then !c.zero?
    when "<" then c.negative?
    when "<=" then c <= 0
    when ">" then c.positive?
    when ">=" then c >= 0
    end
  end

  def call(name, args, data)
    case name
    when "is_blank", "is_present"
      v = args[0][0] == :ref ? data[args[0][1]] : evaluate(args[0], data)
      return name == "is_blank" ? blank?(v) : !blank?(v)
    when "this" # 評価中の行の値（where の条件の中で使う）
      return evaluate(args[0], data.fetch(CTX_OUTER, data))
    when "count", "sum", "max_freq", "is_unique"
      vals = as_list(args[0], data)
      return nil if vals.equal?(UNKNOWN)
      return vals.size if name == "count"

      if name == "sum"
        return nil if vals.empty? || vals.any? { blank?(_1) } # 1 件でも未入力なら不明

        return sum_of(vals)
      end
      present = scalars!(vals.reject { blank?(_1) }, name)
      keys = present.map { hash_key(_1) }
      return name == "max_freq" ? (keys.tally.values.max || 0) : keys.uniq.size == keys.size
    when "in_window"
      # 今の Visit のウィンドウ内か。Day 1 = その Visit の起点（window.anchor の値。割付日・登録日・項目）
      win = window_of(data)
      d = evaluate(args[0], data)
      return nil if win.nil? || d.nil?

      sd = study_day(d, data[win[2]])
      return sd.nil? ? nil : (win[0] <= sd && sd <= win[1])
    end
    vals = args.map { evaluate(_1, data) }
    return nil if vals.any?(&:nil?)

    case name
    when "study_day" then study_day(vals[0], vals[1])
    when "abs" then num!(vals[0], "abs").abs
    when "round" then py_round(num!(vals[0], "round"), num!(vals[1], "round").to_i)
    when "pow" then py_pow(vals[0], vals[1])
    when "days_between"
      a = pdate(vals[0])
      b = pdate(vals[1])
      return nil unless a && b && a.complete? && b.complete?

      (b.to_date - a.to_date).to_i
    when "age"
      b = pdate(vals[0])
      r = pdate(vals[1])
      return nil unless b && r && r.complete?

      bm_hi = b.m.nil? || b.m.zero? ? 12 : b.m
      bd_hi = b.d.nil? || b.d.zero? ? 31 : b.d
      bm_lo = b.m.nil? || b.m.zero? ? 1 : b.m
      bd_lo = b.d.nil? || b.d.zero? ? 1 : b.d
      lo = r.y - b.y - (([r.m, r.d] <=> [bm_hi, bd_hi]).negative? ? 1 : 0)
      hi = r.y - b.y - (([r.m, r.d] <=> [bm_lo, bd_lo]).negative? ? 1 : 0)
      lo == hi ? lo : nil
    else raise DslError, "評価できない関数 #{name}"
    end
  end

  # エディットチェックを評価し "pass" / "fail" / "skip" を返す
  def run_check(condition, assertion, data)
    if condition && !condition.empty?
      c = evaluate(parse(condition)[0], data)
      return "skip" unless c.equal?(true)
    end
    a = evaluate(parse(assertion)[0], data)
    return "skip" if a.nil?

    truthy?(a) ? "pass" : "fail"
  end
end
