"""spec_lint の YAML の値の検査（Python と Rails で読み込んだ値が変わる書き方）のテスト

  python spec/tests/test_yaml_scalars.py

PyYAML（Python）と Psych（Ruby）は、引用符のない 12:30（60 進数）・1,000（桁区切り）・yEs（大文字と小文字の混じった
真偽値）を違う値に読む（spec/tests/test_ecdsl_diff.py で確かめた）。spec_lint はこれらをエラーにし、引用符を求める。
"""
from __future__ import annotations

import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import spec_lint  # noqa: E402

CASES = [   # (YAML, エラーの数, 説明)
    ("a: 12:30\n", 1, "時刻（60 進数の形）"),
    ("a: 08:30\n", 1, "0 で始まる時刻"),
    ("a: 1:30:00\n", 1, "時分秒"),
    ("a: 1,000\n", 1, "桁区切りの数"),
    ("a: 1,000.5\n", 1, "桁区切りの小数"),
    ("a: yEs\n", 1, "大文字と小文字の混じった真偽値"),
    ("a: nULL\n", 1, "大文字と小文字の混じった null"),
    ("12:30: x\n", 1, "キーも調べる"),
    ("a: [08:30, '08:30', \"1,000\"]\n", 1, "リストの中（引用符のあるものは除く）"),
    ("a: {ja: 08:30}\n", 1, "1 行形式の辞書の中"),
    ("a: '12:30'\n", 0, "一重引用符で囲めばよい"),
    ("a: \"1,000\"\n", 0, "二重引用符で囲めばよい"),
    ("a: {ja: 1,000 mg 以上}\n", 0, "文の中のカンマは対象外"),
    ("a: Yes\nb: NULL\nc: true\nd: off\n", 0, "PyYAML と Psych で同じ真偽値・null"),
    ("a: 2027-01-05\nb: 1_000\nc: 1.5\nd: 0x10\n", 0, "日付・下線の数・小数・16 進"),
    ("a: |\n  12:30\n", 0, "ブロックの文字列"),
]


def lint_text(text: str) -> list[str]:
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "x.yaml"
        p.write_text(text, encoding="utf-8")
        r = spec_lint.Report()
        spec_lint.check_yaml_scalars(p, r)
        return r.errors


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    ok_all = True
    for text, n, label in CASES:
        errs = lint_text(text)
        ok = len(errs) == n
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  {label}" + ("" if ok else f"  期待 {n} 件 / 実際 {errs}"))
    for spec in [ROOT / "spec" / "examples" / "sample_study.yaml", *sorted((ROOT / "studies").glob("*/*_spec.yaml"))]:
        errs = lint_text(spec.read_text(encoding="utf-8"))
        ok = not errs
        ok_all &= ok
        print(f"{'OK' if ok else 'NG'}  {spec.relative_to(ROOT)} に該当なし" + ("" if ok else f"  {errs[:3]}"))
    print(f"\n結果: {'すべて合格' if ok_all else '不合格あり'}")
    return 0 if ok_all else 1


if __name__ == "__main__":
    sys.exit(main())
