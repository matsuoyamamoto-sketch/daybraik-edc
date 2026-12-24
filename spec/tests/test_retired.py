"""使用終了（retired）の検査・描画のテスト

  python spec/tests/test_retired.py

サンプル試験（spec/examples/sample_study.yaml）をメモリ上で書き換えて確かめる。
1. 正しい使用終了（プロトコル v2.0 改訂を想定）: エラーなし、警告が増えない
2. 誤りの例（1 件ずつ）: 期待するエラー・警告が出る
3. CRF 見本では省き、aCRF では灰色＋注記で残す（Visit ごとのフォームの使用終了を含む。DS-03 6.2）
4. CRF 仕様書（Excel）に使用終了の列が出る
"""
from __future__ import annotations

import copy
import json
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import crf_render  # noqa: E402
import spec_lint  # noqa: E402
from specio import index, load_spec, text  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))
RET = {"protocol_version": "2.0", "reason": {"ja": "プロトコル改訂で廃止", "en": "Removed by amendment"}}


def lint(spec):
    r = spec_lint.Report()
    spec_lint.check_schema(spec, SCHEMA, r)
    if not r.errors:
        ix = spec_lint.check_refs(spec, r)
        spec_lint.check_edit_checks(spec, ix, r)
        spec_lint.check_randomization(spec, ix, r)
        spec_lint.report_ai(r)
    return r


def find(spec, ref):
    ix = index(spec)
    return ix["items"][ref][2]


def form(spec, oid):
    return index(spec)["forms"][oid]


def event(spec, oid):
    return index(spec)["events"][oid]


def choice(spec, cl, code):
    return next(i for i in index(spec)["codelists"][cl]["items"] if i["code"] == code)


def amended(base):
    """プロトコル v2.0 改訂を想定した正しい使用終了"""
    s = copy.deepcopy(base)
    g = form(s, "AE")["item_groups"][0]
    old = find(s, "AE.AEIRR")
    new = copy.deepcopy(old)
    new.update(oid="AEIRR2", label={"ja": "IRR2 テスト項目", "en": "IRR2 test item"})
    new.pop("origin", None)            # 複製元の AI 生成の印は引き継がない
    new["sdtm"] = [{"domain": "SUPPAE", "variable": "QVAL", "qnam": "AEIRR2"}]
    g["items"].append(new)
    old["retired"] = dict(RET, replaced_by="AEIRR2")
    choice(s, "CL.DSREAS", "WITHDRAWAL BY SUBJECT")["retired"] = dict(RET, replaced_by="OTHER")
    form(s, "SURV")["retired"] = dict(RET)
    event(s, "FU")["retired"] = dict(RET)
    event(s, "W4")["forms"] = ["VS", {"form": "ECOG", "retired": dict(RET)}]   # W4 の ECOG だけやめる
    return s


# 誤りの例: (名前, 書き換え, 区分, 含まれる文言)
def m_self(s):
    find(s, "AE.AEIRR")["retired"] = dict(RET, replaced_by="AEIRR")


def m_missing(s):
    find(s, "AE.AEIRR")["retired"] = dict(RET, replaced_by="NOPE")


def m_chain(s):
    find(s, "AE.AESER")["retired"] = dict(RET)
    find(s, "AE.AEIRR")["retired"] = dict(RET, replaced_by="AESER")


def m_required(s):
    it = find(s, "AE.AEIRR")
    it["retired"], it["required"] = dict(RET), True


def m_code_missing(s):
    choice(s, "CL.DSREAS", "OTHER")["retired"] = dict(RET, replaced_by="NOPE")


def m_all_codes(s):
    for c in index(s)["codelists"]["CL.REL"]["items"]:
        c["retired"] = dict(RET)


def m_form_items(s):
    for it in form(s, "SURV")["item_groups"][0]["items"]:
        it["retired"] = dict(RET)


def m_event_forms(s):
    form(s, "SURV")["retired"] = dict(RET)


def m_ec_target(s):
    find(s, "AE.AEENDAT")["retired"] = dict(RET)


def m_show_if(s):
    find(s, "AE.AEONGO")["retired"] = dict(RET)


def m_factor(s):
    find(s, "DM.SEX")["retired"] = dict(RET)


def m_elig(s):
    form(s, "IE")["retired"] = dict(RET)


def m_fallback(s):
    find(s, "IC.DSSTDAT")["retired"] = dict(RET)


def m_no_reason(s):
    find(s, "AE.AEIRR")["retired"] = {"protocol_version": "2.0"}


def m_form_rb(s):
    form(s, "SURV")["retired"] = dict(RET, replaced_by="SURV")


# Visit ごとのフォームの使用終了（DS-03 6.2）
def m_vf_missing(s):
    event(s, "W4")["forms"] = ["VS", "ECOG", {"form": "NOPE", "retired": dict(RET)}]


def m_vf_dup(s):
    event(s, "W4")["forms"] = ["VS", "ECOG", {"form": "ECOG", "retired": dict(RET)}]


def m_vf_rb(s):
    event(s, "W4")["forms"] = ["VS", {"form": "ECOG", "retired": dict(RET, replaced_by="NOPE2")}]


def m_vf_redundant(s):
    form(s, "SURV")["retired"] = dict(RET)
    event(s, "FU")["forms"] = [{"form": "SURV", "retired": dict(RET)}]


def m_vf_all(s):
    event(s, "W4")["forms"] = [{"form": "VS", "retired": dict(RET)}, {"form": "ECOG", "retired": dict(RET)}]


def m_vf_elig(s):
    event(s, "RAND")["forms"] = ["VS", {"form": "IE", "retired": dict(RET)}]


def m_vf_no_reason(s):
    event(s, "W4")["forms"] = ["VS", {"form": "ECOG"}]


CASES = [
    ("後継が自分自身", m_self, "err", "自分自身"),
    ("後継の項目がない", m_missing, "err", "'AE.NOPE' が存在しません"),
    ("後継も使用終了", m_chain, "warn", "も使用終了です"),
    ("使用終了の項目に必須", m_required, "warn", "required: true"),
    ("後継のコードがない", m_code_missing, "err", "'NOPE' が存在しません"),
    ("選択肢がすべて使用終了", m_all_codes, "err", "すべての選択肢が使用終了"),
    ("フォームの項目がすべて使用終了", m_form_items, "warn", "フォームごと使用終了"),
    ("Visit のフォームがすべて使用終了", m_event_forms, "warn", "Visit ごと使用終了"),
    ("チェックの target が使用終了", m_ec_target, "warn", "target が使用終了"),
    ("表示条件が使用終了の項目を参照", m_show_if, "warn", "使用終了の項目 AE.AEONGO を参照"),
    ("割付因子が使用終了", m_factor, "err", "割付因子 'DM.SEX'"),
    ("適格性フォームが使用終了", m_elig, "err", "eligibility_form 'IE'"),
    ("起点の代替が使用終了", m_fallback, "warn", "study.ai.reference_fallback"),
    ("理由なし（スキーマ）", m_no_reason, "err", "'reason' is a required property"),
    ("フォームの後継が自分自身", m_form_rb, "err", "自分自身"),
    ("Visit で使用終了のフォームがない", m_vf_missing, "err", "フォーム 'NOPE' が存在しません"),
    ("Visit のフォームが 2 回", m_vf_dup, "err", "フォーム 'ECOG' が forms に 2 回"),
    ("Visit で使用終了のフォームの後継がない", m_vf_rb, "err", "retired.replaced_by 'NOPE2'"),
    ("フォームごと使用終了なのに Visit でも使用終了", m_vf_redundant, "warn", "この Visit での使用終了は要りません"),
    ("Visit のフォームがすべて Visit で使用終了", m_vf_all, "warn", "Visit ごと使用終了"),
    ("割付の Visit で適格性フォームが使用終了", m_vf_elig, "err", "trigger_event 'RAND' で使用終了"),
    ("Visit の使用終了に理由なし（スキーマ）", m_vf_no_reason, "err", "events/2/forms/1"),
]


def main():
    base = load_spec(str(SAMPLE))
    r0 = lint(base)
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    # 1. 正しい使用終了
    s = amended(base)
    r = lint(s)
    check("正しい使用終了: エラーなし", not r.errors, "\n      ".join(r.errors))
    check("正しい使用終了: 警告が増えない", set(r.warnings) == set(r0.warnings),
          "\n      ".join(set(r.warnings) - set(r0.warnings)))

    # 2. 誤りの例
    for name, fn, kind, needle in CASES:
        m = copy.deepcopy(base)
        fn(m)
        r = lint(m)
        got = r.errors if kind == "err" else r.warnings
        check(f"{name}: {kind} に「{needle}」", any(needle in x for x in got),
              "\n      ".join(r.errors + r.warnings))

    # 3. 描画
    old_label = text(find(s, "AE.AEIRR")["label"])
    wd = text(choice(s, "CL.DSREAS", "WITHDRAWAL BY SUBJECT")["decode"])
    blank = crf_render.Renderer(s, "blank", "ja").document(None)
    acrf = crf_render.Renderer(s, "acrf", "ja").document(None)
    check("見本: 使用終了の項目を省く", old_label not in blank and "IRR2 テスト項目" in blank)
    check("見本: 使用終了の選択肢を省く", wd not in blank)
    check("見本: 使用終了のフォームを省く", "§F:SURV§" not in blank)
    check("見本: 使用終了の Visit を Visit × フォーム表から省く", ">FU<" not in blank)
    check("見本: 使用終了の印を出さない", "retb" not in blank.split("</style>")[1])
    check("aCRF: 使用終了の項目を残す", old_label in acrf and 'tr class="ret"' in acrf)
    check("aCRF: 注記（版・後継・理由）", "使用終了（プロトコル v2.0 以降 / 後継: AEIRR2 / プロトコル改訂で廃止）" in acrf)
    check("aCRF: 使用終了の選択肢に後継", wd in acrf and "使用終了 → OTHER" in acrf)
    check("aCRF: 使用終了のフォームを残す", "§F:SURV§" in acrf)
    check("aCRF: Visit × フォーム表に使用終了の Visit", ">FU<" in acrf)
    rb_, ra_ = crf_render.Renderer(s, "blank", "ja"), crf_render.Renderer(s, "acrf", "ja")
    check("見本: Visit で使用終了のフォームをその Visit から省く（他の Visit には残す）",
          rb_.event_forms(event(s, "W4")) == ["VS"] and "ECOG" in rb_.event_forms(event(s, "EOT")))
    check("aCRF: Visit で使用終了のフォームを残し、使用 Visit に印", ra_.event_forms(event(s, "W4")) == ["VS", "ECOG"]
          and "W4（使用終了）" in acrf and "W4（使用終了）" not in blank)
    en = crf_render.Renderer(s, "acrf", "en").document(None)
    check("aCRF 英語: 注記", "Retired (from protocol v2.0; replaced by AEIRR2; Removed by amendment)" in en)
    with tempfile.TemporaryDirectory() as tmp:
        p = Path(tmp) / "amended.yaml"
        p.write_text(yaml.safe_dump(s, allow_unicode=True, sort_keys=False), encoding="utf-8")
        try:
            crf_render.main([str(p), "--form", "SURV", "--out", tmp])
            check("1 フォームの見本: 使用終了のフォームは出さない", False, "SystemExit になりませんでした")
        except SystemExit as e:
            check("1 フォームの見本: 使用終了のフォームは出さない", "使用終了" in str(e), str(e))
        crf_render.main([str(p), "--form", "SURV", "--mode", "acrf", "--out", tmp])
        check("1 フォームの aCRF: 使用終了のフォームも出せる", any(Path(tmp).glob("aCRF_*_SURV_ja.html")))

    # 4. CRF 仕様書（Excel）
    try:
        import spec_to_xlsx
        wb = spec_to_xlsx.build(s, lint(s))
        ws = wb["項目定義"]
        hdr = [c.value for c in ws[1]]
        col = hdr.index("使用終了")
        vals = {row[3].value: row[col].value for row in ws.iter_rows(min_row=2)}
        check("仕様書: 項目の使用終了の列", (vals.get("AEIRR") or "").startswith("使用終了（プロトコル v2.0"))
        check("仕様書: フォームが使用終了の項目", vals.get("SSDAT") == "（フォームが使用終了）")
        cw = wb["コードリスト"]
        ch = [c.value for c in cw[1]]
        cv = {(row[0].value, row[5].value): row[ch.index("使用終了")].value for row in cw.iter_rows(min_row=2)}  # 同じコードがほかのリストにもある
        check("仕様書: 選択肢の使用終了の列", "後継: OTHER" in (cv.get(("CL.DSREAS", "WITHDRAWAL BY SUBJECT")) or ""))
        sw = wb["SoA"]
        sh = [str(c.value).split(chr(10))[0] for c in sw[1]]
        soa = {row[0].value: row[sh.index("W4")].value for row in sw.iter_rows(min_row=2)}
        ew = wb["イベント"]
        eh = [c.value for c in ew[1]]
        evf = {row[0].value: row[eh.index("フォーム")].value for row in ew.iter_rows(min_row=2)}
        check("仕様書: SoA と イベントに Visit ごとの使用終了", soa.get("ECOG") == "●（使用終了）" and soa.get("VS") == "●"
              and "ECOG（使用終了（プロトコル v2.0 以降））" in (evf.get("W4") or ""))
    except ImportError as e:
        check("仕様書（openpyxl）", False, str(e))

    print(f"\n結果: {'すべて合格' if not fails else f'不合格 {fails} 件'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
