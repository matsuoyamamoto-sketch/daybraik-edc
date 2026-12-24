"""CDISC の CT とコードリストを比べる道具（spec/tools/ct_check.py。spec ガイド 14 章）のテスト

  python spec/tests/test_ct_check.py

作った小さな CT のファイル（本物と同じ 8 列）と spec を使う。
1. 同じ → 違いなし。CT にない値・ct_code・extensible・版の違いを、種類を分けて出す
2. 前の版と比べて、なくなった・提出値が変わった・定義が変わった・増えた用語を出す
3. Web の画面を保存したもの・列の数の違うファイルを断る。報告（Markdown）と終了コード
"""
from __future__ import annotations

import contextlib
import copy
import io
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import ct_check  # noqa: E402

NY = ("C1", "", "No", "No Yes Response", "NY", "", "", "")
NOW = [NY, ("C2", "C1", "", "NY", "N", "No", "The negative.", ""), ("C3", "C1", "", "NY", "Y", "Yes", 'The "affirmative.', ""),
       ("C10", "", "Yes", "Reason", "NCOMPLT", "", "", ""), ("C11", "C10", "", "Reason", "DEATH", "Died; Dead", "Death.", ""),
       ("C12", "C10", "", "Reason", "WITHDRAWAL BY PARTICIPANT", "", "Withdrew.", ""), ("C13", "C10", "", "Reason", "NEW TERM", "", "New.", "")]
OLD = [NY, *NOW[1:4], ("C11", "C10", "", "Reason", "DEATH", "Died", "Old definition.", ""),
       ("C12", "C10", "", "Reason", "WITHDRAWAL BY SUBJECT", "", "Withdrew.", ""), ("C14", "C10", "", "Reason", "GONE", "", "Gone.", "")]
SPEC = {"study": {"oid": "T"}, "codelists": [
    {"oid": "CL.NY", "name": "はい", "cdisc_ct": {"codelist_code": "C1", "version": "2026-01-01"}, "items": [{"code": "Y"}, {"code": "N"}]},
    {"oid": "CL.R", "name": "理由", "cdisc_ct": {"codelist_code": "C10", "version": "2026-01-01", "extensible": True},
     "items": [{"code": 1, "submission_value": "DEATH", "ct_code": "C11"}]},
    {"oid": "CL.X", "name": "独自", "items": [{"code": "A"}]}]}


def ct_file(folder: Path, name: str, rows) -> Path:
    p = folder / name
    p.write_text("\n".join("\t".join(r) for r in [ct_check.HEADER, *rows]) + "\n", encoding="utf-8")
    return p


def run(argv) -> tuple[int, str]:
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        code = ct_check.main([str(x) for x in argv])
    return code, out.getvalue()


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(("OK  " if ok else "NG  ") + name + ("" if ok else f"\n      {detail}"))
        fails += not ok

    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        now, old = ct_file(tmp, "now.txt", NOW), ct_file(tmp, "old.txt", OLD)
        ct, before = ct_check.read_ct([now]), ct_check.read_ct([old])
        rows, without = ct_check.compare(SPEC, ct, "2026-01-01")
        check("同じなら違いなし。CT を書いていないコードリストを別に出す", rows == [] and without == ["CL.X（独自）"], (rows, without))

        def one(label, change, want, version="2026-01-01", prior=None):
            s = copy.deepcopy(SPEC)
            change(s["codelists"])
            got, _ = ct_check.compare(s, ct, version, prior)
            check(label, len(got) == len(want) and all(k == g[0] and m in g[2] for (k, m), g in zip(want, got)), got)

        one("拡張できないコードリストの CT にない値はエラー（同義語の候補）", lambda c: c[0]["items"].append({"code": "YES"}),
            [("エラー", "「YES」が CT にない（拡張できないコードリスト）。CT の「Y」のことかもしれません")])
        one("使用終了の値は確認だけ", lambda c: c[0]["items"].append({"code": "Q", "retired": {}}), [("確認", "「Q」（使用終了）が CT にない")])
        one("拡張できるコードリストの CT にない値は確認", lambda c: c[1]["items"].append({"code": "OTHER"}), [("確認", "「OTHER」が CT にない（試験で足した値")])
        one("ct_code の違いはエラー", lambda c: c[1]["items"][0].update(ct_code="C99"), [("エラー", "ct_code は C99、CT は C11")])
        one("extensible の違いは確認", lambda c: c[1]["cdisc_ct"].update(extensible=False), [("確認", "spec の extensible は false、CT は true")])
        one("コードリストがなければエラー", lambda c: c[0]["cdisc_ct"].update(codelist_code="C77"), [("エラー", "C77 が CT にない")])
        one("版の違い", lambda c: None, [("版", "2026-01-01"), ("版", "2026-01-01")], version="2026-09-25")
        one("前の版と比べる: 使っている値の提出値の変更は、確認と変わったの両方", lambda c: c[1]["items"].append({"code": "WITHDRAWAL BY SUBJECT"}),
            [("確認", "前の版にはあった。同じ C コード C12 の今の提出値は「WITHDRAWAL BY PARTICIPANT」"),
             ("変わった", "【使用中】「DEATH」の定義が変わった: Death."), ("変わった", "【使用中】「WITHDRAWAL BY SUBJECT」の提出値が「WITHDRAWAL BY PARTICIPANT」に"),
             ("変わった", "「GONE」がなくなった"), ("変わった", "「NEW TERM」が増えた")], prior=before)

        spec = tmp / "spec.yaml"
        spec.write_text("study: {oid: T}\ncodelists:\n  - {oid: CL.NY, name: はい, cdisc_ct: {codelist_code: C1, version: '2026-01-01'}, "
                        "items: [{code: 'Y'}, {code: MAYBE|X}]}\n", encoding="utf-8")
        report = tmp / "r.md"
        code, out = run([spec, "--ct", now, "--old", old, "--version", "2026-01-01", "--report", report])
        body = report.read_text(encoding="utf-8")
        check("報告を書き、エラーがあれば終了コード 1", code == 1 and "エラー 1 件" in out and "MAYBE\\|X" in body and "SHA-256" in body, out + body)
        html = tmp / "page.txt"
        html.write_text("<!doctype html>\n<html></html>\n", encoding="utf-8")
        code, out = run([spec, "--ct", html, "--version", "2026-01-01"])
        check("Web の画面を保存したファイルを断る（終了コード 2）", code == 2 and "CT のテキストのファイルではありません" in out, out)
        code, out = run([spec, "--ct", ct_file(tmp, "bad.txt", [NY[:5]]), "--version", "2026-01-01"])
        check("列の数の違う行を断る", code == 2 and "2 行目の列の数が違います（5 列）" in out, out)

    print("すべて合格" if not fails else f"{fails} 件不合格")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
