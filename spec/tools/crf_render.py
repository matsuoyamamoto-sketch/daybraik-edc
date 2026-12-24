"""CRF 見本・注釈付き CRF（aCRF）出力ツール（試作）

  python crf_render.py <spec.yaml> [--mode blank|acrf] [--form OID] [--lang ja|en] [--out DIR] [--pdf]

  --mode blank : CRF 見本（空白 CRF）
  --mode acrf  : 注釈付き CRF（SDTM 注釈、CDISC MSG の配色に準拠）
  --form OID   : 指定フォームのみ（省略時は全フォーム。表紙・Visit×フォーム表を付ける）
  --pdf        : Edge / Chrome（ヘッドレス）で PDF 化し、しおり（フォーム別・Visit 別）を付ける

使用終了（retired）の要素は、CRF 見本では省き（施設が今入力するものだけを載せる）、
aCRF では灰色にして注記（プロトコルの版・後継・理由）を付けて残す（提出データに値が含まれるため）。

本番では Rails 側で同じ描画を行う。本ツールはスキーマの表現力の確認とレビュー用見本の作成に用いる。
"""
from __future__ import annotations

import argparse
import datetime as dt
import html
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from specio import event_form_refs, index, load_spec, retired_note, text  # noqa: E402

DOMAIN_NAMES = {
    "AE": "Adverse Events", "CM": "Concomitant/Prior Medications", "DM": "Demographics",
    "DS": "Disposition", "EX": "Exposure", "IE": "Inclusion/Exclusion Criteria Not Met",
    "LB": "Laboratory Test Results", "MH": "Medical History", "RS": "Disease Response and Clin Classification",
    "SS": "Subject Status", "TU": "Tumor/Lesion Identification", "TR": "Tumor/Lesion Results",
    "VS": "Vital Signs", "QS": "Questionnaires",
}
# CDISC Metadata Submission Guidelines で推奨される注釈の背景色（1 番目〜4 番目のドメイン）
DOMAIN_COLORS = ["#BFFFFF", "#FFFF96", "#96FF96", "#FFBE9B"]

L = {
    "ja": {"blank": "CRF 見本", "acrf": "注釈付き CRF（aCRF）", "visits": "使用 Visit", "soa": "Visit × フォーム表",
           "form": "フォーム", "req": "必須", "derived": "自動計算", "show_if": "表示条件", "unknown": "不明は UN", "unknown_day": "日が不明なら UN",
           "select": "選択", "row": "行", "repeat": "繰り返し記録", "generated": "出力日時", "spec": "スペック版",
           "protocol": "プロトコル", "legend": "凡例", "ns": "[NOT SUBMITTED]", "by_form": "フォーム別",
           "by_visit": "Visit 別", "note": "本書は試験スペックから自動生成したレビュー用見本です。",
           "retired": "使用終了"},
    "en": {"blank": "Blank CRF", "acrf": "Annotated CRF", "visits": "Visits", "soa": "Schedule of Forms",
           "form": "Form", "req": "Required", "derived": "Derived", "show_if": "Display condition",
           "unknown": "UN if unknown", "unknown_day": "UN if the day is unknown", "select": "Select", "row": "Row", "repeat": "Repeating record",
           "generated": "Generated", "spec": "Spec version", "protocol": "Protocol", "legend": "Legend",
           "ns": "[NOT SUBMITTED]", "by_form": "By Form", "by_visit": "By Visit",
           "note": "This document was generated automatically from the study specification for review.",
           "retired": "Retired"},
}

CSS = """
@page { size: A4; margin: 16mm 14mm 18mm 14mm;
  @bottom-left { content: var(--foot-left); font-size: 7.5pt; color: #444; }
  @bottom-center { content: counter(page) " / " counter(pages); font-size: 8pt; }
  @bottom-right { content: var(--foot-right); font-size: 7.5pt; color: #444; } }
* { box-sizing: border-box; }
body { font-family: "Yu Gothic UI", "Meiryo", sans-serif; font-size: 9.5pt; color: #000; margin: 0; }
.page { break-before: page; }
.page:first-of-type { break-before: auto; }
h1 { font-size: 20pt; margin: 60mm 0 6mm; text-align: center; }
h2.cover { font-size: 13pt; text-align: center; font-weight: normal; margin: 0 0 30mm; }
table.meta { margin: 0 auto; border-collapse: collapse; }
table.meta td { border: 1px solid #888; padding: 4px 10px; }
table.meta td:first-child { background: #eee; width: 40mm; }
.formhead { border-bottom: 2px solid #000; padding-bottom: 3px; margin-bottom: 6px; display: flex; justify-content: space-between; align-items: flex-end; }
.formhead .title { font-size: 13pt; font-weight: bold; }
.formhead .sub { font-size: 8pt; color: #333; text-align: right; }
.domains { margin: 4px 0 8px; }
.dombox { display: inline-block; border: 1px solid #000; padding: 2px 8px; margin-right: 6px; font-weight: bold; font-size: 9pt; }
.instr { font-size: 8.5pt; border-left: 3px solid #888; padding: 2px 8px; margin: 4px 0 8px; background: #f6f6f6; }
table.items.g { margin-top: 8px; }
table.items th.grph { font-weight: bold; background: #e8e8e8; padding: 3px 6px; font-size: 9.5pt; text-align: left; }
.grph .rep { font-weight: normal; font-size: 8pt; margin-left: 8px; }
table.items { width: 100%; border-collapse: collapse; margin-bottom: 4px; }
table.items td, table.items th { border: 1px solid #999; padding: 4px 6px; vertical-align: top; }
table.items th { background: #f2f2f2; font-size: 8.5pt; }
td.no { width: 7mm; text-align: center; color: #555; font-size: 8pt; }
td.lbl { width: 52mm; }
td.ann { width: 48mm; overflow-wrap: anywhere; } /* 項目 OID は 32 文字まで。入らなければ折り返す（2026-12-14） */
.req { color: #c00; font-weight: bold; margin-left: 2px; }
.help { display: block; font-size: 7.5pt; color: #555; margin-top: 2px; }
.cond { display: block; font-size: 7.5pt; color: #555; font-style: italic; margin-top: 2px; }
.box { display: inline-block; border: 1px solid #333; height: 5.5mm; vertical-align: middle; background: #fff; }
.digit { display: inline-block; border: 1px solid #333; width: 4.6mm; height: 5.5mm; margin-right: -1px; vertical-align: middle; }
.sep { margin: 0 2px; }
.unit { margin-left: 4px; }
.small { font-size: 7.5pt; color: #555; }
.opt { display: inline-block; margin-right: 12px; white-space: nowrap; }
.nw { white-space: nowrap; }
.optv { display: block; }
.derived { background: #eee; border: 1px dashed #888; padding: 2px 6px; font-size: 8pt; display: inline-block; }
.ab { display: inline-block; border: 1px solid #000; padding: 1px 5px; margin: 1px 0; font-size: 8pt; font-family: Arial, sans-serif; }
.ns { background: #ddd; }
.sv { font-family: Arial, sans-serif; font-size: 7.5pt; padding: 0 2px; border: 1px solid #000; margin-left: 2px; }
table.soa { border-collapse: collapse; width: 100%; }
table.soa th, table.soa td { border: 1px solid #888; padding: 3px 4px; text-align: center; font-size: 8.5pt; }
table.soa td.f { text-align: left; }
.legend .ab { margin-right: 8px; }
.marker { font-size: 1px; color: #fff; }
/* フォームの見出しを表のヘッダーにし、ページをまたぐ場合に各ページの先頭へ繰り返す */
/* 使用終了（aCRF のみ）: 灰色にして注記を付ける。SDTM 注釈は提出データに残るため色を保つ */
tr.ret > td, th.ret, td.ret { background: #f0f0f0; color: #777; }
.ret .box, .ret .digit { border-color: #aaa; background: #f0f0f0; }
.ret .ab { color: #000; }
.retc { color: #888; }
.retb { display: inline-block; border: 1px solid #888; color: #555; background: #fff; font-size: 7.5pt;
        font-weight: normal; padding: 0 4px; margin-left: 4px; white-space: nowrap; }
.retn { display: block; font-size: 7.5pt; color: #555; margin-top: 2px; }
table.formwrap { width: 100%; border-collapse: collapse; }
table.formwrap > thead { display: table-header-group; }
table.formwrap > thead > tr > td, table.formwrap > tbody > tr > td { padding: 0; border: none; }
table.items > thead { display: table-header-group; }
table.items tr { break-inside: avoid; }
"""


def esc(s) -> str:
    return html.escape(str(s))


def css_str(s) -> str:
    """CSS の文字列（\\ と " を逃がし、< は </style> にならないよう \\3c にする。プロトコル番号に " があっても体裁が崩れない）"""
    t = str(s).replace("\\", "\\\\").replace('"', '\\"').replace("<", "\\3c ").replace("\n", "\\a ")
    return f'"{t}"'


class Renderer:
    def __init__(self, spec, mode: str, lang: str):
        self.spec, self.mode, self.lang = spec, mode, lang
        self.ix = index(spec)
        self.t = L[lang]
        self.acrf = mode == "acrf"

    def tx(self, v):
        return text(v, self.lang)

    # ------------------------------------------------------------ helpers
    def visits_of(self, form_oid):
        return [e for e in self.events() if form_oid in self.event_forms(e)]

    @staticmethod
    def vret(e, form_oid):
        """この Visit でのフォームの使用終了（DS-03 6.2）。なければ None"""
        return dict(event_form_refs(e)).get(form_oid)

    # 使用終了の要素は aCRF だけに出す
    def shown(self, x) -> bool:
        return self.acrf or not x.get("retired")

    def forms(self):
        return [f for f in self.spec["forms"] if self.shown(f)]

    def event_forms(self, e):
        """Visit のフォーム。CRF 見本では、この Visit で使用終了にしたフォームも省く"""
        shown = {f["oid"] for f in self.forms()}
        return [fo for fo, ret in event_form_refs(e) if fo in shown and (self.acrf or not ret)]

    def events(self):
        return [e for e in self.spec["events"] if self.shown(e) and self.event_forms(e)]

    def items(self, g):
        return [it for it in g["items"] if self.shown(it)]

    def choices(self, cl):
        return [c for c in cl["items"] if self.shown(c)]

    def badge(self, x) -> str:
        """使用終了の印（aCRF のみ）"""
        return f'<span class="retb">{self.t["retired"]}</span>' if self.acrf and x.get("retired") else ""

    def choice(self, c) -> str:
        s = f'{esc(self.tx(c["decode"]))}{self.sv(c)}'
        if self.acrf and c.get("retired"):
            rb = c["retired"].get("replaced_by")
            to = f" → {esc(rb)}" if rb is not None else ""
            s = f'<span class="retc">{s}</span><span class="retb">{self.t["retired"]}{to}</span>'
        return s

    def dom_color(self, form, domain):
        doms = form.get("domains", [])
        d = domain.removeprefix("SUPP")
        i = doms.index(d) if d in doms else len(doms)
        return DOMAIN_COLORS[i % len(DOMAIN_COLORS)]

    def annotation(self, form, it) -> str:
        if it.get("not_submitted"):
            return f'<span class="ab ns">{self.t["ns"]}</span>'
        out = []
        for a in it.get("sdtm", []):
            if a["domain"].startswith("SUPP"):
                label = f'{a["qnam"]} in {a["domain"]}'
            else:
                label = a["variable"]
                if len(form.get("domains", [])) > 1 or a["domain"] not in form.get("domains", []):
                    label = f'{a["domain"]}.{label}' if not label.startswith(a["domain"]) else label
                if a.get("when"):
                    label += f' when {a["when"]}'
            color = self.dom_color(form, a["domain"])
            out.append(f'<span class="ab" style="background:{color}">{esc(label)}</span>')
            for var, val in a.get("fixed", {}).items():   # 固定値（印字された単位など）
                out.append(f'<span class="ab" style="background:{color}">{esc(f"{var} = {val}")}</span>')
        return "<br>".join(out)

    def digits(self, n):
        return "".join('<span class="digit"></span>' for _ in range(n))

    def widget(self, form, it, in_table: bool = False) -> str:
        dt_ = it["data_type"]
        unit = f'<span class="unit">{esc(self.tx(it["unit"]))}</span>' if it.get("unit") else ""
        if it.get("derivation"):
            return f'<span class="derived">{self.t["derived"]}</span>{unit}'
        if dt_ in ("integer", "float"):
            mx = it.get("range", {}).get("max")
            n = len(str(int(abs(mx)))) if mx is not None else 4
            w = self.digits(n)
            if dt_ == "float":
                w += '<span class="sep">.</span>' + self.digits(it.get("significant_digits", 1))
            return w + unit
        if dt_ in ("date", "partial_date"):
            w = ('<span class="nw">' + self.digits(4) + '<span class="sep">/</span>' + self.digits(2)
                 + '<span class="sep">/</span>' + self.digits(2) + '</span> <span class="small">(YYYY/MM/DD)</span>')
            if dt_ == "partial_date":  # 月日の不明は allow_unknown: month_day の項目だけ（省略時は日だけ）
                w += f'<span class="help">※{self.t["unknown" if it.get("allow_unknown") == "month_day" else "unknown_day"]}</span>'
            return w
        if dt_ == "datetime":
            return (self.digits(4) + "/" + self.digits(2) + "/" + self.digits(2) + "&nbsp;&nbsp;"
                    + self.digits(2) + ":" + self.digits(2))
        if dt_ == "time":
            return self.digits(2) + '<span class="sep">:</span>' + self.digits(2) + ' <span class="small">(HH:MM)</span>'
        if dt_ in ("single_choice", "multi_choice"):
            cl = self.ix["codelists"][it["codelist"]]
            cs = self.choices(cl)
            ctl = it.get("control", "auto")
            if dt_ == "single_choice" and ctl == "checkbox":
                return f'<span class="opt">☐ {self.choice(cs[0])}</span>'
            mark = "☐" if dt_ == "multi_choice" else "○"
            if ctl == "dropdown":
                opts = " / ".join(f'<span class="nw">{self.choice(c)}</span>'
                                  for c in cs)   # 選択肢とコード枠を途中で折り返さない
                return (f'<span class="box" style="width:40mm"></span> ▼ '
                        f'<span class="small">（{self.t["select"]}: {opts}）</span>')
            vertical = len(cs) > 3 or any(len(self.tx(c["decode"])) > 12 for c in cs)
            cls = "optv" if vertical else "opt"
            return "".join(f'<span class="{cls}">{mark} {self.choice(c)}</span>' for c in cs)
        # text
        if it.get("control") == "textarea" or it.get("length", 0) > 100:
            return '<span class="box" style="width:100%;height:11mm"></span>'
        if in_table:
            n = it.get("length", 20)
            if n <= 12:   # ID・コードなど短い欄は桁数から mm で幅を決める（% だと潰れる）
                return f'<span class="box" style="width:{max(14, n * 3 + 4)}mm"></span>'
            # 長い欄は列幅いっぱいに伸ばす（固定幅にすると日付などの列が押し縮められる）
            return '<span class="box" style="width:100%;min-width:30mm"></span>'
        width = min(100, max(20, it.get("length", 20)))
        return f'<span class="box" style="width:{width}%"></span>'

    def sv(self, c) -> str:
        if not self.acrf:
            return ""
        return f'<span class="sv">{esc(c.get("submission_value", c["code"]))}</span>'

    def label_cell(self, it) -> str:
        s = esc(self.tx(it["label"]))
        if it.get("required"):
            s += f'<span class="req" title="{self.t["req"]}">*</span>'
        if it.get("help"):
            s += f'<span class="help">{esc(self.tx(it["help"]))}</span>'
        if it.get("show_if"):
            s += f'<span class="cond">{self.t["show_if"]}: {esc(it["show_if"])}</span>'
        if it.get("derivation") and self.acrf:
            s += f'<span class="cond">= {esc(it["derivation"])}</span>'
        if self.acrf and it.get("retired"):
            s += f'<span class="retn">{esc(retired_note(it["retired"], self.lang))}</span>'
        return s

    # ------------------------------------------------------------ pages
    def form_page(self, form) -> str:
        visits = ", ".join(esc(e["oid"]) + (f'（{self.t["retired"]}）' if self.vret(e, form["oid"]) else "")
                           for e in self.visits_of(form["oid"])) or "-"
        head = (f'<span class="marker">§F:{form["oid"]}§</span><div class="formhead">'
                f'<div class="title">{esc(self.tx(form["name"]))} <span class="small">({form["oid"]})</span>'
                f'{self.badge(form)}</div>'
                f'<div class="sub">{self.t["visits"]}: {visits}</div></div>')
        h = []
        if self.acrf and form.get("retired"):
            h.append(f'<div class="instr">{esc(retired_note(form["retired"], self.lang))}</div>')
        if self.acrf and form.get("domains"):
            h.append('<div class="domains">' + "".join(
                f'<span class="dombox" style="background:{DOMAIN_COLORS[i % 4]}">{d} = {esc(DOMAIN_NAMES.get(d, d))}</span>'
                for i, d in enumerate(form["domains"])) + "</div>")
        if form.get("instructions"):
            h.append(f'<div class="instr">{esc(self.tx(form["instructions"]))}</div>')
        no = 0
        for g in form["item_groups"]:
            if not self.items(g):          # 項目がすべて使用終了のグループ（CRF 見本）は出さない
                continue
            if g.get("layout") == "table":
                h.append(self.table_group(form, g))
                continue
            # グループ見出しは表の thead に置く（ページをまたぐと続きのページの先頭にも出る）
            grph = self.group_head(g, 4 if self.acrf else 3)
            h.append(f'<table class="items{" g" if grph else ""}">'
                     + (f"<thead>{grph}</thead>" if grph else "") + "<tbody>")
            for it in self.items(g):
                no += 1
                ann = f'<td class="ann">{self.annotation(form, it)}</td>' if self.acrf else ""
                cls = ' class="ret"' if it.get("retired") else ""
                h.append(f'<tr{cls}><td class="no">{no}</td><td class="lbl">{self.label_cell(it)}</td>'
                         f'<td>{self.widget(form, it)}</td>{ann}</tr>')
            h.append("</tbody></table>")
        # 見出しを thead に置くと、フォームが複数ページにわたるとき各ページの先頭に繰り返される
        return (f'<section class="page form"><table class="formwrap"><thead><tr><td>{head}</td></tr></thead>'
                f'<tbody><tr><td>' + "\n".join(h) + "</td></tr></tbody></table></section>")

    def group_head(self, g, cols: int) -> str:
        """グループ見出しの行（ラベルも繰り返しもないグループは空）。"""
        if not (g.get("label") or g.get("repeating")):
            return ""
        lp, rp = ("（", "）") if self.lang == "ja" else ("(", ")")
        rep = f'<span class="rep">{lp}{self.t["repeat"]}{rp}</span>' if g.get("repeating") else ""
        return f'<tr><th class="grph" colspan="{cols}">{esc(self.tx(g.get("label", "")))}{rep}</th></tr>'

    def table_group(self, form, g) -> str:
        items = self.items(g)
        rc = {it["oid"]: ' class="ret"' if it.get("retired") else "" for it in items}
        grph = self.group_head(g, len(items) + 1)
        h = [f'<table class="items{" g" if grph else ""}"><thead>{grph}<tr><th>#</th>'
             + "".join(f'<th{rc[it["oid"]]}>{self.label_cell(it)}</th>' for it in items) + "</tr>"]
        if self.acrf:
            h.append('<tr><td class="no"></td>' + "".join(f"<td>{self.annotation(form, it)}</td>" for it in items) + "</tr>")
        h.append("</thead><tbody>")
        for r in range(1, g.get("sample_rows", 3) + 1):
            h.append(f'<tr><td class="no">{r}</td>'
                     + "".join(f'<td{rc[it["oid"]]}>{self.widget(form, it, in_table=True)}</td>' for it in items)
                     + "</tr>")
        h.append("</tbody>")
        h.append("</table>")
        return "\n".join(h)

    def cover(self) -> str:
        st = self.spec["study"]
        p = st["protocol"]
        rows = [
            (self.t["protocol"], f'{esc(p["number"])} v{esc(p["version"])}' + (f' ({esc(p["date"])})' if p.get("date") else "")),
            ("Study OID", esc(st["oid"])),
            (self.t["spec"], esc(self.spec["spec_version"])),
            (self.t["generated"], dt.datetime.now().strftime("%Y-%m-%d %H:%M")),
        ]
        h = ['<section class="page">',
             f'<h1>{self.t[self.mode]}</h1><h2 class="cover">{esc(self.tx(st["name"]))}</h2>',
             '<table class="meta">' + "".join(f"<tr><td>{k}</td><td>{v}</td></tr>" for k, v in rows) + "</table>",
             f'<p style="text-align:center;margin-top:20mm" class="small">{self.t["note"]}</p>']
        if self.acrf:
            h.append(f'<div class="legend" style="margin-top:10mm;text-align:center"><b>{self.t["legend"]}</b><br>'
                     f'<span class="ab" style="background:{DOMAIN_COLORS[0]}">VSORRES when VSTESTCD = SYSBP</span>'
                     f'<span class="ab" style="background:{DOMAIN_COLORS[1]}">AEIRR in SUPPAE</span>'
                     f'<span class="ab ns">{self.t["ns"]}</span>'
                     f'<span class="sv">Y</span> = submission value<br>'
                     f'<span class="retb">{self.t["retired"]}</span> = '
                     + ("使用終了（入力済みの値は提出データに含まれる。新規入力なし）" if self.lang == "ja"
                        else "retired (collected values remain in the submission; no new entry)") + '</div>')
        h.append("</section>")
        return "\n".join(h)

    def soa(self) -> str:
        evs = self.events()
        def rc(*xs):
            return ' class="ret"' if any(x.get("retired") for x in xs) else ""
        head = "".join(f'<th{rc(e)}>{esc(e["oid"])}{self.badge(e)}<br>'
                       f'<span class="small">{esc(self.tx(e["name"]))}</span></th>' for e in evs)
        rows = []
        for f in self.forms():
            cells = "".join(f'<td{rc(e, f, self.vret(e, f["oid"]) and {"retired": 1} or {})}>●</td>'
                            if f["oid"] in self.event_forms(e) else f"<td{rc(e, f)}></td>" for e in evs)
            rows.append(f'<tr><td class="f{" ret" if f.get("retired") else ""}">{esc(self.tx(f["name"]))} '
                        f'({f["oid"]}){self.badge(f)}</td>{cells}</tr>')
        return (f'<section class="page"><span class="marker">§SOA§</span><div class="formhead"><div class="title">'
                f'{self.t["soa"]}</div></div><table class="soa"><tr><th>{self.t["form"]}</th>{head}</tr>'
                + "".join(rows) + "</table></section>")

    def document(self, form_oid: str | None) -> str:
        st = self.spec["study"]
        foot_l = css_str(f'{st["oid"]} | {self.t["protocol"]} {st["protocol"]["number"]} v{st["protocol"]["version"]}')
        foot_r = css_str(self.t[self.mode])
        parts = []
        if form_oid:
            parts.append(self.form_page(self.ix["forms"][form_oid]))
        else:
            parts += [self.cover(), self.soa()]
            parts += [self.form_page(f) for f in self.forms()]
        return (f'<!doctype html><html lang="{self.lang}"><head><meta charset="utf-8">'
                f'<title>{esc(st["oid"])} {self.t[self.mode]}</title>'
                f'<style>:root{{--foot-left:{foot_l};--foot-right:{foot_r};}}{CSS}</style></head><body>'
                + "\n".join(parts) + "</body></html>")


# ---------------------------------------------------------------- PDF
def find_browser():
    for p in (os.environ.get("CRF_BROWSER"),
              r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
              r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
              r"C:\Program Files\Google\Chrome\Application\chrome.exe",
              shutil.which("msedge"), shutil.which("google-chrome"), shutil.which("chromium")):
        if p and Path(p).exists():
            return p
    return None


def to_pdf(html_path: Path, pdf_path: Path):
    br = find_browser()
    if not br:
        raise SystemExit("Edge / Chrome が見つかりません（環境変数 CRF_BROWSER で指定可）")
    pdf_path = pdf_path.resolve()  # ブラウザの作業フォルダは異なるため絶対パスで渡す
    with tempfile.TemporaryDirectory() as prof:
        subprocess.run([br, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                        f"--user-data-dir={prof}", f"--print-to-pdf={pdf_path}", html_path.resolve().as_uri()],
                       check=True, capture_output=True, timeout=180)
    if not pdf_path.exists():
        raise SystemExit(f"PDF が作成されませんでした: {pdf_path}")


def add_bookmarks(pdf_path: Path, spec, r: Renderer, single: bool):
    try:
        import pymupdf
    except ImportError:
        print("pymupdf が無いため、しおりは付けません")
        return
    doc = pymupdf.open(pdf_path)
    page_of = {}
    for i, pg in enumerate(doc):
        t = pg.get_text()
        for f in r.forms():
            key = f"§F:{f['oid']}§"
            if key in t and f["oid"] not in page_of:
                page_of[f["oid"]] = i + 1
        if "§SOA§" in t:
            page_of.setdefault("__SOA__", i + 1)
    if single:
        doc.close()
        return
    def mark(x):
        return f' [{r.t["retired"]}]' if x.get("retired") else ""
    forms = r.forms()
    toc = [[1, r.t["soa"], page_of.get("__SOA__", 1)], [1, r.t["by_form"], page_of[forms[0]["oid"]]]]
    toc += [[2, f'{r.tx(f["name"])} ({f["oid"]}){mark(f)}', page_of[f["oid"]]] for f in forms]
    toc.append([1, r.t["by_visit"], page_of[forms[0]["oid"]]])
    for e in r.events():
        efs = r.event_forms(e)
        toc.append([2, f'{e["oid"]}: {r.tx(e["name"])}{mark(e)}', page_of[efs[0]]])
        toc += [[3, f'{r.tx(r.ix["forms"][fo]["name"])} ({fo}){mark(r.ix["forms"][fo]) or mark({"retired": r.vret(e, fo)})}',
                 page_of[fo]] for fo in efs]
    doc.set_toc(toc)
    tmp = pdf_path.with_suffix(".tmp.pdf")
    doc.save(tmp, garbage=3, deflate=True)
    doc.close()
    try:
        tmp.replace(pdf_path)
    except PermissionError:
        tmp.unlink(missing_ok=True)
        raise SystemExit(f"{pdf_path} を上書きできません。PDF ビューアで開いている場合は閉じてから再実行してください。")


def main(argv=None):
    ap = argparse.ArgumentParser(description="CRF 見本・aCRF 出力")
    ap.add_argument("spec")
    ap.add_argument("--mode", choices=["blank", "acrf"], default="blank")
    ap.add_argument("--form", help="フォーム OID（省略時は全フォーム）")
    ap.add_argument("--lang", choices=["ja", "en"], default="ja")
    ap.add_argument("--out", default="output")
    ap.add_argument("--pdf", action="store_true")
    a = ap.parse_args(argv)

    spec = load_spec(a.spec)
    r = Renderer(spec, a.mode, a.lang)
    if a.form and a.form not in r.ix["forms"]:
        raise SystemExit(f"フォーム '{a.form}' がありません。候補: {', '.join(r.ix['forms'])}")
    if a.form and not r.shown(r.ix["forms"][a.form]):
        raise SystemExit(f"フォーム '{a.form}' は使用終了のため CRF 見本には出しません。aCRF（--mode acrf）で出力してください")
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    stem = f'{"aCRF" if a.mode == "acrf" else "CRF"}_{spec["study"]["oid"]}_{a.form or "ALL"}_{a.lang}'
    html_path = out / f"{stem}.html"
    html_path.write_text(r.document(a.form), encoding="utf-8")
    print(f"HTML: {html_path}")
    if a.pdf:
        pdf_path = out / f"{stem}.pdf"
        to_pdf(html_path, pdf_path)
        add_bookmarks(pdf_path, spec, r, single=bool(a.form))
        print(f"PDF : {pdf_path}")


if __name__ == "__main__":
    main()
