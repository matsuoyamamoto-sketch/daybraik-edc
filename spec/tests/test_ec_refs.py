"""エディットチェックの参照の解決（DS-06 4.2）の lint のテスト

  python spec/tests/test_ec_refs.py

@ のない別フォームの参照が、評価中の Visit によって決まらないときに警告が出ることを、
サンプル試験（spec/examples/sample_study.yaml）をメモリ上で書き換えて確かめる。
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import spec_lint  # noqa: E402
from specio import index, load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))
MARK = "値が決まらず"


def lint(spec):
    r = spec_lint.Report()
    spec_lint.check_schema(spec, SCHEMA, r)
    if not r.errors:
        ix = spec_lint.check_refs(spec, r)
        spec_lint.check_edit_checks(spec, ix, r)
    return r


def first_item(spec, form):
    f = index(spec)["forms"][form]
    return f"{form}.{f['item_groups'][0]['items'][0]['oid']}"


def with_check(base, target, assertion):
    spec = copy.deepcopy(base)
    spec["edit_checks"].append({"oid": "EC.ZZ.901", "target": target, "assert": assertion,
                                "message": {"ja": "架空の確認文"}})
    return spec


def main():
    base = load_spec(SAMPLE)
    surv, ecog = first_item(base, "SURV"), first_item(base, "ECOG")
    cases = [
        ("サンプルのままでは警告なし", base, False),
        ("追跡（FU）で、FU にない VS を @ なしで参照 → 警告",
         with_check(base, surv, f"is_present(VS.WEIGHT) or is_present({surv})"), True),
        ("同じ参照に @SCR を付ければ警告なし",
         with_check(base, surv, f"is_present(VS.WEIGHT@SCR) or is_present({surv})"), False),
        ("1 つの繰り返しでないイベントだけのフォーム（DM）の参照は警告なし",
         with_check(base, "AE.AESTDAT", "AE.AESTDAT >= DM.BRTHDAT"), False),
        ("一部の Visit（RAND）にないフォーム（ECOG）の参照 → 警告",
         with_check(base, "VS.SYSBP", f"is_present({ecog}) or VS.SYSBP > 0"), True),
        ("繰り返しイベントだけのフォーム（SURV）の参照 → 警告",
         with_check(base, "AE.AESTDAT", f"is_present({surv}) or is_present(AE.AESTDAT)"), True),
    ]
    ok_all = True
    for name, spec, expect in cases:
        r = lint(spec)
        warned = any(MARK in w for w in r.warnings)
        ok = not r.errors and warned == expect
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  {name}" + ("" if ok else f"  エラー {r.errors} / 警告 {[w for w in r.warnings if MARK in w]}"))
    rand = lint(cases[4][1])
    ok = any(MARK in w and "RAND" in w for w in rand.warnings)
    ok_all &= ok
    print(f"{'OK' if ok else 'NG'}  警告は値が決まらない Visit（RAND）を示す")
    print("\n結果:", "すべて合格" if ok_all else "不合格あり")
    return 0 if ok_all else 1


if __name__ == "__main__":
    sys.exit(main())
