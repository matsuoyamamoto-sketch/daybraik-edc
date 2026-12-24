"""EC-DSL の共通テストケース（spec/tests/ecdsl_cases.yaml）を Python の参照実装で確かめる

  python spec/tests/test_ecdsl_cases.py

同じケースを Ruby 版でも流す（ruby spec/ruby/test_ecdsl.rb）。値は型まで比べる（3 と 3.0、1 と True、0.0 と -0.0 は違う）。
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import ecdsl  # noqa: E402
from specio import load_spec  # noqa: E402

CASES = ROOT / "spec" / "tests" / "ecdsl_cases.yaml"


def same(a, b) -> bool:
    """型まで同じ値か（float は符号付きのゼロと NaN も区別して比べる）"""
    if type(a) is not type(b):
        return False
    if isinstance(a, float):
        if math.isnan(a) or math.isnan(b):
            return math.isnan(a) and math.isnan(b)
        return a == b and math.copysign(1.0, a) == math.copysign(1.0, b)
    if isinstance(a, list):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    return a == b


def context(doc: dict, case: dict) -> dict:
    """spec_lint のテストと同じ組み立ての評価の文脈"""
    data = dict(case.get("data") or {})
    data[ecdsl.CTX_GROUPS] = doc.get("groups") or {}
    if "row" in case:
        data[ecdsl.CTX_ROW] = case["row"]
        data[ecdsl.CTX_TARGET_GROUP] = case.get("target_group")
    if "event" in case:
        data[ecdsl.CTX_EVENT] = case["event"]
        data[ecdsl.CTX_REPEAT] = case.get("repeat", 1)
        data[ecdsl.CTX_WINDOWS] = doc.get("windows") or {}
    return data


def run_case(doc: dict, case: dict):
    """(合否, 期待, 実際) を返す"""
    data = context(doc, case)
    if "check" in case:
        got = ecdsl.run_check(case["check"].get("condition"), case["check"]["assert"], data)
        return got == case["expect_check"], case["expect_check"], got
    try:
        node, refs = ecdsl.parse(case["expr"])
    except ecdsl.DslError as e:
        if "parse_error" in case:
            return str(e) == case["parse_error"], case["parse_error"], str(e)
        return False, case.get("expect"), f"構文の誤り: {e}"
    if "parse_error" in case:
        return False, case["parse_error"], "構文は正しい"
    if "refs" in case:
        return refs == case["refs"] and ecdsl.refs_of(node) == case["refs"], case["refs"], refs
    try:
        got = ecdsl.evaluate(node, data)
    except ecdsl.DslError as e:
        return bool(case.get("expect_error")), case.get("expect", "値"), f"誤り: {e}"
    if case.get("expect_error"):
        return False, "誤り", got
    return same(got, case["expect"]), case["expect"], got


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    doc = load_spec(CASES)
    ok_all, n = True, 0
    for case in doc["cases"]:
        n += 1
        ok, expect, got = run_case(doc, case)
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  {case['name']}" + ("" if ok else f"  期待 {expect!r} / 実際 {got!r}"))
    print(f"\n{n} ケース  結果: {'すべて合格' if ok_all else '不合格あり'}")
    return 0 if ok_all else 1


if __name__ == "__main__":
    sys.exit(main())
