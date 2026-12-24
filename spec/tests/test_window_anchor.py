"""Visit の予定の起点（events[].window.anchor。DS-05 決定 14・7.2。2026-12-15 のユーザーの決定）の spec の検査のテスト

  python spec/tests/test_window_anchor.py

window.anchor には起点の日付（SYS.RANDDT 割付日・SYS.ENRLDT 登録日・date 型の項目）を書く。項目は繰り返さない 1 つの Visit
（log・unscheduled を除く）のフォームの、繰り返さない項目グループの date 型の項目に限る。
サンプル試験（spec/examples/sample_study.yaml）と EX-001 をメモリ上で書き換えて確かめる（Python 版と Ruby 版の一致は
test_speclint_diff.py が確かめる）。
1. サンプル 2 つ: 起点のエラーがない
2. 誤りの例（1 件ずつ）: 期待するエラー・警告が出る
3. 正しい例: 登録日・別の Visit の日付の項目はエラーも警告もない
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


def lint(spec):
    r = spec_lint.Report()
    ix = spec_lint.check_refs(spec, r)
    spec_lint.check_edit_checks(spec, ix, r)
    return r


def anchor_msgs(r, level):
    lines = r.errors if level == "error" else r.warnings
    return [x for x in lines if "anchor" in x or "起点" in x or "SYS.RANDDT" in x]


def event(s, oid):
    return next(e for e in s["events"] if e["oid"] == oid)


def set_anchor(oid, anchor):
    return lambda s: event(s, oid)["window"].update(anchor=anchor)


def m_retired_anchor(s):
    # 起点の項目（治療終了日）を使用終了にする（版の更新で残る症例の値は使うが、新しい症例では予定が出ない）
    form = next(f for f in s["forms"] if f["oid"] == "DSEOT")
    item = next(i for g in form["item_groups"] for i in g["items"] if i["oid"] == "DSSTDAT")
    item["retired"] = {"protocol_version": "2.0", "reason": "架空の版の更新"}


def m_two_visits(s):
    # 起点の項目のフォームを 2 つの Visit で使う（どの回の値か決まらない）
    event(s, "W4")["forms"].append("DSEOT")


def m_repeating_visit(s):
    event(s, "EOT")["repeating"] = True


def m_log_visit(s):
    # 起点の項目のフォームを log の Visit だけで使う
    event(s, "EOT")["forms"].remove("DSEOT")
    next(e for e in s["events"] if e["type"] == "log")["forms"].append("DSEOT")


def m_no_randomization(s):
    s.pop("randomization")
    s["edit_checks"] = [ec for ec in s["edit_checks"] if "SYS.RANDDT" not in ec["assert"] + ec.get("condition", "")]
    s["study"].get("ai", {}).pop("reference_date", None)
    s["study"].get("ai", {}).pop("reference_fallback", None)


ERRORS = [
    ("起点が存在しない", set_anchor("W4", "NOPE.NOPE"), "window.anchor 'NOPE.NOPE' が存在しません"),
    ("起点が Visit", set_anchor("W4", "RAND"), "window.anchor 'RAND' は Visit です"),
    ("知らないシステム値", set_anchor("W4", "SYS.NOPE"), "window.anchor のシステム値 'SYS.NOPE' はありません"),
    ("日付型でない項目", set_anchor("W4", "DM.SEX"), "window.anchor は date 型の項目にしてください"),
    ("部分日付の項目", set_anchor("W4", "AE.AESTDAT"), "window.anchor は date 型の項目にしてください"),
    ("繰り返しの項目グループの項目", set_anchor("W4", "AE.AESTDAT"), "繰り返しの項目グループの項目は使えません"),
    ("log の Visit のフォームの項目", set_anchor("W4", "AE.AESTDAT"), "繰り返さない 1 つの Visit（log・unscheduled を除く）だけで使ってください"),
    ("起点のフォームを 2 つの Visit で使う", m_two_visits, "（今: W4, EOT）"),
    ("起点のフォームの Visit が繰り返す", m_repeating_visit, "window.anchor のフォーム 'DSEOT' は、繰り返さない 1 つの Visit"),
    ("起点のフォームを log の Visit だけで使う", m_log_visit, "window.anchor のフォーム 'DSEOT' は、繰り返さない 1 つの Visit"),
    ("割付のない試験の SYS.RANDDT", m_no_randomization, "window.anchor の SYS.RANDDT（割付日）は randomization のある試験でだけ使えます"),
]

WARNINGS = [
    ("自分の Visit のフォームの項目", lambda s: event(s, "EOT").update(window={"anchor": "DSEOT.DSSTDAT", "target_day": 1}),
     "window.anchor 'DSEOT.DSSTDAT' がこの Visit のフォームの項目です"),
    ("使用終了の起点の項目", m_retired_anchor, "ウィンドウの起点 'DSEOT.DSSTDAT' が使用終了の項目です"),
]

CLEAN = [
    ("登録日", set_anchor("W4", "SYS.ENRLDT")),
    ("別の Visit の日付の項目（同意取得日）", set_anchor("W4", "IC.DSSTDAT")),
]


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    sample = load_spec(str(SAMPLE))
    for label, spec in (("サンプル", sample), ("EX-001", load_spec(str(EX001)))):
        r = lint(spec)
        e = anchor_msgs(r, "error")
        check(f"{label}: 起点のエラーがない", not e, "\n      ".join(e))
    for name, fn, needle in ERRORS:
        m = copy.deepcopy(sample)
        fn(m)
        e = anchor_msgs(lint(m), "error")
        check(f"{name}: エラーに「{needle}」", any(needle in x for x in e), "\n      ".join(e) or "（エラーなし）")
    for name, fn, needle in WARNINGS:
        m = copy.deepcopy(sample)
        fn(m)
        r = lint(m)
        e, w = anchor_msgs(r, "error"), anchor_msgs(r, "warning")
        check(f"{name}: 警告に「{needle}」（エラーではない）", any(needle in x for x in w) and not e,
              "\n      ".join(e + w) or "（警告なし）")
    for name, fn in CLEAN:
        m = copy.deepcopy(sample)
        fn(m)
        r = lint(m)
        msgs = anchor_msgs(r, "error") + anchor_msgs(r, "warning")
        check(f"{name}: 起点のエラーも警告もない", not msgs, "\n      ".join(msgs))

    print(f"\n結果: {'すべて合格' if not fails else f'{fails} 件不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
