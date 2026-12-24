"""ai_view（AI に返す値の変換）のテストベクトルを実行する。

    python mcp/tests/test_ai_view.py
"""
import datetime as dt
import sys
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "tools"))
from ai_view import check_query_text, resolve_anchor, to_ai  # noqa: E402


def main():
    doc = yaml.safe_load((HERE / "ai_view_cases.yaml").read_text(encoding="utf-8"))
    ok_all, n = True, 0
    for c in doc["anchor_cases"]:
        n += 1
        a, basis = resolve_anchor(c["study_ai"], c["has_randomization"], c["values"])
        got = {"anchor": a.isoformat() if a else None, "basis": basis}
        ok = got == c["expect"]
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  起点: {c['name']}" + ("" if ok else f"  期待 {c['expect']} / 実際 {got}"))
    for c in doc["value_cases"]:
        n += 1
        anchor = dt.date.fromisoformat(c["anchor"]) if c.get("anchor") else None
        try:
            got = to_ai(c["value"], c["item"], doc["codelists"], anchor, c.get("lang", "ja"), c.get("state", "value"))
        except Exception as e:  # noqa: BLE001
            got = f"例外: {e}"
        ok = got == c["expect"]
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  値: {c['name']}" + ("" if ok else f"  期待 {c['expect']} / 実際 {got}"))
    for c in doc.get("query_text_cases", []):
        n += 1
        got = check_query_text(c["text"], c["blinded"], c.get("arm_terms"))
        ok = got == c["expect"]
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  クエリ文: {c['name']}" + ("" if ok else f"  期待 {c['expect']} / 実際 {got}"))
    print(f"\n{n} ケース  結果:", "すべて合格" if ok_all else "不合格あり")
    sys.exit(0 if ok_all else 1)


if __name__ == "__main__":
    main()
