"""URS → 設計 → テスト・IQ/OQ ケース・レビューのトレーサビリティを作る（DS-14 10 章、URS-QMS-003）。版 0.2。

    python -I trace_urs.py [--root <リポジトリのフォルダ>] [--out trace_matrix.md] [--check]

- 要件は make_urs.js の req("分類", [...]) の行から読む（要件 ID = URS-分類-連番、作成スクリプトと同じ付け方）。
- 参照は basic_design.md と design/detailed/DS-*.md の本文から拾う。書き方は次のどれでもよい:
  URS-AUD-001 ／ URS-REC-001〜006（範囲）／ URS-EXP-001、003 や URS-REC-001・006（同じ分類の列挙）。
  分類だけ（URS-PRF）の参照は数えず、一覧に出す。
- 数え方: DS の「## n. テスト」の章の参照はテスト。DS-14 の表の行のうち、| IQ- か | OQ- で始まる行は IQ・OQ ケース、
  | RV- で始まる行はレビュー（手順書・記録・設定を人が確かめるもの。テストの対象外）。ほかの参照は設計。
  DS-14 の表の行以外の参照は数えない（計画の説明のため）。ケースの行の最後の欄に「保留」とあれば、場所に（保留）を付ける。
- 出力（Markdown）: 件数、テストも IQ・OQ ケースもレビューもない要件、全要件の表、URS にない参照。手で直さない
  （このスクリプトで作り直す）。
- --check: テストも IQ・OQ ケースもレビューもない要件があれば終了コード 1（OQ の前の確認に使う）。
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from collections import defaultdict
from pathlib import Path

TOOL_VERSION = "0.2"

REQ_BLOCK = re.compile(r'^req\("([A-Z0-9]+)", \[\n(.*?)^\]\);', re.S | re.M)
# 要件 ID と、その後に続く同じ分類の範囲・列挙（3 桁の後に数字・件・例などが続くものは番号とみなさない）
REF = re.compile(r"URS-([A-Z][A-Z0-9]*)-(\d{3})((?:\s*(?:[〜～~]|[、,・])\s*(?:URS-\1-)?\d{3}(?![\d件例行人日年回桁項文秒分時])(?!-))*)")
TAIL = re.compile(r"\s*([〜～~]|[、,・])\s*(?:URS-[A-Z0-9]+-)?(\d{3})")
BARE = re.compile(r"URS-([A-Z][A-Z0-9]*)(?![A-Z0-9-])")
HEAD2 = re.compile(r"^## (\d+)\.\s*(.*)$")
HEAD3 = re.compile(r"^### (\d+\.\d+)\s")
CASE = re.compile(r"^\|\s*((IQ|OQ|RV)-[0-9A-Z-]+)\s*\|")


def load_urs(path: Path) -> dict[str, dict]:
    src = path.read_text(encoding="utf-8")
    reqs: dict[str, dict] = {}
    for prefix, body in REQ_BLOCK.findall(src):
        n = 0
        for line in body.splitlines():
            t = line.strip()
            if not t.startswith("["):
                continue
            row = json.loads(t.rstrip(","))
            n += 1
            rid = f"URS-{prefix}-{n:03d}"
            reqs[rid] = {"text": row[0], "priority": row[1], "risk": row[2]}
    return reqs


def expand(m: re.Match) -> list[str]:
    prefix, first, tail = m.group(1), int(m.group(2)), m.group(3)
    ids = [first]
    prev = first
    for sep, num in TAIL.findall(tail):
        k = int(num)
        if sep in "〜～~":
            ids.extend(range(prev + 1, k + 1))
        else:
            ids.append(k)
        prev = k
    return [f"URS-{prefix}-{i:03d}" for i in ids]


def scan(doc: Path, label: str):
    """(要件 ID, 種類 design|test|oq|review, 場所) を返す。分類だけの参照も返す。"""
    is_ds14 = label == "DS-14"
    refs, bare = [], []
    sec2, sec3, in_test = "", "", False
    for line in doc.read_text(encoding="utf-8").splitlines():
        if "<summary>改訂履歴" in line:  # 文書の末尾の改訂履歴は、冒頭の表と同じ扱い（章の番号を付けない）
            sec2, sec3, in_test = "", "", False
        h2 = HEAD2.match(line)
        if h2:
            sec2, sec3 = h2.group(1), ""
            in_test = h2.group(2).startswith("テスト")
            continue
        h3 = HEAD3.match(line)
        if h3:
            sec3 = h3.group(1)
            continue
        where = f"{label} {sec3 or sec2}".strip()
        case = CASE.match(line) if is_ds14 else None
        if is_ds14 and not case:
            continue
        if case:
            kind = "review" if case.group(2) == "RV" else "oq"
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            where = case.group(1) + ("（保留）" if "保留" in cells[-1] else "")
        else:
            kind = "test" if in_test else "design"
        for m in REF.finditer(line):
            for rid in expand(m):
                refs.append((rid, kind, where))
        for m in BARE.finditer(line):
            bare.append((f"URS-{m.group(1)}", where))
    return refs, bare


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # -I では PYTHONIOENCODING が効かないため、記録のログが読めるよう UTF-8 に固定
    here = Path(__file__).resolve().parent
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(here.parent.parent.parent))
    ap.add_argument("--out", default=str(here / "trace_matrix.md"))
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args(argv)
    root = Path(a.root)
    reqs = load_urs(root / "make_urs.js")
    docs = [(root / "design" / "basic_design.md", "基本設計")]
    for p in sorted((root / "design" / "detailed").glob("DS-*.md")):
        docs.append((p, p.name.split("_")[0]))

    design, test, oq, review = defaultdict(set), defaultdict(set), defaultdict(set), defaultdict(set)
    unknown, bare_refs = defaultdict(set), defaultdict(set)
    for path, label in docs:
        refs, bare = scan(path, label)
        for rid, kind, where in refs:
            if rid not in reqs:
                unknown[rid].add(where)
                continue
            {"design": design, "test": test, "oq": oq, "review": review}[kind][rid].add(where)
        for b, where in bare:
            bare_refs[b].add(where)

    def order(s: set[str]) -> str:
        def key(x: str):
            parts = re.findall(r"\d+|\D+", x)
            return [(0, int(p)) if p.isdigit() else (1, p) for p in parts]
        return "、".join(sorted(s, key=key)) or "—"

    tested = [r for r in reqs if test[r] or oq[r]]
    pending = [r for r in tested if not test[r] and all(w.endswith("（保留）") for w in oq[r])]
    reviewed = [r for r in reqs if r not in tested and review[r]]
    design_only = [r for r in reqs if not (test[r] or oq[r] or review[r]) and design[r]]
    none = [r for r in reqs if not (test[r] or oq[r] or review[r] or design[r])]
    cats = []
    for r in reqs:
        c = r.split("-")[1]
        if c not in cats:
            cats.append(c)

    out = ["# URS のトレーサビリティ（自動生成）", "",
           f"`design/detailed/oq/trace_urs.py` {TOOL_VERSION} が make_urs.js（URS）と basic_design.md・DS-01〜DS-14 から作った。"
           "手で直さない（設計書を直してから作り直す）。数え方は DS-14 10 章。", "",
           "| 区分 | 件数 |", "|---|---|",
           f"| 要件 | {len(reqs)} |",
           f"| テスト（DS のテストの章）か IQ・OQ ケースがある | {len(tested)} |",
           f"| 　うち IQ・OQ ケースが保留だけ（テストなし） | {len(pending)} |",
           f"| レビューで確かめる（テストの対象外） | {len(reviewed)} |",
           f"| 設計だけ（テストも IQ・OQ ケースもレビューもない） | {len(design_only)} |",
           f"| どこからも参照がない | {len(none)} |",
           f"| （参考）設計の参照がない | {sum(1 for r in reqs if not design[r])} |", "",
           "## 1. 分類ごとの件数", "",
           "| 分類 | 要件 | テストか IQ・OQ ケースあり | レビュー | 設計だけ | 参照なし |", "|---|---|---|---|---|---|"]
    for c in cats:
        ids = [r for r in reqs if r.split("-")[1] == c]
        out.append(f"| {c} | {len(ids)} | {sum(1 for r in ids if r in tested)} | {sum(1 for r in ids if r in reviewed)} | "
                   f"{sum(1 for r in ids if r in design_only)} | {sum(1 for r in ids if r in none)} |")
    out += ["", "## 2. テストも IQ・OQ ケースもレビューもない要件", "",
            "| 要件 ID | 優先度 | リスク | 要件 | 設計 |", "|---|---|---|---|---|"]
    for r in design_only + none:
        q = reqs[r]
        out.append(f"| {r} | {q['priority']} | {q['risk']} | {q['text']} | {order(design[r])} |")
    if not design_only and not none:
        out.append("| — | | | （なし） | |")
    no_design = [r for r in reqs if not design[r]]
    out += ["", "## 3. 設計の参照がない要件（参考）", "",
            "設計書に要件 ID の参照がないもの。手順書・レビューで満たす要件（QMS など）は設計がなくてもよい。", "",
            "| 要件 ID | 優先度 | リスク | 要件 | テスト・IQ/OQ ケース・レビュー |", "|---|---|---|---|---|"]
    for r in no_design:
        q = reqs[r]
        out.append(f"| {r} | {q['priority']} | {q['risk']} | {q['text']} | {order(test[r] | oq[r] | review[r])} |")
    if not no_design:
        out.append("| — | | | （なし） | |")
    out += ["", "## 4. 全要件", "",
            "| 要件 ID | 優先度 | リスク | 設計 | テスト | IQ・OQ ケース | レビュー |", "|---|---|---|---|---|---|---|"]
    for r, q in reqs.items():
        out.append(f"| {r} | {q['priority']} | {q['risk']} | {order(design[r])} | {order(test[r])} | {order(oq[r])} | "
                   f"{order(review[r])} |")
    out += ["", "## 5. URS にない参照・分類だけの参照", "", "| 参照 | 場所 |", "|---|---|"]
    for r in sorted(unknown):
        out.append(f"| {r}（URS にない） | {order(unknown[r])} |")
    for b in sorted(bare_refs):
        out.append(f"| {b}（分類だけ） | {order(bare_refs[b])} |")
    if not unknown and not bare_refs:
        out.append("| — | （なし） |")
    Path(a.out).write_text("\n".join(out) + "\n", encoding="utf-8", newline="\n")

    print(f"要件 {len(reqs)} 件: テストか IQ・OQ ケースあり {len(tested)}（保留だけ {len(pending)}）、レビュー {len(reviewed)}、"
          f"設計だけ {len(design_only)}、参照なし {len(none)}、設計の参照がない {len(no_design)}"
          f"（URS にない参照 {len(unknown)}、分類だけの参照 {len(bare_refs)}）→ {a.out}")
    if a.check and (design_only or none):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
