"""項目 OID の命名ルール（spec ガイド 4.1。2026-12-14 のユーザーの決定）の spec の検査のテスト

  python spec/tests/test_naming.py

サンプル試験（spec/examples/sample_study.yaml）と EX-001 をメモリ上で書き換えて確かめる。
1. サンプル 2 つ: 命名の警告が 0 件。項目 OID が 32 文字までスキーマに合う
2. 誤りの例（1 件ずつ）: 期待する警告が出る（エラーにはしない）。32 文字を超える OID はスキーマの誤り
3. 正しい例: 固有の項目のドメイン＋語幹、2 つ目の domains で始まる名前、標準の名前の cdash、32 文字の OID は警告なし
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
EX001 = ROOT / "studies" / "EX-001" / "EX-001_spec.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))
NEEDLE = "spec ガイド 4.1"


def item(s, key):
    fo, io = key.split(".")
    f = next(x for x in s["forms"] if x["oid"] == fo)
    return next(it for g in f["item_groups"] for it in g["items"] if it["oid"] == io)


def form(s, oid):
    return next(x for x in s["forms"] if x["oid"] == oid)


def naming(spec):
    """(警告, エラー)。命名の警告だけ"""
    r = spec_lint.Report()
    spec_lint.check_refs(spec, r)
    return [w for w in r.warnings if NEEDLE in w], r.errors


def schema_errors(spec):
    return [e.message for e in jsonschema.Draft202012Validator(SCHEMA).iter_errors(spec)]


def add(s, fo, it):
    form(s, fo)["item_groups"][0]["items"].append({"label": {"ja": "追加"}, "not_submitted": True, **it})


def m_cdash_mismatch(s):
    item(s, "VS.SYSBP")["cdash"] = "DIABP"


def m_prefix(s):
    add(s, "AE", {"oid": "IRRFL", "data_type": "text", "length": 20})


def m_no_cdash(s):
    item(s, "DM.AGE").pop("cdash")


def m_date_suffix(s):
    add(s, "AE", {"oid": "AEIRRDT", "data_type": "date"})


def m_partial_suffix(s):
    add(s, "CM", {"oid": "CMLAST", "data_type": "partial_date"})


def m_time_suffix(s):
    add(s, "VS", {"oid": "VSTIME", "data_type": "time"})


def m_cdash_date_suffix(s):
    add(s, "VS", {"oid": "VSDTC", "cdash": "VSDTC", "data_type": "date"})


CASES = [
    ("cdash と OID の食い違い", m_cdash_mismatch, "項目 OID が cdash の名前 DIABP と違います"),
    ("固有の項目がドメインで始まらない", m_prefix, "domains（AE）のどれでも始まりません"),
    ("標準の名前に cdash がない", m_no_cdash, "domains（DM）のどれでも始まりません"),
    ("日付が DAT で終わらない", m_date_suffix, "日付の項目の OID は DAT で終えます"),
    ("日付不明を許す日付が DAT で終わらない", m_partial_suffix, "日付の項目の OID は DAT で終えます"),
    ("時刻が TIM で終わらない", m_time_suffix, "時刻の項目の OID は TIM で終えます"),
    ("cdash のある日付も DAT で終える", m_cdash_date_suffix, "日付の項目の OID は DAT で終えます"),
]


def ok_custom(s):
    add(s, "AE", {"oid": "AEIRRDAT", "data_type": "date"})          # ドメイン＋語幹＋DAT
    add(s, "IC", {"oid": "DMICTIM", "data_type": "time"})           # 2 つ目の domains（DM）で始める・TIM
    add(s, "VS", {"oid": "HEIGHT", "cdash": "HEIGHT", "data_type": "float"})   # CT の検査コード
    form(s, "SURV").pop("domains")                                   # domains のないフォームは頭を確かめない
    add(s, "SURV", {"oid": "LSTALVDAT", "data_type": "date"})
    add(s, "CM", {"oid": "CM" + "X" * 30, "data_type": "text", "length": 20})   # 32 文字


def m_too_long(s):
    add(s, "CM", {"oid": "CM" + "X" * 31, "data_type": "text", "length": 20})   # 33 文字


def m_cdash_too_long(s):
    item(s, "VS.SYSBP")["cdash"] = "S" + "X" * 32


def m_protocol_sha(s):
    s["study"]["protocol"]["sha256"] = "ABC"


SCHEMA_CASES = [
    ("項目 OID が 33 文字", m_too_long),
    ("cdash が 33 文字", m_cdash_too_long),
    ("原本の SHA-256 の形", m_protocol_sha),
]


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    for label, path in (("sample_study", SAMPLE), ("EX-001", EX001)):
        spec = load_spec(str(path))
        w, e = naming(spec)
        e += schema_errors(spec)
        check(f"{label}: 命名の警告 0 件・エラーなし・スキーマに合う", not w and not e, "\n      ".join(w + e))

    sample = load_spec(str(SAMPLE))
    check("サンプル: ECOG PS は CT の検査コード ECOG101（cdash 付き）、評価日は RSDAT",
          item(sample, "ECOG.ECOG101").get("cdash") == "ECOG101" and item(sample, "ECOG.RSDAT")["data_type"] == "date")

    for label, m, needle in CASES:
        s = copy.deepcopy(sample)
        m(s)
        w, e = naming(s)
        check(f"警告: {label}", len(w) == 1 and needle in w[0] and not e, f"警告 {w} / エラー {e}")

    s = copy.deepcopy(sample)
    ok_custom(s)
    w, e = naming(s)
    e += schema_errors(s)
    check("正しい例: ドメイン＋語幹・2 つ目の domains・cdash・domains なし・32 文字", not w and not e, "\n      ".join(w + e))

    for label, m in SCHEMA_CASES:
        s = copy.deepcopy(sample)
        m(s)
        e = schema_errors(s)
        check(f"スキーマ: {label}", len(e) == 1 and "does not match" in e[0], str(e))

    print(f"\n結果: {'すべて合格' if not fails else f'{fails} 件が不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
