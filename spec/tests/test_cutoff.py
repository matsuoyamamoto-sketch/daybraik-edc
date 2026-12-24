"""カットオフ（DS-12 決定 24）の spec の検査のテスト

  python spec/tests/test_cutoff.py

サンプル試験（spec/examples/sample_study.yaml）をメモリ上で書き換えて確かめる。
1. サンプル: カットオフのエラーがない（基準の日付・終了の日付の例を持つ）。スキーマにも合う
2. 正しい例: 同じデータセットに日付が 2 つ（身長・体重の測定日と、対応する項目の items）
3. 誤りの例（1 件ずつ）: 期待するエラーが出る（スキーマの誤りは JSON Schema で）
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

import jsonschema

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import spec_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))
NEEDLES = ("cutoff", "基準の日付", "固定の列名")


def item(s, key):
    fo, io = key.split(".")
    f = next(x for x in s["forms"] if x["oid"] == fo)
    return next(it for g in f["item_groups"] for it in g["items"] if it["oid"] == io)


def form(s, oid):
    return next(x for x in s["forms"] if x["oid"] == oid)


def cutoff_errors(spec):
    r = spec_lint.Report()
    spec_lint.check_refs(spec, r)
    return [e for e in r.errors if any(n in e for n in NEEDLES)]


def schema_errors(spec):
    return [e.message for e in jsonschema.Draft202012Validator(SCHEMA).iter_errors(spec)]


def two_dates(s):
    """身長と体重を別の日に測るバイタル（1 つのデータセットに基準の日付が 2 つ）"""
    vs = form(s, "VS")
    vs["item_groups"][0]["items"] += [
        {"oid": "HTDAT", "label": {"ja": "身長の測定日"}, "data_type": "date", "not_submitted": True,
         "cutoff_date": {"items": ["HEIGHT"]}},
        {"oid": "HEIGHT", "label": {"ja": "身長"}, "data_type": "float", "not_submitted": True},
    ]


def m_type(s):
    item(s, "DM.SEX")["cutoff_date"] = True


def m_end_type(s):
    item(s, "DM.SEX")["cutoff_end"] = True


def m_two_defaults(s):
    item(s, "VS.SYSBP").pop("sdtm")
    vs = form(s, "VS")
    vs["item_groups"][0]["items"].append({"oid": "VSDAT2", "label": {"ja": "測定日 2"}, "data_type": "date",
                                          "not_submitted": True, "cutoff_date": True})


def m_both(s):
    item(s, "AE.AEENDAT")["cutoff_date"] = True


def m_items_self(s):
    two_dates(s)
    item(s, "VS.HTDAT")["cutoff_date"] = {"items": ["HTDAT"]}


def m_items_other_dataset(s):
    two_dates(s)
    item(s, "VS.HTDAT")["cutoff_date"] = {"items": ["AETERM"]}


def m_items_date(s):
    two_dates(s)
    item(s, "VS.HTDAT")["cutoff_date"] = {"items": ["VSDAT"]}


def m_items_twice(s):
    two_dates(s)
    form(s, "VS")["item_groups"][0]["items"].append(
        {"oid": "WTDAT", "label": {"ja": "体重の測定日"}, "data_type": "date", "not_submitted": True,
         "cutoff_date": {"items": ["HEIGHT"]}})


def m_set_missing(s):
    item(s, "AE.AEENDAT")["cutoff_end"] = {"set": {"CMONGO": "Y"}}


def m_set_self(s):
    item(s, "AE.AEENDAT")["cutoff_end"] = {"set": {"AEENDAT": "Y"}}


def m_set_code(s):
    item(s, "AE.AEENDAT")["cutoff_end"] = {"set": {"AEONGO": "U"}}


def m_set_integer(s):
    item(s, "AE.AEENDAT")["cutoff_end"] = {"set": {"AETOXGR": 9}}


def m_set_date(s):
    item(s, "AE.AEENDAT")["cutoff_end"] = {"set": {"AESTDAT": "2026-01-01"}}


def vs_end(s, target, value):
    form(s, "VS")["item_groups"][0]["items"] += [
        {"oid": "VSTIM", "label": {"ja": "測定時刻"}, "data_type": "time", "not_submitted": True},
        {"oid": "VSENDAT", "label": {"ja": "終了日"}, "data_type": "date", "not_submitted": True,
         "cutoff_end": {"set": {target: value}}},
    ]


def m_set_time(s):
    vs_end(s, "VSTIM", "08:00")


def m_set_float(s):
    vs_end(s, "WEIGHT", "abc")


def m_set_length(s):
    item(s, "AE.AEENDAT")["cutoff_end"] = {"set": {"AETERM": "X" * 201}}


def m_set_derived(s):
    item(s, "IC.DSSTDAT").pop("cutoff_date")
    form(s, "DM")["item_groups"][0]["items"].append(
        {"oid": "ENDDAT", "label": {"ja": "終了日"}, "data_type": "date", "not_submitted": True, "cutoff_end": {"set": {"AGE": 1}}})


def m_reserved(s):
    item(s, "DM.SEX")["oid"] = "CUTONGO"


CASES = [
    ("日付でない項目に基準の日付", m_type, "cutoff_date は日付の項目"),
    ("日付でない項目に終了の日付", m_end_type, "cutoff_end は日付の項目"),
    ("データセットの基準の日付が 2 つ", m_two_defaults, "が 2 個あります"),
    ("基準の日付と終了の日付の両方", m_both, "両方は指定できません"),
    ("items に自分", m_items_self, "項目自身は書けません"),
    ("items に別のデータセットの項目", m_items_other_dataset, "'AETERM' が同じデータセット（VS）にありません"),
    ("items に別の基準の日付", m_items_date, "'VSDAT' は別の基準の日付"),
    ("items が 2 つの基準の日付に", m_items_twice, "2 つの基準の日付（HTDAT・WTDAT）"),
    ("set に別のデータセットの項目", m_set_missing, "'CMONGO' が同じデータセット（AE）にありません"),
    ("set に終了の日付自身", m_set_self, "終了の日付自身は書けません"),
    ("set の値がコードにない", m_set_code, "'AEONGO' の値 U がコードリスト CL.NY"),
    ("set の値がコードにない（整数のコードリスト）", m_set_integer, "'AETOXGR' の値 9 がコードリスト CL.GRADE"),
    ("set に日付の項目", m_set_date, "'AESTDAT' はカットオフの日付の項目"),
    ("set に時刻の項目", m_set_time, "'VSTIM' は日付・時刻の項目"),
    ("set の値が数でない", m_set_float, "'WEIGHT' の値 abc が数ではありません"),
    ("set の文字が長い", m_set_length, "'AETERM' の値が桁数 200 を超えます"),
    ("set に自動計算の項目", m_set_derived, "'AGE' は自動計算の項目"),
    ("項目 OID がカットオフの列名", m_reserved, "CUTONGO・CUTITEMS"),
]

SCHEMA_CASES = [
    ("基準の日付が false", lambda s: item(s, "VS.VSDAT").update(cutoff_date=False)),
    ("items が空", lambda s: item(s, "VS.VSDAT").update(cutoff_date={"items": []})),
    ("set の値が真偽", lambda s: item(s, "AE.AEENDAT").update(cutoff_end={"set": {"AEONGO": True}})),
    ("終了の日付に知らない属性", lambda s: item(s, "AE.AEENDAT").update(cutoff_end={"value": "Y"})),
]


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    sample = load_spec(str(SAMPLE))
    e = cutoff_errors(sample) + schema_errors(sample)
    check("サンプル: カットオフのエラーがなく、スキーマに合う", not e, "\n      ".join(e))
    marks = [(f["oid"], it["oid"]) for f in sample["forms"] for g in f["item_groups"] for it in g["items"] if it.get("cutoff_date")]
    check("サンプル: 基準の日付は IC・VS・ECOG・DSEOT・DSEOS・SURV・AE・CM",
          [m[0] for m in marks] == ["IC", "VS", "ECOG", "DSEOT", "DSEOS", "SURV", "AE", "CM"], str(marks))
    check("サンプル: 有害事象の転帰日は継続中 = はいに置き換える",
          item(sample, "AE.AEENDAT").get("cutoff_end") == {"set": {"AEONGO": "Y"}})

    ok = copy.deepcopy(sample)
    two_dates(ok)
    e = cutoff_errors(ok) + schema_errors(ok)
    check("正しい例: 1 つのデータセットに基準の日付が 2 つ（items で対応を書く）", not e, "\n      ".join(e))

    for name, fn, needle in CASES:
        m = copy.deepcopy(sample)
        fn(m)
        e = cutoff_errors(m)
        check(f"{name}: エラーに「{needle}」", any(needle in x for x in e), "\n      ".join(e) or "（エラーなし）")

    for name, fn in SCHEMA_CASES:
        m = copy.deepcopy(sample)
        fn(m)
        check(f"スキーマ: {name}", bool(schema_errors(m)))

    print(f"\n結果: {'すべて合格' if not fails else f'{fails} 件不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
