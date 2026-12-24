"""CRF 仕様書（Excel）の差分テスト: Python の参照実装（spec_to_xlsx.py）と Ruby 版（web/lib/edc_spec/crf_spec_sheet.rb）の
結果の一致（DS-03 決定 11）

  python spec/tests/test_crf_spec_sheet_diff.py [--ruby <ruby の実行ファイル>] [--keep <フォルダ>]

1. 見本の spec（spec/examples/sample_study.yaml、studies/EX-001）と、それを書き換えた spec（正しい使用終了・特殊文字・
   表型のグループ・数の表記など）で比べる。
2. シートの名前と順番、全セルの値（空の文字列と空のセルは同じとみなす）、AI の行の色、レビュー欄の選択肢、
   固定する位置、フィルターの範囲、列幅、結合したセル、ページ設定（紙・向き・幅と高さのページ数・ページの順・余白・
   左右の中央）、繰り返す行と列、下の欄が一致すること（表紙とページ設定は 2026-12-13 のユーザーの選択）。
3. EDC の CRF 見本・aCRF は入力画面の部品で描く（2026-12-13 のユーザーの決定）ため、紙の CRF（crf_render.py）は比べない。
Ruby は --ruby、環境変数 EDC_RUBY、PATH の順で探す。web/Gemfile の gem（caxlsx・json_schemer）を使う。
"""
from __future__ import annotations

import argparse
import copy
import datetime as dt
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from openpyxl import load_workbook

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
sys.path.insert(0, str(ROOT / "spec" / "tests"))
import spec_lint  # noqa: E402
import spec_to_xlsx  # noqa: E402
from specio import index, load_spec  # noqa: E402

import test_cohort_rand  # noqa: E402
import test_rerand  # noqa: E402
import test_retired  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
EX001 = ROOT / "studies" / "EX-001" / "EX-001_spec.yaml"
RB = ROOT / "web" / "bin" / "crf_spec_sheet"
AT = dt.datetime(2026, 12, 13, 9, 30)
AT_TEXT = AT.strftime("%Y-%m-%d %H:%M")


class _FixedNow:
    """出力日時を固定する（spec_to_xlsx の dt.datetime.now() の代わり）"""

    class datetime:  # noqa: N801
        @staticmethod
        def now():
            return AT


spec_to_xlsx.dt = _FixedNow


# ---------------------------------------------------------------- 書き換えの例
def item(s, ref):
    return index(s)["items"][ref][2]


def special_chars(s):
    """特殊文字（& < > " '）と、式と読まれる先頭の文字"""
    s["study"]["protocol"]["number"] = 'P-"01"</style><b>&\'x\''
    s["study"]["name"] = {"ja": "試験 <A> & \"B\" 'C'", "en": "Study <A> & \"B\""}
    it = item(s, "AE.AETERM")
    it["label"] = {"ja": "事象名 <br> & \"引用\"", "en": "Term <br>"}
    it["help"] = {"ja": "例: 'headache' & <発熱>", "en": "e.g. <fever>"}
    s["forms"][0]["instructions"] = {"ja": "注意 <b>太字</b> & 'x'", "en": "Note <b>"}
    return s


def tables_and_numbers(s):
    """表型のグループ（見本の行数・短い欄と長い欄）・数の表記（小数・指数・負の値）・注釈の固定値・単位"""
    for f in s["forms"]:
        for g in f["item_groups"]:
            if g.get("repeating"):
                g["layout"] = "table"
                g["sample_rows"] = 2
    for f in s["forms"]:
        for g in f["item_groups"]:
            for it in g["items"]:
                if it["data_type"] == "float":
                    it["range"] = {"min": -0.5, "max": 123.25}
                    it["significant_digits"] = 2
                elif it["data_type"] == "integer":
                    it["range"] = {"min": 1e-05, "max": 1.5e3}
                elif it["data_type"] == "text" and "control" not in it:
                    it["length"] = 8
    it = item(s, "DM.SEX")
    it.setdefault("sdtm", [{"domain": "DM", "variable": "SEX"}])[0]["fixed"] = {"DMXX": 1.0, "DMYY": "a<b"}
    return s


def controls(s):
    """選択の入力方式（ドロップダウン・1 つのチェック・縦並び）とテキストエリア"""
    seen = set()
    for f in s["forms"]:
        for g in f["item_groups"]:
            for it in g["items"]:
                dt_ = it["data_type"]
                if dt_ == "single_choice" and "dropdown" not in seen:
                    it["control"] = "dropdown"
                    seen.add("dropdown")
                elif dt_ == "single_choice" and "checkbox" not in seen:
                    it["control"] = "checkbox"
                    seen.add("checkbox")
                elif dt_ == "text" and "textarea" not in seen:
                    it["control"] = "textarea"
                    seen.add("textarea")
    return s


def specs():
    out = [("sample", load_spec(str(SAMPLE)))]
    if EX001.exists():
        out.append(("EX-001", load_spec(str(EX001))))
    base = load_spec(str(SAMPLE))
    out.append(("正しい使用終了", test_retired.amended(copy.deepcopy(base))))
    out.append(("特殊文字", special_chars(copy.deepcopy(base))))
    out.append(("表型と数", tables_and_numbers(copy.deepcopy(base))))
    out.append(("入力方式", controls(copy.deepcopy(base))))
    out.append(("群ごとの割付", test_cohort_rand.cohort(copy.deepcopy(base))))
    out.append(("再割付", test_rerand.rerand(copy.deepcopy(base))))
    return out


# ---------------------------------------------------------------- 比べる
def find_ruby(arg):
    for c in (arg, os.environ.get("EDC_RUBY"), shutil.which("ruby")):
        if c:
            return c
    raise SystemExit("ruby が見つかりません（--ruby か環境変数 EDC_RUBY で指定）")


def run_rb(ruby, *args) -> bytes:
    p = subprocess.run([ruby, str(RB), *map(str, args)], cwd=ROOT / "web", capture_output=True, timeout=600)
    if p.returncode != 0:
        raise RuntimeError(p.stderr.decode("utf-8", "replace"))
    return p.stdout


def write_yaml(spec, path: Path):
    import yaml

    class NoAlias(yaml.SafeDumper):  # Ruby 版は別名（アンカー）を読まない
        def ignore_aliases(self, data):
            return True

    path.write_text(yaml.dump(spec, Dumper=NoAlias, allow_unicode=True, sort_keys=False), encoding="utf-8")


def lint_for_sheet(spec):
    import json
    schema = json.loads(spec_lint.DEFAULT_SCHEMA.read_text(encoding="utf-8"))
    rep = spec_lint.Report()
    spec_lint.check_schema(spec, schema, rep)
    ix = spec_lint.check_refs(spec, rep)
    spec_lint.check_edit_checks(spec, ix, rep)
    spec_lint.check_randomization(spec, ix, rep)
    spec_lint.check_signatures(spec, ix, rep)
    spec_lint.report_ai(rep)
    return rep


def sheet_facts(path: Path):
    wb = load_workbook(path)
    out = {"sheets": wb.sheetnames}
    for ws in wb.worksheets:
        cells = {}
        for row in ws.iter_rows():
            for c in row:
                v = c.value
                if v not in (None, ""):
                    cells[c.coordinate] = v
        ai = sorted(c.coordinate for row in ws.iter_rows() for c in row
                    if c.fill is not None and c.fill.fgColor is not None and str(c.fill.fgColor.rgb).upper().endswith("FFF2CC"))
        dv = sorted((str(d.sqref), d.formula1) for d in ws.data_validations.dataValidation)
        widths = {k: round(d.width, 2) for k, d in ws.column_dimensions.items() if d.width}
        ps, m = ws.page_setup, ws.page_margins
        page = {"paper": str(ps.paperSize), "orientation": ps.orientation, "fit": ws.sheet_properties.pageSetUpPr.fitToPage,
                "width": str(ps.fitToWidth), "height": str(ps.fitToHeight), "order": ps.pageOrder,
                "margins": [m.left, m.right, m.top, m.bottom, m.header, m.footer],
                "centered": bool(ws.print_options.horizontalCentered),
                "titles": [ws.print_title_rows, ws.print_title_cols],
                "footer": [(part.text, part.size, part.font) for part in (ws.oddFooter.left, ws.oddFooter.center, ws.oddFooter.right)]}
        out[ws.title] = {"cells": cells, "ai": ai, "dv": dv, "freeze": ws.freeze_panes,
                         "filter": ws.auto_filter.ref, "widths": widths,
                         "merged": sorted(str(r) for r in ws.merged_cells.ranges), "page": page}
    return out


def compare_xlsx(ruby, name, spec, path: Path, tmp: Path) -> list[str]:
    py_path, rb_path = tmp / f"{name}_py.xlsx", tmp / f"{name}_rb.xlsx"
    spec_to_xlsx.build(spec, lint_for_sheet(spec)).save(py_path)
    run_rb(ruby, path, rb_path, AT_TEXT)
    a, b = sheet_facts(py_path), sheet_facts(rb_path)
    fails = []
    if a["sheets"] != b["sheets"]:
        return [f"[{name}] シート: Python {a['sheets']} / Ruby {b['sheets']}"]
    for title in a["sheets"]:
        for key in ("cells", "ai", "dv", "freeze", "filter", "widths", "merged", "page"):
            x, y = a[title][key], b[title][key]
            if x == y:
                continue
            if key == "cells":
                diff = sorted(set(x) | set(y), key=lambda k: (len(k), k))
                diff = [k for k in diff if x.get(k) != y.get(k)][:5]
                fails.append(f"[{name}] {title} の値: " + "; ".join(f"{k} Python {x.get(k)!r} / Ruby {y.get(k)!r}" for k in diff))
            else:
                fails.append(f"[{name}] {title} の {key}: Python {x!r} / Ruby {y!r}")
    return fails


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--ruby")
    ap.add_argument("--keep", help="比べたファイルを残すフォルダ")
    a = ap.parse_args(argv)
    ruby = find_ruby(a.ruby)
    tmp = Path(a.keep) if a.keep else Path(tempfile.mkdtemp(prefix="crfdiff_"))
    tmp.mkdir(parents=True, exist_ok=True)
    fails, n_xlsx = [], 0
    try:
        for i, (name, spec) in enumerate(specs()):
            path = tmp / f"spec_{i}.yaml"
            write_yaml(spec, path)
            fails += compare_xlsx(ruby, f"spec_{i}", spec, path, tmp)
            n_xlsx += 1
    finally:
        if not a.keep:
            shutil.rmtree(tmp, ignore_errors=True)
    print(f"CRF 仕様書（Excel）{n_xlsx} 件を比べ、不一致 {len(fails)} 件")
    for f in fails:
        print("  " + f)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
