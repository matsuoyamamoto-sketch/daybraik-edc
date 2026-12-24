"""プロトコル（Word / PDF）→ Markdown 変換

  python protocol_to_md.py <protocol.docx|.pdf> <out.md>

- Word: 見出しの自動採番（numPr）を計算して「8.1 」のように章番号を付ける。表は GFM の表に変換する。
- PDF : ページごとに表（find_tables）と本文を抽出し、複数ページに繰り返し現れるヘッダー・フッターを除去する。
- 出典の章番号（spec の source.section）を取れるよう、見出しの番号は必ず残す。
変換ルールは md-conversion-rules（GFM、HTML タグ不使用）に従う。
"""
from __future__ import annotations

import re
import sys
from collections import Counter
from pathlib import Path


def cell_text(s: str) -> str:
    return re.sub(r"\s*\n\s*", " / ", s.strip()).replace("|", "\\|")


def md_table(rows: list[list[str]]) -> str:
    if not rows:
        return ""
    n = max(len(r) for r in rows)
    rows = [r + [""] * (n - len(r)) for r in rows]
    out = ["| " + " | ".join(rows[0]) + " |", "|" + "---|" * n]
    out += ["| " + " | ".join(r) + " |" for r in rows[1:]]
    return "\n".join(out)


# ------------------------------------------------------------------ Word
def docx_to_md(path: Path) -> str:
    import docx
    from docx.oxml.ns import qn
    from docx.table import Table
    from docx.text.paragraph import Paragraph

    d = docx.Document(str(path))

    def style_has_num(style):
        while style is not None:
            ppr = style.element.find(qn("w:pPr"))
            if ppr is not None and ppr.find(qn("w:numPr")) is not None:
                return True
            style = style.base_style
        return False

    def heading_level(p):
        name = (p.style.name or "").lower()
        m = re.match(r"(heading|見出し)\s*(\d)", name)
        return int(m.group(2)) if m else None

    counters = [0] * 10
    lines = []
    for el in d.element.body.iterchildren():
        if el.tag == qn("w:p"):
            p = Paragraph(el, d)
            t = p.text.strip()
            if not t:
                continue
            lvl = heading_level(p)
            if lvl:
                numbered = (p._p.pPr is not None and p._p.pPr.numPr is not None) or style_has_num(p.style)
                if numbered and not re.match(r"^\d+(\.\d+)*\.?\s", t):
                    counters[lvl - 1] += 1
                    for i in range(lvl, 10):
                        counters[i] = 0
                    t = ".".join(str(c) for c in counters[:lvl]) + " " + t
                lines += ["", "#" * min(lvl, 6) + " " + t, ""]
            elif p.style.name and "list" in p.style.name.lower() or (p._p.pPr is not None and p._p.pPr.numPr is not None):
                lines.append("- " + t)
            else:
                lines += [t, ""]
        elif el.tag == qn("w:tbl"):
            tbl = Table(el, d)
            rows = []
            for r in tbl.rows:
                cells, prev = [], None
                for c in r.cells:
                    cells.append("" if c._tc is prev else cell_text(c.text))  # 横結合セルは先頭のみ
                    prev = c._tc
                rows.append(cells)
            lines += ["", md_table(rows), ""]
    return "\n".join(lines)


# ------------------------------------------------------------------ PDF
def pdf_to_md(path: Path) -> str:
    import pymupdf

    # pymupdf.layout（ONNX による自動レイアウト解析）は環境によってクラッシュするため無効にする
    if hasattr(pymupdf, "_layout_enabled"):
        pymupdf._layout_enabled = False
    doc = pymupdf.open(str(path))
    pages = []
    for pg in doc:
        tables = pg.find_tables().tables
        rects = [pymupdf.Rect(t.bbox) for t in tables]
        blocks = []
        for b in pg.get_text("blocks"):
            r = pymupdf.Rect(b[:4])
            if any(r.intersects(tr) for tr in rects):
                continue
            blocks.append((b[1], " ".join(b[4].split())))
        for t in tables:
            rows = [[cell_text(c or "") for c in row] for row in t.extract()]
            blocks.append((t.bbox[1], "\n" + md_table(rows) + "\n"))
        pages.append([s for _, s in sorted(blocks)])
    # ヘッダー・フッター除去: 半数以上のページに現れる短い行（数字を除いて比較）
    norm = lambda s: re.sub(r"\d+", "#", s)
    freq = Counter(norm(s) for p in pages for s in set(p) if len(s) < 80)
    noise = {k for k, v in freq.items() if len(pages) > 2 and v >= len(pages) / 2}
    out = []
    for i, p in enumerate(pages, 1):
        out.append(f"\n[p.{i}]\n")
        for s in p:
            if norm(s) in noise:
                continue
            if re.match(r"^\d+(\.\d+)*\.?\s+\S", s) and len(s) < 60:   # 番号付きの短い行は見出しとみなす
                depth = s.split()[0].rstrip(".").count(".") + 1
                out += ["", "#" * min(depth, 6) + " " + s, ""]
            else:
                out += [s, ""]
    return "\n".join(out)


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    md = docx_to_md(src) if src.suffix.lower() == ".docx" else pdf_to_md(src) if src.suffix.lower() == ".pdf" else None
    if md is None:
        raise SystemExit("対応形式は .docx / .pdf です（.doc は Word で .docx に保存し直してください）")
    md = re.sub(r"\n{3,}", "\n\n", md).strip() + "\n"
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(md, encoding="utf-8")
    heads = len(re.findall(r"^#+ ", md, re.M))
    tables = len(re.findall(r"^\|---", md, re.M))
    print(f"出力: {dst}（見出し {heads} / 表 {tables}）")


if __name__ == "__main__":
    main()
