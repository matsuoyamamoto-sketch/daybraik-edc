"""EC-DSL の差分テスト: Python の参照実装と Ruby 版の結果の一致（基本設計 5.3 の 2）

  python spec/tests/test_ecdsl_diff.py [--n 5000] [--seed 20261204] [--ruby <ruby の実行ファイル>] [--save <フォルダ>]

1. 式とデータをランダムに作り（部分日付・空欄・型の違う値・繰り返し・where・this()・@EVENT・Visit の文脈を含む）、
   両方で構文解析（構文木・参照の一覧・構文の誤りの文言）と評価（値は型まで、誤りは誤りどうし）を比べる。
   1 割は run_check、1 割は壊した式（構文の誤りの文言を比べる）。
2. spec の YAML（サンプル・studies/*/*_spec.yaml・共通のテストケース）を両方で読み、読み込んだ値が一致するか比べる
   （Rails は Psych、Python は PyYAML で読むため）。

同じ --seed なら同じケースを作る。--save を付けると、ケースと両方の結果を JSON Lines で残す。
不一致は、そのまま spec/tests/ecdsl_cases.yaml に足せる形で表示する（回帰テストにする）。
Ruby は --ruby、環境変数 EDC_RUBY、PATH の順で探す。
"""
from __future__ import annotations

import argparse
import json
import math
import os
import random
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import ecdsl  # noqa: E402
from specio import load_spec  # noqa: E402

RB_EVAL = ROOT / "spec" / "ruby" / "ecdsl_eval.rb"

# ---------------------------------------------------------------- 語彙
ITEMS = {   # 参照 → (値の種類, 繰り返しグループ。None は繰り返しでない)
    "DM.AGE": ("int", None), "VS.WEIGHT": ("float", None), "LB.VAL": ("num", None),
    "DM.SEX": ("str", None), "IE.IEYN": ("yn", None),
    "IC.ICDAT": ("date", None), "DM.BRTHDAT": ("date", None), "VS.VSDAT": ("date", None),
    "SYS.RANDDT": ("date", None), "SYS.ENRLDT": ("date", None),
    "AE.AETERM": ("str", "AE"), "AE.AESTDAT": ("date", "AE"), "AE.AEENDAT": ("date", "AE"),
    "AE.AETOXGR": ("int", "AE"), "AE.AEONGO": ("yn", "AE"),
    "TU.TULNKID": ("str", "TU"), "TU.TUCLASS": ("cls", "TU"), "TU.LDIAM": ("float", "TU"),
}
EVENT_REFS = {"VS.WEIGHT@SCR": "VS.WEIGHT", "TU.TULNKID@SCR": "TU.TULNKID",
              "TU.TUCLASS@SCR": "TU.TUCLASS", "TU.LDIAM@SCR": "TU.LDIAM"}
# 項目 → グループ（spec_lint と同じく全項目に付ける。LB.VAL と SYS.* は付けず、フォーム名で代用する規則を通す）
GROUPS = {k: (g or k.split(".")[0] + "_G") for k, (_, g) in ITEMS.items() if not k.startswith(("LB.", "SYS."))}
WINDOWS = {"W4": {"anchor": "SYS.RANDDT", "target_day": 29, "minus": 3, "plus": 3},
           "TA": {"anchor": "SYS.RANDDT", "target_day": 57, "interval_days": 56, "minus": 7, "plus": 7},
           "FU": {"anchor": "IC.ICDAT", "target_day": 85, "interval_days": 84, "minus": 14, "plus": 14}}

NUM_REFS = [k for k, (t, g) in ITEMS.items() if t in ("int", "float", "num") and g is None] + ["VS.WEIGHT@SCR"]
STR_REFS = [k for k, (t, g) in ITEMS.items() if t in ("str", "yn", "cls") and g is None]
DATE_REFS = [k for k, (t, g) in ITEMS.items() if t == "date" and g is None]
REP_REFS = [k for k, (t, g) in ITEMS.items() if g] + ["TU.TULNKID@SCR", "TU.TUCLASS@SCR", "TU.LDIAM@SCR"]
GROUP_ITEMS = {g: [k for k, (_, gg) in ITEMS.items() if gg == g] for g in ("AE", "TU")}

INTS = [0, 1, 2, 3, 4, 5, 18, 20, 45, 100, -5, 2 ** 60, 10 ** 22]
FLOATS = [0.0, -0.0, 0.1, 0.2, 0.3, 0.125, 0.375, 2.5, 2.675, 12.5, -3.25, 60.0, 1e16, 1e-05, 0.0001,
          1e308, 123456.789, 1.1, 2.2]
STRS = ["悪心", "頭痛", "a", "B", "Y", "N", "45", "60.0", "True", "it's", "2027", "T01", "T02", "LUNG", "TARGET",
        "1e+16", "0", " "]
DATES = ["2027-01-10", "2027-01-05", "2027-02-07", "2027-02-14", "2027-03-01", "2027-05-02", "2026-12-31",
         "1956-07-15", "1956-07", "1956", "2027-03", "2027", "2027-UN-UN", "2027-03-UN", "2027-UN-05",
         "2028-02-29", "1582-10-04", "1582-10-15"]
BAD_DATES = ["2027-02-30", "2027-13-01", "0000-01-01", "2027-01-01\n", "2027-1-5"]


class Gen:
    def __init__(self, rnd: random.Random):
        self.r = rnd

    def p(self, x):
        return self.r.random() < x

    def pick(self, xs):
        return self.r.choice(xs)

    # ---------------------------------------------------------------- 値
    def typed(self, kind):
        if kind == "int":
            return self.pick(INTS) if self.p(0.6) else self.r.randint(-10, 120)
        if kind == "float":
            return self.pick(FLOATS) if self.p(0.6) else round(self.r.uniform(-100, 200), self.r.randint(0, 3))
        if kind == "num":
            return self.typed(self.pick(["int", "float"]))
        if kind == "str":
            return self.pick(STRS)
        if kind == "yn":
            return self.pick(["Y", "N"])
        if kind == "cls":
            return self.pick(["TARGET", "NON-TARGET", "NEW"])
        if kind == "date":
            return self.pick(BAD_DATES) if self.p(0.03) else self.pick(DATES)
        raise ValueError(kind)

    def value(self, kind):
        x = self.r.random()
        if x < 0.08:
            return None
        if x < 0.12:
            return ""
        if x < 0.17:
            return self.typed(self.pick(["int", "float", "str", "date"]))   # 型の違う値
        if x < 0.19:
            return self.pick([True, False])
        return self.typed(kind)

    def data(self):
        d = {}
        for k, (kind, g) in ITEMS.items():
            if g is None and self.p(0.9):
                d[k] = self.value(kind)
        d["VS.WEIGHT@SCR"] = self.value("float")
        for g in ("AE", "TU"):
            n = self.r.randint(0, 4)
            keys = GROUP_ITEMS[g] + ([k for k, b in EVENT_REFS.items() if b.startswith("TU.")] if g == "TU" else [])
            for k in keys:
                kind = ITEMS[EVENT_REFS.get(k, k)][0]
                if self.p(0.04):
                    d[k] = self.value(kind)                                   # 繰り返し項目に 1 つの値
                    continue
                m = max(0, n + (self.pick([-1, 1]) if self.p(0.08) else 0))   # 行の数が揃わない
                d[k] = [None if self.p(0.15) else self.value(kind) for _ in range(m)]
        if self.p(0.5):
            d[ecdsl.CTX_ROW] = self.r.randint(1, 4)
            d[ecdsl.CTX_TARGET_GROUP] = self.pick(["AE", "TU"])
        if self.p(0.5):
            d[ecdsl.CTX_EVENT] = self.pick(["W4", "TA", "FU", "SCR"])
            d[ecdsl.CTX_REPEAT] = self.r.randint(1, 3)
            d[ecdsl.CTX_WINDOWS] = WINDOWS
        d[ecdsl.CTX_GROUPS] = GROUPS
        return d

    # ---------------------------------------------------------------- 式（(文字列, 優先度)。or=1 and=2 not=3 比較=4 加減=5 乗除=6 符号=7 原子=8）
    def wrap(self, e, need):
        s, prec = e
        return f"({s})" if prec < need or (prec < 8 and self.p(0.1)) else s

    def lit_num(self):
        x = self.pick(INTS + FLOATS)
        if isinstance(x, float):
            if x < 0 or (x == 0 and math.copysign(1, x) < 0):
                return (f"-{repr(-x)}", 7) if "e" not in repr(x) else ("1.5", 8)
            return (repr(x), 8) if "e" not in repr(x) else ("0.001", 8)
        return (str(x), 8) if x >= 0 else (f"-{-x}", 7)

    def num(self, d):
        if d <= 0:
            return self.pick([self.lit_num, lambda: (self.pick(NUM_REFS), 8)])()
        c = self.r.random()
        if c < 0.15:
            return self.lit_num()
        if c < 0.28:
            return (self.pick(NUM_REFS), 8)
        if c < 0.45:
            op = self.pick(["+", "-", "*", "/"])
            need_l, need_r = (5, 6) if op in "+-" else (6, 7)
            return (f"{self.wrap(self.num(d - 1), need_l)} {op} {self.wrap(self.num(d - 1), need_r)}", 5 if op in "+-" else 6)
        if c < 0.5:
            return (f"-{self.wrap(self.num(d - 1), 7)}", 7)
        if c < 0.56:
            return (f"abs({self.num(d - 1)[0]})", 8)
        if c < 0.62:
            n = self.pick(["0", "1", "2", "3", "-1", "-2", "1.9", "400"])
            return (f"round({self.num(d - 1)[0]}, {n})", 8)
        if c < 0.67:
            a = self.pick(["2", "10", "-8", "0", "2.5", "-8.0", "10.0", "0.5"] + NUM_REFS)
            b = self.pick(["0", "1", "2", "3", "-1", "0.5", "2.0", "10"] + (["400"] if a[0] != "-" and "." not in a[:3] else []))
            return (f"pow({a}, {b})", 8)
        if c < 0.82:
            f = self.pick(["count", "sum", "max_freq", "count", "sum"])
            return (f"{f}({self.list_arg(d - 1)})", 8)
        if c < 0.94:
            f = self.pick(["days_between", "age", "study_day"])
            return (f"{f}({self.date(d - 1)[0]}, {self.date(d - 1)[0]})", 8)
        return (f"this({self.pick(REP_REFS + NUM_REFS)})", 8)

    def lit_str(self):
        s = self.pick(STRS + ["", "it\\'s", "NON-TARGET", "2027-01-10", "1956-07"])
        return (f"'{s}'" if "\\" in s else "'" + s.replace("'", "\\'") + "'", 8)

    def str_(self, d):
        c = self.r.random()
        if c < 0.4:
            return self.lit_str()
        if c < 0.75:
            return (self.pick(STR_REFS), 8)
        return (self.pick([k for k in REP_REFS if ITEMS[EVENT_REFS.get(k, k)][0] in ("str", "yn", "cls")]), 8)

    def date(self, d):
        c = self.r.random()
        if c < 0.4:
            s = self.pick(DATES + BAD_DATES[:3])
            return (f"'{s}'", 8)
        if c < 0.85:
            return (self.pick(DATE_REFS), 8)
        return (self.pick(["AE.AESTDAT", "AE.AEENDAT"]), 8)

    def scalar(self, d):
        return self.pick([self.num, self.str_, self.date])(d)

    def any_(self, d):
        return self.pick([self.num, self.str_, self.date, self.bool_, self.list_])(d)

    def where_cond(self, g, ev, d):
        items = GROUP_ITEMS[g]
        parts = []
        for _ in range(self.r.randint(1, 2)):
            a = self.pick(items)
            kind = ITEMS[a][0]
            if self.p(0.3):
                b = f"this({self.pick(items)})"
            elif kind in ("int", "float"):
                b = self.lit_num()[0]
            elif kind == "date":
                b = self.date(0)[0]
            elif self.p(0.2):
                b = self.pick(NUM_REFS + STR_REFS)
            else:
                b = self.lit_str()[0]
            op = self.pick(["==", "!=", "<", "<=", ">", ">="])
            left = a + (f"@{ev}" if ev and self.p(0.1) else "")
            parts.append(f"{left} {op} {b}" if not self.p(0.1) else f"is_present({a})")
        return f" {self.pick(['and', 'or'])} ".join(parts)

    def where(self, d, paren):
        src = self.pick(REP_REFS)
        base, _, ev = src.partition("@")
        g = ITEMS[base][1]
        s = f"{src} where {self.where_cond(g, ev, d)}"
        return (f"({s})" if paren else s, 8)

    def list_(self, d):
        c = self.r.random()
        if c < 0.35:
            items = [self.wrap(self.scalar(max(d - 1, 0)), 1) for _ in range(self.r.randint(0, 3))]
            if self.p(0.05):
                items.append("[1]")
            return ("[" + ", ".join(items) + "]", 8)
        if c < 0.7:
            return (self.pick(REP_REFS), 8)
        return self.where(d, True)

    def list_arg(self, d):
        c = self.r.random()
        if c < 0.4:
            return self.pick(REP_REFS)
        if c < 0.7:
            return self.where(d, False)[0]
        if c < 0.85:
            return self.list_(d)[0]
        return self.scalar(d)[0]

    def bool_(self, d):
        if d <= 0:
            return self.pick([("true", 8), ("false", 8), (f"is_blank({self.pick(list(ITEMS))})", 8)])
        c = self.r.random()
        ops = ["==", "!=", "<", "<=", ">", ">="]
        if c < 0.12:
            return (f"{self.wrap(self.num(d - 1), 5)} {self.pick(ops)} {self.wrap(self.num(d - 1), 5)}", 4)
        if c < 0.2:
            return (f"{self.wrap(self.str_(d - 1), 5)} {self.pick(ops)} {self.wrap(self.str_(d - 1), 5)}", 4)
        if c < 0.3:
            return (f"{self.wrap(self.date(d - 1), 5)} {self.pick(ops)} {self.wrap(self.date(d - 1), 5)}", 4)
        if c < 0.36:
            return (f"{self.wrap(self.any_(d - 1), 5)} {self.pick(ops)} {self.wrap(self.any_(d - 1), 5)}", 4)
        if c < 0.46:
            return (f"{self.wrap(self.scalar(d - 1), 5)} in {self.wrap(self.list_(d - 1), 5)}", 4)
        if c < 0.58:
            op = self.pick(["and", "or"])
            lp, rp = (1, 2) if op == "or" else (2, 3)
            return (f"{self.wrap(self.bool_(d - 1), lp)} {op} {self.wrap(self.bool_(d - 1), rp)}", 1 if op == "or" else 2)
        if c < 0.64:
            return (f"not {self.wrap(self.bool_(d - 1), 3)}", 3)
        if c < 0.72:
            f = self.pick(["is_blank", "is_present"])
            return (f"{f}({self.pick([self.pick(list(ITEMS) + REP_REFS), self.any_(d - 1)[0]])})", 8)
        if c < 0.8:
            return (f"in_window({self.date(d - 1)[0]})", 8)
        if c < 0.86:
            return (f"is_unique({self.list_arg(d - 1)})", 8)
        if c < 0.9:
            return self.pick([("true", 8), ("false", 8), ("null", 8)])
        return self.any_(d - 1)            # 真偽でない値を条件に使う

    def expr(self):
        return self.pick([self.bool_, self.bool_, self.num, self.any_])(self.r.randint(1, 4))[0]

    POOL = [")", "(", ",", "where", "and", "or", "not", "in", "foo(", "'", "#", "　", "１", "<", "[", "]",
            "AB", ".", "1.", "@SCR", "this(", "round(", "==", "-", "null", "count(", "DM.AGE"]

    def mutate(self, s):
        if not s:
            return self.pick(self.POOL)
        i = self.r.randint(0, len(s))
        c = self.r.random()
        if c < 0.35:
            j = min(len(s), i + self.r.randint(1, 4))
            return s[:i] + s[j:]
        if c < 0.8:
            return s[:i] + self.pick(self.POOL) + s[i:]
        return s[:i]

    def case(self, i):
        c = {"id": i, "data": self.data()}
        x = self.r.random()
        if x < 0.1:
            c["check"] = {"condition": self.bool_(2)[0] if self.p(0.6) else None, "assert": self.bool_(3)[0]}
        elif x < 0.2:
            c["expr"] = self.mutate(self.expr())
        else:
            c["expr"] = self.expr()
        return c


# ---------------------------------------------------------------- Python 側の結果
def canon(node):
    if isinstance(node, tuple):
        return [canon(x) for x in node]
    if isinstance(node, list):
        return [canon(x) for x in node]
    return node


def outcome(fn):
    try:
        return {"ok": fn()}
    except ecdsl.DslError as e:
        return {"error": "DslError", "message": str(e)}
    except Exception as e:  # noqa: BLE001 参照実装の想定外の例外も結果として比べる
        return {"error": type(e).__name__, "message": str(e)}


def run_py(c):
    data = c["data"]
    if "check" in c:
        return {"id": c["id"], "check": outcome(lambda: ecdsl.run_check(c["check"]["condition"], c["check"]["assert"], data))}
    r = {"id": c["id"]}
    parsed = outcome(lambda: ecdsl.parse(c["expr"]))
    if "error" in parsed:
        r["parse"] = parsed
        return r
    node, refs = parsed["ok"]
    r["parse"] = {"ok": canon(node)}
    r["refs"] = refs
    r["refs_of"] = ecdsl.refs_of(node)
    r["value"] = outcome(lambda: ecdsl.evaluate(node, data))
    return r


# ---------------------------------------------------------------- 比べる
def same(a, b) -> bool:
    if type(a) is not type(b):
        return False
    if isinstance(a, float):
        if math.isnan(a) or math.isnan(b):
            return math.isnan(a) and math.isnan(b)
        return a == b and math.copysign(1.0, a) == math.copysign(1.0, b)
    if isinstance(a, list):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    if isinstance(a, dict):
        return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    return a == b


def same_outcome(p, r, compare_message: bool) -> bool:
    if "ok" in p or "ok" in r:
        return "ok" in p and "ok" in r and same(p["ok"], r["ok"])
    if p["error"] != "DslError" or r["error"] != "DslError":
        return False                                  # 想定外の例外は、どちらで出ても不一致にする
    return p["message"] == r["message"] if compare_message else True


def compare(py, rb):
    """一致なら None、不一致なら理由"""
    if "check" in py:
        return None if same_outcome(py["check"], rb.get("check", {}), False) else "run_check の結果"
    if not same_outcome(py["parse"], rb.get("parse", {}), True):
        return "構文解析（構文木か誤りの文言）"
    if "ok" not in py["parse"]:
        return None
    if py["refs"] != rb.get("refs") or py["refs_of"] != rb.get("refs_of"):
        return "参照の一覧"
    if not same_outcome(py["value"], rb.get("value", {}), False):
        return "評価の値"
    return None


def as_case_yaml(c, py, rb):
    """ecdsl_cases.yaml に足す形（文脈のキーは row・target_group・event・repeat に直す）"""
    data = {k: v for k, v in c["data"].items() if not k.startswith("_")}
    lines = [f"  - name: 差分テスト（seed の {c['id']} 番）"]
    lines.append(f"    {'check: ' + json.dumps(c['check'], ensure_ascii=False) if 'check' in c else 'expr: ' + json.dumps(c['expr'], ensure_ascii=False)}")
    for k, ck in (("row", ecdsl.CTX_ROW), ("target_group", ecdsl.CTX_TARGET_GROUP), ("event", ecdsl.CTX_EVENT), ("repeat", ecdsl.CTX_REPEAT)):
        if ck in c["data"]:
            lines.append(f"    {k}: {json.dumps(c['data'][ck], ensure_ascii=False)}")
    lines.append(f"    data: {json.dumps(data, ensure_ascii=False)}")
    lines.append(f"    # Python: {json.dumps(py, ensure_ascii=False)[:300]}")
    lines.append(f"    # Ruby:   {json.dumps(rb, ensure_ascii=False)[:300]}")
    return "\n".join(lines)


def find_ruby(arg):
    for x in (arg, os.environ.get("EDC_RUBY"), shutil.which("ruby")):
        if x and Path(x).exists():
            return x
    return None


def run_ruby(ruby, args):
    p = subprocess.run([ruby, str(RB_EVAL), *args], capture_output=True, encoding="utf-8")
    if p.returncode != 0:
        raise SystemExit(f"Ruby 版の実行に失敗しました（終了コード {p.returncode}）\n{p.stderr[-2000:]}")
    return [json.loads(x) for x in p.stdout.splitlines() if x.strip()]


def yaml_files():
    return [ROOT / "spec" / "examples" / "sample_study.yaml", *sorted((ROOT / "studies").glob("*/*_spec.yaml")),
            ROOT / "spec" / "tests" / "ecdsl_cases.yaml"]


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    sys.set_int_max_str_digits(0)        # pow(10, 400) などの大きな整数を JSON でやり取りする
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--n", type=int, default=5000)
    ap.add_argument("--seed", type=int, default=20261204)
    ap.add_argument("--ruby")
    ap.add_argument("--save", help="ケースと両方の結果を残すフォルダ")
    ap.add_argument("--show", type=int, default=10, help="表示する不一致の数")
    a = ap.parse_args()
    ruby = find_ruby(a.ruby)
    if not ruby:
        print("Ruby が見つかりません（--ruby か環境変数 EDC_RUBY で指定）")
        return 2

    gen = Gen(random.Random(a.seed))
    cases = [gen.case(i) for i in range(1, a.n + 1)]
    py = [run_py(c) for c in cases]
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "cases.jsonl"
        src.write_text("".join(json.dumps(c, ensure_ascii=False) + "\n" for c in cases), encoding="utf-8")
        rb = {x["id"]: x for x in run_ruby(ruby, [str(src)])}

    stats = {"構文の誤り": 0, "値": 0, "評価の誤り": 0, "run_check": 0}
    bad = []
    for c, p in zip(cases, py):
        r = rb.get(c["id"], {})
        why = compare(p, r)
        if why:
            bad.append((why, c, p, r))
        if "check" in p:
            stats["run_check"] += 1
        elif "ok" not in p["parse"]:
            stats["構文の誤り"] += 1
        elif "ok" in p["value"]:
            stats["値"] += 1
        else:
            stats["評価の誤り"] += 1
    unexpected = sum(1 for p in py for o in (p.get("check"), p.get("parse"), p.get("value"))
                     if o and o.get("error") not in (None, "DslError"))

    print(f"差分テスト: seed {a.seed}、{a.n} ケース（{'・'.join(f'{k} {v}' for k, v in stats.items())}）")
    print(f"  Ruby: {ruby}")
    print(f"  参照実装の想定外の例外: {unexpected} 件")
    print(f"  不一致: {len(bad)} 件")
    for why, c, p, r in bad[:a.show]:
        print(f"\n[不一致: {why}]\n{as_case_yaml(c, p, r)}")

    # spec の YAML の読み込みの一致
    files = yaml_files()
    loaded = {Path(x["path"]).resolve(): x["data"] for x in run_ruby(ruby, ["--yaml", *map(str, files)])}
    ybad = []
    for f in files:
        mine = json.loads(json.dumps(load_spec(f), ensure_ascii=False))
        if not same(mine, loaded.get(f.resolve())):
            ybad.append(f)
    print(f"\nYAML の読み込み（Python の PyYAML と Ruby の Psych）: {len(files)} ファイル、不一致 {len(ybad)} 件")
    for f in ybad:
        print(f"  不一致: {f.relative_to(ROOT)}")

    if a.save:
        out = Path(a.save)
        out.mkdir(parents=True, exist_ok=True)
        with open(out / f"ecdsl_diff_{a.seed}_{a.n}.jsonl", "w", encoding="utf-8", newline="\n") as fh:
            for c, p in zip(cases, py):
                fh.write(json.dumps({"case": c, "python": p, "ruby": rb.get(c["id"])}, ensure_ascii=False) + "\n")
        print(f"保存: {out / f'ecdsl_diff_{a.seed}_{a.n}.jsonl'}")

    ok = not bad and not ybad and unexpected == 0
    print(f"\n結果: {'すべて一致' if ok else '不一致あり'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
