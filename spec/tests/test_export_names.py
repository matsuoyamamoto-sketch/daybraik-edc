"""出力の名前（DS-12 6 章）の検査のテスト

  python spec/tests/test_export_names.py

サンプル試験（spec/examples/sample_study.yaml）と試運転試験（studies/EX-001）をメモリ上で書き換えて確かめる。
名前の検査は構造検証（JSON Schema）に依存しないため、参照の検査（check_refs）だけを呼ぶ。
1. サンプル・試運転試験: 出力の名前のエラーがない。データセット名が DB（export_datasets）と同じ規則で決まる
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
NEEDLES = ("固定の列名", "データセット名", "フォーマット名", "割付の群のコードリスト")


def name_errors(spec):
    r = spec_lint.Report()
    spec_lint.check_refs(spec, r)
    return [e for e in r.errors if any(n in e for n in NEEDLES)]


def group(oid, item, repeating):
    return {"oid": oid, "repeating": repeating,
            "items": [{"oid": item, "label": "架空", "data_type": "text", "length": 10, "not_submitted": True}]}


def m_reserved(s):
    s["forms"][0]["item_groups"][0]["items"][0]["oid"] = "VISIT"


def m_formstat(s):
    s["forms"][0]["item_groups"][0]["items"][0]["oid"] = "FORMSTAT"     # 入力中も含めた出力の入力の状態の列（決定 28）


def m_long(s):
    f = copy.deepcopy(s["forms"][0])
    f.update(oid="LONGFRM", item_groups=[group(f"G{n}", f"X{n}", True) for n in range(1, 11)])
    s["forms"].append(f)


def m_dup(s):
    f = copy.deepcopy(s["forms"][0])
    f.update(oid="AER1", item_groups=[group("G1", "X1", False)])
    s["forms"].append(f)
    ae = next(x for x in s["forms"] if x["oid"] == "AE")
    ae["item_groups"].append(group("AE_X", "AEX", False))     # AE は繰り返さない行も持つ → 繰り返す行は AER1


def m_subjects(s):
    f = copy.deepcopy(s["forms"][0])
    f.update(oid="SUBJECTS", item_groups=[group("G1", "X1", False)])
    s["forms"].append(f)


def m_format(s):
    s["codelists"].append({"oid": "CL." + "A" * 31, "items": [{"code": "Y"}]})


def m_arm(s):
    s["codelists"].append({"oid": "CL.ARM", "name": "群", "data_type": "text", "items": [{"code": "A", "decode": "A 群"}]})


CASES = [
    ("項目 OID が固定の列名", m_reserved, "固定の列名"),
    ("項目 OID が入力の状態の列名", m_formstat, "FORMSTAT）と重なります"),
    ("繰り返す項目グループが多く名前が 8 文字を超える", m_long, "LONGFRR10 が 8 文字"),
    ("フォーム OID と繰り返す行のデータセット名が重なる", m_dup, "AER1 が重なります"),
    ("フォーム OID が症例のデータセット名", m_subjects, "症例のデータセット"),
    ("フォーマット名が 32 文字を超える", m_format, "32 文字"),
    ("コードリスト OID が割付の群のコードリスト（CL.ARM。2026-12-17）", m_arm, "CL.ARM は割付の群のコードリスト"),
]


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    sample, ex001 = load_spec(str(SAMPLE)), load_spec(str(EX001))
    for label, spec in (("サンプル", sample), ("EX-001", ex001)):
        e = name_errors(spec)
        check(f"{label}: 出力の名前のエラーがない", not e, "\n      ".join(e))
    names = [d[0] for d in spec_lint.export_datasets(ex001)]
    check("EX-001: 繰り返す行は <フォーム OID>R<n>、繰り返す行だけのフォームはフォーム OID",
          all(n in names for n in ("TR", "TRR1", "TRR2", "IE", "IER1", "AE", "MH", "EX", "CM")) and "MHR1" not in names
          and "AER1" not in names,     # AE は繰り返しのグループ 1 つだけ（log の Visit のフォーム。DS-05 決定 12）
          ", ".join(names))
    check("フォーマット名: 文字は $、数字で終われば F", spec_lint.export_format_name("CL.SEX", False) == "$CLSEX"
          and spec_lint.export_format_name("CL.ECOG", True) == "CLECOG" and spec_lint.export_format_name("CL.X1", False) == "$CLX1F")

    for name, fn, needle in CASES:
        m = copy.deepcopy(sample)
        fn(m)
        e = name_errors(m)
        check(f"{name}: エラーに「{needle}」", any(needle in x for x in e), "\n      ".join(e) or "（エラーなし）")

    print(f"\n結果: {'すべて合格' if not fails else f'{fails} 件不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
