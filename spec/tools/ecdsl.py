"""EC-DSL: エディットチェック・表示条件・派生項目の式言語（参照実装 v0.2）

本番の評価エンジンは Rails 側で実装する（Ruby 版の試作は spec/ruby/lib/ecdsl.rb）。本モジュールはスペック検証
（構文・参照チェック）とテストケース（edit_checks[].tests）の事前実行に用いる参照実装である。

三値論理: 参照先が空欄・部分日付で判定不能な場合は None（不明）となり、クエリは発行しない。

v0.2（2026-12-04）: Ruby 版との一致を確かめるため、Python の言語仕様にたまたま従っていた振る舞いを
規則にした（spec ガイド 8.3「値の型」）。計算・数値の関数は数値だけ（文字列の連結・真偽値の足し算は誤り）、
in の右側はリストだけ、sum は正確に丸めた和（math.fsum）、pow で値が決まらないとき（0 の負の累乗、
負の数の小数乗）と計算の桁あふれは不明、暦にない日付（2027-02-30）は誤り、字句は ASCII だけ。
"""
from __future__ import annotations

import math
import re
from dataclasses import dataclass

# ---------------------------------------------------------------- tokenizer
TOKEN_RE = re.compile(r"""
  (?P<ws>\s+)
 |(?P<num>\d+(?:\.\d+)?)
 |(?P<str>'(?:[^'\\]|\\.)*')
 |(?P<ref>[A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31}(?:@[A-Z][A-Z0-9_]{0,19})?)
 |(?P<op>==|!=|<=|>=|<|>|\+|-|\*|/|\(|\)|\[|\]|,)
 |(?P<ident>[a-z_][a-z0-9_]*)
""", re.VERBOSE | re.ASCII)   # 空白・数字は ASCII だけ（全角の空白・数字は「不正な文字」）

KEYWORDS = {"and", "or", "not", "in", "where", "null", "true", "false"}
FUNCTIONS = {
    "is_blank": 1, "is_present": 1, "abs": 1, "round": 2, "pow": 2,
    "days_between": 2, "age": 2, "count": 1, "sum": 1,
    "study_day": 2, "in_window": 1, "max_freq": 1, "is_unique": 1, "this": 1,
}

# システム値（CRF の項目ではなく、EDC が保持する読み取り専用の値）
SYSTEM_VALUES = {
    "SYS.RANDDT": "割付日（割付モジュールが記録。Day 1）",
    "SYS.ENRLDT": "登録日（症例登録時に EDC が記録）",
    # 2 段目からの割付日（同じ症例の再割付。DS-09 決定 23）。その段の割付のある試験でだけ使える
    **{f"SYS.RANDDT{n}": f"{n} 段目の割付日（再割付。割付モジュールが記録）" for n in range(2, 6)},
}

# 評価コンテキスト（data の予約キー。参照実装ではテストケースの event / repeat から設定する）
CTX_EVENT, CTX_REPEAT, CTX_WINDOWS, CTX_GROUPS = "_event", "_repeat", "_windows", "_groups"
CTX_ROW, CTX_TARGET_GROUP, CTX_OUTER = "_row", "_target_group", "_outer"   # 評価中の行（1 始まり）と、その繰り返しグループ


def study_day(date_s, day1_s):
    """CDISC の試験日（--DY）。Day 1 が起点で Day 0 はない。完全な日付でなければ None。"""
    a, b = PDate.parse(day1_s), PDate.parse(date_s)
    if not (a and b and a.complete and b.complete):
        return None
    diff = (b.to_date() - a.to_date()).days
    return diff + 1 if diff >= 0 else diff


def window_of(data: dict):
    """現在の Visit のウィンドウ (下限, 上限, 起点)。ウィンドウがなければ None。起点は window.anchor（SYS.RANDDT・項目など）"""
    w = data.get(CTX_WINDOWS, {}).get(data.get(CTX_EVENT))
    if not w:
        return None
    n = data.get(CTX_REPEAT, 1)
    target = w["target_day"] + (n - 1) * w.get("interval_days", 0)
    return target - w.get("minus", 0), target + w.get("plus", 0), w.get("anchor")


class DslError(ValueError):
    pass


@dataclass
class Tok:
    kind: str
    val: str
    pos: int


def tokenize(src: str) -> list[Tok]:
    out, pos = [], 0
    while pos < len(src):
        m = TOKEN_RE.match(src, pos)
        if not m:
            raise DslError(f"不正な文字 '{src[pos]}'（位置 {pos}）")
        kind = m.lastgroup
        if kind != "ws":
            val = m.group(kind)
            if kind == "ident" and val in KEYWORDS:
                kind = "kw"
            out.append(Tok(kind, val, pos))
        pos = m.end()
    out.append(Tok("eof", "", pos))
    return out


# ---------------------------------------------------------------- parser (AST = tuples)
class Parser:
    def __init__(self, src: str):
        self.src, self.toks, self.i = src, tokenize(src), 0
        self.refs: list[str] = []

    def peek(self):
        return self.toks[self.i]

    def take(self, kind=None, val=None):
        t = self.peek()
        if (kind and t.kind != kind) or (val and t.val != val):
            want = val or kind
            raise DslError(f"'{want}' が必要です（位置 {t.pos}、実際: '{t.val or 'EOF'}'）")
        self.i += 1
        return t

    def accept(self, kind, val=None):
        t = self.peek()
        if t.kind == kind and (val is None or t.val == val):
            self.i += 1
            return t
        return None

    def parse(self):
        node = self.or_expr()
        if self.peek().val == "where":
            raise DslError(f"where は関数の引数か括弧の中でだけ使えます（例: count(AE.AETERM where AE.AETOXGR >= 3)）（位置 {self.peek().pos}）")
        self.take("eof")
        return node

    def or_expr(self):
        n = self.and_expr()
        while self.accept("kw", "or"):
            n = ("or", n, self.and_expr())
        return n

    def and_expr(self):
        n = self.not_expr()
        while self.accept("kw", "and"):
            n = ("and", n, self.not_expr())
        return n

    def not_expr(self):
        if self.accept("kw", "not"):
            return ("not", self.not_expr())
        return self.cmp()

    def cmp(self):
        n = self.add()
        t = self.peek()
        if (t.kind == "op" and t.val in ("==", "!=", "<", "<=", ">", ">=")) or (t.kind == "kw" and t.val == "in"):
            self.i += 1
            n = ("cmp", t.val, n, self.add())
        return n

    def add(self):
        n = self.mul()
        while (t := self.peek()).kind == "op" and t.val in "+-":
            self.i += 1
            n = ("arith", t.val, n, self.mul())
        return n

    def mul(self):
        n = self.unary()
        while (t := self.peek()).kind == "op" and t.val in "*/":
            self.i += 1
            n = ("arith", t.val, n, self.unary())
        return n

    def unary(self):
        if self.accept("op", "-"):
            return ("neg", self.unary())
        return self.primary()

    def primary(self):
        t = self.peek()
        if t.kind == "num":
            self.i += 1
            return ("lit", float(t.val) if "." in t.val else int(t.val))
        if t.kind == "str":
            self.i += 1
            return ("lit", t.val[1:-1].replace("\\'", "'"))
        if t.kind == "kw" and t.val in ("null", "true", "false"):
            self.i += 1
            return ("lit", {"null": None, "true": True, "false": False}[t.val])
        if t.kind == "ref":
            self.i += 1
            self.refs.append(t.val)
            return ("ref", t.val)
        if t.kind == "ident":
            self.i += 1
            if t.val not in FUNCTIONS:
                raise DslError(f"未定義の関数 '{t.val}'（使用可能: {', '.join(sorted(FUNCTIONS))}）")
            self.take("op", "(")
            args = []
            if not self.accept("op", ")"):
                args.append(self.filtered())
                while self.accept("op", ","):
                    args.append(self.filtered())
                self.take("op", ")")
            if len(args) != FUNCTIONS[t.val]:
                raise DslError(f"関数 {t.val} の引数は {FUNCTIONS[t.val]} 個です（{len(args)} 個指定）")
            return ("call", t.val, args)
        if self.accept("op", "("):
            n = self.filtered()
            self.take("op", ")")
            return n
        if self.accept("op", "["):
            items = []
            if not self.accept("op", "]"):
                items.append(self.or_expr())
                while self.accept("op", ","):
                    items.append(self.or_expr())
                self.take("op", "]")
            return ("list", items)
        raise DslError(f"式が不正です（位置 {t.pos}、'{t.val or 'EOF'}'）")


def _filtered(self):
    """関数の引数と括弧の中だけで使える行の絞り込み: REF where 条件"""
    n = self.or_expr()
    t = self.peek()
    if self.accept("kw", "where"):
        if n[0] != "ref":
            raise DslError(f"where の左側は繰り返し項目の参照にしてください（位置 {t.pos}）")
        n = ("where", n, self.or_expr())
    return n


Parser.filtered = _filtered


def refs_of(node) -> list[str]:
    """AST に含まれる参照の一覧"""
    if not isinstance(node, tuple):
        return []
    if node[0] == "ref":
        return [node[1]]
    out = []
    for x in node[1:]:
        if isinstance(x, tuple):
            out += refs_of(x)
        elif isinstance(x, list):
            for y in x:
                out += refs_of(y)
    return out


def walk(node):
    """AST の全ノードを列挙する"""
    if not isinstance(node, tuple):
        return
    yield node
    for x in node[1:]:
        if isinstance(x, tuple):
            yield from walk(x)
        elif isinstance(x, list):
            for y in x:
                yield from walk(y)


def parse(src: str):
    """構文解析し (AST, 参照一覧) を返す。構文エラー時は DslError。"""
    p = Parser(src)
    return p.parse(), p.refs


# ---------------------------------------------------------------- partial dates
DATE_RE = re.compile(r"^(\d{4})(?:-(\d{2}|UN))?(?:-(\d{2}|UN))?\Z", re.ASCII)   # 末尾の改行も日付にしない


@dataclass(frozen=True)
class PDate:
    """部分日付（年のみ／年月／年月日）。不明部分は None。"""
    y: int
    m: int | None
    d: int | None

    @staticmethod
    def parse(s):
        if not isinstance(s, str):
            return None
        mm = DATE_RE.match(s)
        if not mm:
            return None
        y, m, d = mm.groups()
        m = None if m in (None, "UN") else int(m)
        d = None if (d in (None, "UN") or m is None) else int(d)
        return PDate(int(y), m, d)

    @property
    def complete(self):
        return self.m is not None and self.d is not None

    def to_date(self):
        """完全な日付を date にする。暦にない日付（2027-02-30 など）は誤り（DslError）"""
        from datetime import date
        try:
            return date(self.y, self.m, self.d)
        except ValueError:
            raise DslError(f"日付として正しくありません: {self.y:04d}-{self.m:02d}-{self.d:02d}") from None

    def parts(self):
        return [p for p in (self.y, self.m, self.d) if p is not None]


def cmp_dates(a: PDate, b: PDate):
    """共通の精度で比較。-1/0/1、判定不能なら None。"""
    pa, pb = a.parts(), b.parts()
    n = min(len(pa), len(pb))
    for x, y in zip(pa[:n], pb[:n]):
        if x != y:
            return -1 if x < y else 1
    return 0 if len(pa) == len(pb) else None


def _blank(v):
    return v is None or v == "" or v == []


def _is_num(v):
    """数値（真偽値は数値に含めない）"""
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _num(v, what: str):
    if not _is_num(v):
        raise DslError(f"{what} は数値だけを扱えます（値の型: {type(v).__name__}）")
    return v


def _scalars(vals, what: str):
    """max_freq・is_unique の値。リスト（入れ子）は数えられない"""
    if any(isinstance(x, list) for x in vals):
        raise DslError(f"{what} の値にリストは使えません")
    return vals


def _finite(x):
    return not isinstance(x, float) or math.isfinite(x)


def _overflowed(r, *inputs):
    """有限の値どうしの計算が浮動小数点数の範囲を超えた（桁あふれは不明にする）"""
    return isinstance(r, float) and math.isinf(r) and all(_finite(x) for x in inputs)


def _arith(op, a, b):
    _num(a, op)
    _num(b, op)
    if op == "/" and b == 0:
        return None
    try:
        r = a + b if op == "+" else a - b if op == "-" else a * b if op == "*" else a / b
    except OverflowError:          # 浮動小数点数にできない大きな整数と小数の計算など
        return None
    return None if _overflowed(r, a, b) else r


def _sum(vals):
    """合計。整数だけなら整数の和、小数を含めば正確に丸めた和（math.fsum。足す順番で結果が変わらない）"""
    for x in vals:
        _num(x, "sum")
    if all(isinstance(x, int) for x in vals):
        return sum(vals)
    try:
        return math.fsum(vals)
    except OverflowError:          # 桁あふれは不明
        return None
    except ValueError:
        raise DslError("sum の値に +inf と -inf があります") from None


def _round(x, n):
    """偶数への丸め（2 進の値をそのまま丸める。round(2.675, 2) = 2.67）。桁あふれは不明"""
    try:
        return round(x, n)
    except OverflowError:
        return None


def _pow(a, b):
    """累乗。値が決まらないとき（0 の負の累乗、負の数の小数乗、桁あふれ）は不明"""
    _num(a, "pow")
    _num(b, "pow")
    if a == 0 and b < 0:
        return None
    if a < 0 and isinstance(b, float) and not b.is_integer():
        return None
    try:
        r = a ** b
    except OverflowError:
        return None
    return None if _overflowed(r, a, b) else r


UNKNOWN = object()   # 行の絞り込みの結果が判定不能


def group_of(data: dict, base: str) -> str:
    """項目が属する繰り返しグループ。情報がなければフォーム名で代用する"""
    return data.get(CTX_GROUPS, {}).get(base) or base.split(".")[0]


def filter_rows(node, data: dict):
    """REF where 条件 を評価し、条件が真の行の値のリストを返す。どれかの行で判定不能なら UNKNOWN。

    条件の中で、左側の項目と同じ繰り返しグループの項目は「その行の値」になる（イベント指定は左側を引き継ぐ）。
    それ以外の参照は、チェックを評価している文脈の値のまま。
    """
    src, cond = node[1][1], node[2]
    base, _, ev = src.partition("@")
    col = data.get(src)
    vals = [] if _blank(col) and not isinstance(col, list) else (col if isinstance(col, list) else [col])
    g = group_of(data, base)
    bound = [r for r in refs_of(cond) if group_of(data, r.partition("@")[0]) == g]
    # this() を使う絞り込みが評価中の行と同じグループなら、評価中の行自身は除く（「他の行」との比較）
    skip = None
    if uses_this(cond) and data.get(CTX_ROW) and g == data.get(CTX_TARGET_GROUP):
        skip = data[CTX_ROW] - 1
    out = []
    for i in range(len(vals)):
        if i == skip:
            continue
        row = dict(data)
        row[CTX_OUTER] = data.get(CTX_OUTER, data)
        for r in bound:
            b = r.partition("@")[0]
            c = data.get(b + (f"@{ev}" if ev else ""))
            row[r] = c[i] if isinstance(c, list) and i < len(c) else (None if isinstance(c, list) else c)
        c = evaluate(cond, row)
        if c is None:
            return UNKNOWN
        if c:
            out.append(vals[i])
    return out


def uses_this(node) -> bool:
    return any(n[0] == "call" and n[1] == "this" for n in walk(node))


def as_list(arg, data: dict):
    """集計関数の引数を値のリストにする（参照は全行、where は絞り込んだ行）"""
    if arg[0] == "where":
        return filter_rows(arg, data)
    v = data.get(arg[1]) if arg[0] == "ref" else evaluate(arg, data)
    if _blank(v) and not isinstance(v, list):
        return []
    return v if isinstance(v, list) else [v]


# ---------------------------------------------------------------- evaluator
def evaluate(node, data: dict):
    k = node[0]
    if k == "lit":
        return node[1]
    if k == "ref":
        v = data.get(node[1])
        if isinstance(v, list) and data.get(CTX_ROW) and \
                group_of(data, node[1].partition("@")[0]) == data.get(CTX_TARGET_GROUP):
            i = data[CTX_ROW] - 1          # 評価中の行と同じグループ → その行の値
            v = v[i] if i < len(v) else None
        return None if _blank(v) and not isinstance(v, list) else v
    if k == "list":
        return [evaluate(x, data) for x in node[1]]
    if k == "where":
        v = filter_rows(node, data)
        return None if v is UNKNOWN else v
    if k == "not":
        v = evaluate(node[1], data)
        return None if v is None else not v
    if k in ("and", "or"):
        a, b = evaluate(node[1], data), evaluate(node[2], data)
        if k == "and":
            if a is False or b is False:
                return False
            return None if a is None or b is None else True
        if a is True or b is True:
            return True
        return None if a is None or b is None else False
    if k == "neg":
        v = evaluate(node[1], data)
        return None if v is None else -_num(v, "-（符号）")
    if k == "arith":
        a, b = evaluate(node[2], data), evaluate(node[3], data)
        if a is None or b is None:
            return None
        return _arith(node[1], a, b)
    if k == "cmp":
        op, a, b = node[1], evaluate(node[2], data), evaluate(node[3], data)
        if op == "in":
            if a is None or b is None:
                return None
            if not isinstance(b, list):
                raise DslError("in の右側はリスト（[...] か繰り返し項目）にしてください")
            return a in b
        if a is None or b is None:
            return None
        if isinstance(a, list) or isinstance(b, list):
            return None      # 全行のリストと値は比較できない（集計関数か in を使う）。spec_lint で検出する
        da, db = PDate.parse(a), PDate.parse(b)
        if da and db:
            c = cmp_dates(da, db)
            if c is None:
                return None
        else:
            if isinstance(a, (int, float)) != isinstance(b, (int, float)):
                a, b = str(a), str(b)
            c = (a > b) - (a < b)
        return {"==": c == 0, "!=": c != 0, "<": c < 0, "<=": c <= 0, ">": c > 0, ">=": c >= 0}[op]
    if k == "call":
        name, args = node[1], node[2]
        if name in ("is_blank", "is_present"):
            v = data.get(args[0][1]) if args[0][0] == "ref" else evaluate(args[0], data)
            return _blank(v) if name == "is_blank" else not _blank(v)
        if name == "this":                 # 評価中の行の値（where の条件の中で使う）
            return evaluate(args[0], data.get(CTX_OUTER, data))
        if name in ("count", "sum", "max_freq", "is_unique"):
            vals = as_list(args[0], data)
            if vals is UNKNOWN:
                return None
            if name == "count":
                return len(vals)
            if name == "sum":
                if not vals or any(_blank(x) for x in vals):   # 1 件でも未入力なら不明
                    return None
                return _sum(vals)
            present = _scalars([x for x in vals if not _blank(x)], name)
            if name == "max_freq":     # 同じ値が何行あるかの最大
                from collections import Counter
                return max(Counter(present).values(), default=0)
            return len(present) == len(set(present))     # is_unique
        if name == "in_window":
            # 現在の Visit のウィンドウ内か。Day 1 = その Visit の起点（window.anchor の値。割付日・登録日・項目）
            win = window_of(data)
            d = evaluate(args[0], data)
            if win is None or d is None:
                return None
            sd = study_day(d, data.get(win[2]))
            return None if sd is None else win[0] <= sd <= win[1]
        vals = [evaluate(a, data) for a in args]
        if any(v is None for v in vals):
            return None
        if name == "study_day":
            return study_day(vals[0], vals[1])
        if name == "abs":
            return abs(_num(vals[0], "abs"))
        if name == "round":
            return _round(_num(vals[0], "round"), int(_num(vals[1], "round")))
        if name == "pow":
            return _pow(vals[0], vals[1])
        if name == "days_between":
            a, b = PDate.parse(vals[0]), PDate.parse(vals[1])
            if not (a and b and a.complete and b.complete):
                return None
            return (b.to_date() - a.to_date()).days
        if name == "age":
            b, r = PDate.parse(vals[0]), PDate.parse(vals[1])
            if not (b and r and r.complete):
                return None
            lo = r.y - b.y - (1 if (r.m, r.d) < ((b.m or 12), (b.d or 31)) else 0)
            hi = r.y - b.y - (1 if (r.m, r.d) < ((b.m or 1), (b.d or 1)) else 0)
            return lo if lo == hi else None
    raise DslError(f"評価できないノード {node!r}")


def run_check(condition: str | None, assertion: str, data: dict) -> str:
    """エディットチェックを評価し 'pass' / 'fail' / 'skip' を返す。"""
    if condition:
        c = evaluate(parse(condition)[0], data)
        if c is not True:
            return "skip"
    a = evaluate(parse(assertion)[0], data)
    if a is None:
        return "skip"
    return "pass" if a else "fail"
