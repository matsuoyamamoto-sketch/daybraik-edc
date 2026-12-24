"""spec のコードリストを、CDISC の統制用語（CT）のファイルと比べる（spec ガイド 14 章。OI-C13）

  python spec/tools/ct_check.py <spec.yaml> --ct "SDTM Terminology.txt" --version 2026-09-25 [--old <前の版のファイル>] [--report <結果.md>]

CT のファイルは、NCI EVS（https://evs.nci.nih.gov/ftp1/CDISC/SDTM/）のテキスト版（タブ区切り 8 列）を人がダウンロードする。
ファイルの中に版の日付がないので、版は --version で指定する。--ct は繰り返せる（CDASH Terminology.txt を足すとき）。

cdisc_ct のあるコードリストごとに、提出値（submission_value。省略時は code）を比べる:
  エラー … コードリストが CT にない／拡張できないコードリストに CT にない値がある／ct_code が CT と違う
  確認   … 拡張できるコードリストに CT にない値がある（試験で足した値か、なくなった値か）／spec の extensible が CT と違う
  変わった … --old を付けたとき。使っているコードリストの、なくなった・提出値や定義が変わった・増えた用語
  版     … spec に書いた版が --version と違う

比べるのはコードリストだけ（検査コードの項目 OID・cdash・fixed の単位は見ない）。spec は書き換えない。
終了コード: エラーがあれば 1、なければ 0、使い方・ファイルの誤りは 2
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from specio import load_spec, text  # noqa: E402

HEADER = ["Code", "Codelist Code", "Codelist Extensible (Yes/No)", "Codelist Name", "CDISC Submission Value",
          "CDISC Synonym(s)", "CDISC Definition", "NCI Preferred Term"]
KINDS = ["エラー", "確認", "変わった", "版"]


class CtError(Exception):
    pass


def read_ct(paths: list[Path]) -> dict:
    """=> {コードリストの C コード: {name, extensible, terms: {提出値: {code, synonyms, definition}}}}"""
    lists: dict[str, dict] = {}
    for path in paths:
        try:
            body = path.read_bytes().decode("utf-8-sig")
        except (OSError, UnicodeDecodeError) as e:
            raise CtError(f"{path}: 読めません（{e}）") from e
        rows = csv.reader(body.splitlines(), delimiter="\t", quoting=csv.QUOTE_NONE)
        head = [c.strip() for c in next(rows, [])]
        if head != HEADER:
            raise CtError(f"{path}: CT のテキストのファイルではありません（1 行目の列の名前が違います。Web の画面を保存していないか、"
                          "テキスト版（.txt）かを確かめてください）")
        for no, row in enumerate(rows, 2):
            if not any(row):
                continue
            if len(row) != len(HEADER):
                raise CtError(f"{path}: {no} 行目の列の数が違います（{len(row)} 列）")
            code, parent, ext, name, value, synonyms, definition, _ = (c.strip() for c in row)
            if not parent:
                lists[code] = {"name": name, "extensible": ext == "Yes", "terms": {}}
            elif parent in lists:
                lists[parent]["terms"][value] = {"code": code, "synonyms": [s.strip() for s in synonyms.split(";") if s.strip()],
                                                 "definition": definition}
            else:
                raise CtError(f"{path}: {no} 行目のコードリスト {parent} の見出しの行がありません")
    if not lists:
        raise CtError("CT にコードリストがありません")
    return lists


def hint(ct: dict, value: str, code: str | None) -> str:
    """CT にない値の候補（同じ C コード・大文字小文字の違い・同義語）"""
    for v, t in ct["terms"].items():
        if code and t["code"] == code:
            return f"。同じ C コード {code} の今の提出値は「{v}」"
    for v, t in ct["terms"].items():
        if value.casefold() in {v.casefold(), *(s.casefold() for s in t["synonyms"])}:
            return f"。CT の「{v}」のことかもしれません"
    return ""


def compare(spec: dict, ct: dict, version: str, old: dict | None = None) -> tuple[list[tuple[str, str, str]], list[str]]:
    """=> ([(種類, コードリスト, 内容)], CT を書いていないコードリスト)"""
    out: list[tuple[str, str, str]] = []
    without = []
    for cl in spec.get("codelists", []):
        ref = cl.get("cdisc_ct")
        where = f"{cl['oid']}（{text(cl['name'])}）"
        if not ref:
            without.append(where)
            continue
        c = ref["codelist_code"]
        if ref.get("version") != version:
            out.append(("版", where, f"spec の版は {ref.get('version') or '書いていない'}"))
        now = ct.get(c)
        if now is None:
            out.append(("エラー", where, f"コードリスト {c} が CT にない"))
            continue
        if "extensible" in ref and ref["extensible"] != now["extensible"]:
            out.append(("確認", where, f"spec の extensible は {str(ref['extensible']).lower()}、CT は {str(now['extensible']).lower()}"))
        used = {}
        for i in cl["items"]:
            value = str(i.get("submission_value", i["code"]))
            used[value] = i
            retired = "（使用終了）" if i.get("retired") is not None else ""
            term = now["terms"].get(value)
            if term is None:
                kind = "確認" if now["extensible"] or retired else "エラー"
                why = "試験で足した値なら、そのままでよい" if now["extensible"] else "拡張できないコードリスト"
                before = "。前の版にはあった" if old and value in old.get(c, {}).get("terms", {}) else ""
                out.append((kind, where, f"「{value}」{retired}が CT にない（{why}）{before}{hint(now, value, i.get('ct_code') or old_code(old, c, value))}"))
            elif i.get("ct_code") and i["ct_code"] != term["code"]:
                out.append(("エラー", where, f"「{value}」の ct_code は {i['ct_code']}、CT は {term['code']}"))
        if old is not None:
            out += [("変わった", where, m) for m in changes(old.get(c), now, set(used))]
    out.sort(key=lambda r: KINDS.index(r[0]))
    return out, without


def old_code(old: dict | None, codelist: str, value: str) -> str | None:
    return (old or {}).get(codelist, {}).get("terms", {}).get(value, {}).get("code")


def changes(before: dict | None, now: dict, used: set[str]) -> list[str]:
    if before is None:
        return ["前の版にはなかったコードリスト"]
    out = []
    if before["extensible"] != now["extensible"]:
        out.append(f"拡張の可否が {'可' if before['extensible'] else '不可'} から {'可' if now['extensible'] else '不可'} に")
    by_code = {t["code"]: v for v, t in now["terms"].items()}
    renamed = set()
    for v, t in before["terms"].items():
        mark = "【使用中】" if v in used else ""
        if v not in now["terms"]:
            new = by_code.get(t["code"])
            if new:
                renamed.add(new)
            out.append(f"{mark}「{v}」" + (f"の提出値が「{new}」に" if new else "がなくなった"))
        elif v in used and now["terms"][v]["code"] != t["code"]:
            out.append(f"{mark}「{v}」の C コードが {t['code']} から {now['terms'][v]['code']} に")
        elif v in used and now["terms"][v]["definition"] != t["definition"]:
            out.append(f"{mark}「{v}」の定義が変わった: {now['terms'][v]['definition']}")
    out += [f"「{v}」が増えた" for v in now["terms"] if v not in before["terms"] and v not in renamed]
    return out


def markdown(args, study: str, rows, without) -> str:
    def files(paths):
        return "、".join(f"{p.name}（SHA-256 {hashlib.sha256(p.read_bytes()).hexdigest()}）" for p in paths)

    def cell(s):
        return re.sub(r"\s+", " ", s).replace("|", "\\|")

    lines = [f"# CT の版の確かめ: {study}", "", "| 項目 | 内容 |", "|---|---|", f"| spec | {files([args.spec])} |",
             f"| CT の版 | {args.version} |", f"| CT のファイル | {files(args.ct)} |",
             f"| 前の版のファイル | {files(args.old) if args.old else '（比べていない）'} |", "",
             "| 種類 | コードリスト | 内容 | 判断・対応 |", "|---|---|---|---|"]
    lines += [f"| {k} | {cell(w)} | {cell(m)} | |" for k, w, m in rows] or ["| — | — | 違いなし | |"]
    lines += ["", "CT を書いていないコードリスト（比べていない）: " + ("、".join(without) or "なし"), "", "確かめた人・日: ", ""]
    return "\n".join(lines)


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("spec", type=Path)
    ap.add_argument("--ct", type=Path, action="append", required=True)
    ap.add_argument("--version", required=True, help="CT の版（YYYY-MM-DD）")
    ap.add_argument("--old", type=Path, action="append")
    ap.add_argument("--report", type=Path)
    a = ap.parse_args(argv)
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", a.version):
        ap.error("--version は YYYY-MM-DD で書いてください")
    try:
        ct, old = read_ct(a.ct), read_ct(a.old) if a.old else None
    except CtError as e:
        print(f"できませんでした: {e}", file=sys.stderr)
        return 2
    spec = load_spec(str(a.spec))
    rows, without = compare(spec, ct, a.version, old)
    for kind, where, message in rows:
        print(f"[{kind}] {where}: {message}")
    if without:
        print(f"CT を書いていないコードリスト（比べていない）: {'、'.join(without)}")
    print("、".join(f"{k} {sum(r[0] == k for r in rows)} 件" for k in KINDS))
    if a.report:
        a.report.write_text(markdown(a, spec["study"]["oid"], rows, without), encoding="utf-8", newline="\n")
        print(f"結果を {a.report} に書きました")
    return 1 if any(r[0] == "エラー" for r in rows) else 0


if __name__ == "__main__":
    sys.exit(main())
