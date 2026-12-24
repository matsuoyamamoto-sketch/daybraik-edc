"""フォームのない割付の Visit のテスト（DS-03 7.1。2026-12-15 のユーザーの選択「割付の Visit だけフォームなし可」）

  python spec/tests/test_formless_visit.py

サンプル試験（spec/examples/sample_study.yaml）をメモリ上で書き換えて確かめる。
1. 割付の Visit（randomization.trigger_event）は forms: [] にでき、エラーも「すべてのフォームが使用終了」の警告も出ない
2. 割付でない Visit、割付のない spec の Visit を forms: [] にするとエラー。forms を書かないと JSON Schema のエラー
3. CRF 見本・aCRF・CRF 仕様書（Excel）を作れる（CRF 見本の Visit × フォーム表には出さず、仕様書のイベントの表には出す）
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import crf_render  # noqa: E402
import spec_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))
EMPTY = "forms が空です（フォームのない Visit にできるのは割付の Visit（randomization.trigger_event）だけです）"
ALL_RETIRED = "すべてのフォームが使用終了です。Visit ごと使用終了（retired）にしてください"


def lint(spec):
    r = spec_lint.Report()
    spec_lint.check_schema(spec, SCHEMA, r)
    if not r.errors:
        ix = spec_lint.check_refs(spec, r)
        spec_lint.check_edit_checks(spec, ix, r)
        spec_lint.check_randomization(spec, ix, r)
    return r


def event(spec, oid):
    return next(e for e in spec["events"] if e["oid"] == oid)


def msgs(items, where=None):
    """Report の行（"[ERROR] 位置: 文"）の文。where を渡すとその位置だけ"""
    out = []
    for x in items:
        loc, _, msg = x.split("] ", 1)[1].partition(": ")
        if where is None or loc == where:
            out.append(msg)
    return out


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(f"{'OK' if ok else 'NG'}  {name}" + (f"  [{detail}]" if not ok and detail else ""))
        fails += 0 if ok else 1

    base = load_spec(SAMPLE)
    trigger = base["randomization"]["trigger_event"]
    check("見本の割付の Visit は RAND", trigger == "RAND", trigger)
    r0 = lint(base)

    # 1. 割付の Visit を forms: [] に
    s = copy.deepcopy(base)
    event(s, "RAND")["forms"] = []
    r = lint(s)
    check("割付の Visit: エラーなし", not r.errors, str(r.errors[:3]))
    check("割付の Visit: 「すべてのフォームが使用終了」の警告を出さない", ALL_RETIRED not in msgs(r.warnings, "events/RAND"),
          str(msgs(r.warnings, "events/RAND")))
    check("割付の Visit: 警告が増えない", len(r.warnings) == len(r0.warnings), f"{len(r0.warnings)} → {len(r.warnings)}")

    # 2. 誤りの例
    s = copy.deepcopy(base)
    event(s, "W4")["forms"] = []
    r = lint(s)
    check("割付でない Visit: エラー", EMPTY in msgs(r.errors, "events/W4"), str(msgs(r.errors)))
    check("割付でない Visit: 割付の Visit にはエラーを出さない", not msgs(r.errors, "events/RAND"), str(msgs(r.errors, "events/RAND")))

    s = copy.deepcopy(base)
    s.pop("randomization")
    event(s, "RAND")["forms"] = []
    r = lint(s)
    check("割付のない spec: エラー", EMPTY in msgs(r.errors, "events/RAND"), str(msgs(r.errors)))

    s = copy.deepcopy(base)
    event(s, "RAND").pop("forms")
    r = lint(s)
    check("forms を書かない: JSON Schema のエラー", any("forms" in x for x in r.errors), str(r.errors[:3]))

    s = copy.deepcopy(base)
    event(s, "RAND")["forms"] = [{"form": "VS", "retired": {"protocol_version": "2.0", "reason": {"ja": "改訂", "en": "Amendment"}}}]
    r = lint(s)
    check("この Visit で全部使用終了: 今までどおり警告", ALL_RETIRED in msgs(r.warnings, "events/RAND"), str(msgs(r.warnings, "events/RAND")))
    check("この Visit で全部使用終了: 空のエラーは出さない", EMPTY not in msgs(r.errors), str(msgs(r.errors)))

    # 3. 描画と仕様書
    s = copy.deepcopy(base)
    event(s, "RAND")["forms"] = []
    blank = crf_render.Renderer(s, "blank", "ja")
    acrf = crf_render.Renderer(s, "acrf", "ja")
    check("見本: Visit × フォーム表に出さない", "RAND" not in [e["oid"] for e in blank.events()])
    check("aCRF: Visit × フォーム表に出さない", "RAND" not in [e["oid"] for e in acrf.events()])
    check("見本を作れる", "§F:VS§" in blank.document(None))
    check("aCRF を作れる", "§F:VS§" in acrf.document(None))
    try:
        import spec_to_xlsx
        wb = spec_to_xlsx.build(s, lint(s))
        ew = wb["イベント"]
        eh = [c.value for c in ew[1]]
        evf = {row[0].value: row[eh.index("フォーム")].value for row in ew.iter_rows(min_row=2)}
        check("仕様書: イベントの表に割付の Visit（フォームは空）", "RAND" in evf and not evf["RAND"], str(evf.get("RAND")))
        sw = wb["SoA"]
        sh = [str(c.value).split(chr(10))[0] for c in sw[1]]
        col = sh.index("RAND") if "RAND" in sh else None
        check("仕様書: SoA の割付の Visit の列に印がない",
              col is None or all(not row[col].value for row in sw.iter_rows(min_row=2)), str(sh))
    except ImportError as e:
        check("仕様書（openpyxl）", False, str(e))

    print(f"\n結果: {'すべて合格' if not fails else f'不合格 {fails} 件'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
