"""log の Visit のフォームの形（DS-05 決定 12。2026-12-15 のユーザーの決定）の spec の検査のテスト

  python spec/tests/test_log_forms.py

log の Visit のフォームは行ごとに入力完了にするため、繰り返しの項目グループ 1 つだけにする（spec の検査のエラー）。
サンプル試験（spec/examples/sample_study.yaml）と EX-001 をメモリ上で書き換えて確かめる。
1. サンプル 2 つ: エラーがない
2. 誤りの例（1 件ずつ）: 期待するエラーが出る
"""
from __future__ import annotations

import copy
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import spec_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
EX001 = ROOT / "studies" / "EX-001" / "EX-001_spec.yaml"
NEEDLE = "繰り返しの項目グループ 1 つだけ"


def log_errors(spec):
    r = spec_lint.Report()
    spec_lint.check_refs(spec, r)
    return [e for e in r.errors if NEEDLE in e]


def form(s, oid):
    return next(x for x in s["forms"] if x["oid"] == oid)


def log_event(s):
    return next(e for e in s["events"] if e["type"] == "log")


def m_extra_group(s):
    # 有害事象の有無のような繰り返さないグループを足す
    form(s, "AE")["item_groups"].insert(0, {"oid": "AE_YN", "items": [
        {"oid": "AEYN", "label": {"ja": "有害事象の有無"}, "data_type": "text", "length": 1, "not_submitted": True}]})


def m_not_repeating(s):
    form(s, "CM")["item_groups"][0]["repeating"] = False


def m_two_repeating(s):
    g = copy.deepcopy(form(s, "CM")["item_groups"][0])
    g["oid"] = "CM_SUB"
    for it in g["items"]:
        it["oid"] = it["oid"] + "2"
    form(s, "CM")["item_groups"].append(g)


def m_plain_form_in_log(s):
    log_event(s)["forms"].append("DM")


CASES = [
    ("繰り返さないグループ（有害事象の有無）を足す", m_extra_group, "'AE'"),
    ("グループが繰り返しでない", m_not_repeating, "'CM'"),
    ("繰り返しのグループが 2 つ", m_two_repeating, "'CM'"),
    ("繰り返しのない普通のフォームを log の Visit で使う", m_plain_form_in_log, "'DM'"),
]


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    sample = load_spec(str(SAMPLE))
    for label, spec in (("サンプル", sample), ("EX-001", load_spec(str(EX001)))):
        e = log_errors(spec)
        check(f"{label}: log の Visit のフォームの形のエラーがない", not e, "\n      ".join(e))
    for name, fn, needle in CASES:
        m = copy.deepcopy(sample)
        fn(m)
        e = log_errors(m)
        check(f"{name}: エラーに {needle}", any(needle in x for x in e), "\n      ".join(e) or "（エラーなし）")

    print(f"\n結果: {'すべて合格' if not fails else f'{fails} 件不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
