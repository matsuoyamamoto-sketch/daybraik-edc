"""CRF 仕様書（Excel）出力ツール

  python spec_to_xlsx.py <spec.yaml> [--out <file.xlsx>] [--extraction <extraction.md>]

spec YAML から、人がレビューするための CRF 仕様書を出力する（URS-PRT-004）。
各シートにレビュー欄（結果・コメント）を設け、AI 生成（origin: ai）の行を色付けする。
表紙はロゴ・表題・文書の情報・署名欄（作成・承認）・凡例・シートの一覧。ページ設定は A4（表紙は縦で 1 ページ、ほかは横で幅を 1 ページに合わせ、
見出しの行を繰り返す）、下の欄に試験・ページ番号・シート名（2026-12-13 のユーザーの選択。EDC の Ruby 版も同じ）。

シート: 表紙 / SoA / イベント / フォーム一覧 / 項目定義 / コードリスト / エディットチェック / 割付設計 / 検証結果
        （--extraction 指定時）確認事項 / プロトコル外の追加  … 抽出メモの H 節・I 節の表を転記
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import sys
from pathlib import Path

from openpyxl import Workbook
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.datavalidation import DataValidation
from openpyxl.worksheet.page import PageMargins

sys.path.insert(0, str(Path(__file__).resolve().parent))
import spec_lint  # noqa: E402
from specio import event_form_refs, index, load_spec, retired_note, text  # noqa: E402

FONT = "Meiryo UI"
HEAD_FILL = PatternFill("solid", fgColor="D9D9D9")
AI_FILL = PatternFill("solid", fgColor="FFF2CC")
REVIEW_FILL = PatternFill("solid", fgColor="E2EFDA")
OPEN_FILL = PatternFill("solid", fgColor="FCE4D6")   # 未回答の確認事項
THIN = Side(style="thin", color="999999")
BORDER = Border(left=THIN, right=THIN, top=THIN, bottom=THIN)
REVIEW_COLS = ["レビュー結果", "レビューコメント"]
NAVY = "16325B"                                       # 画面のネイビー（web/app/javascript/theme.ts）
NAVY_FILL = PatternFill("solid", fgColor=NAVY)
KEY_FILL = PatternFill("solid", fgColor="E8EDF4")     # 表紙の見出しの列
NAVY_LINE = Border(bottom=Side(style="medium", color=NAVY))
# 表紙の左上のロゴ（logo/make_web_assets.py が作る印刷用の画像。画像か Pillow がなければ出さない）
LOGO = Path(__file__).resolve().parents[2] / "web" / "public" / "brand" / "daybraik-logo-print.png"
COVER_WIDTHS = [20, 30, 20, 24]                       # 表紙の列幅（B〜D を値の欄にまとめる）
SHEET_NOTES = {
    "SoA": "Visit × フォーム表",
    "イベント": "Visit の定義（ウィンドウ・繰り返し・使うフォーム）",
    "フォーム一覧": "フォームの一覧（ドメイン・項目数・使う Visit・記入上の注意・SDV）",
    "項目定義": "項目の定義（データ型・桁数・コードリスト・必須・表示条件・自動計算・CDASH）",
    "コードリスト": "選択肢（コード・表示）",
    "エディットチェック": "エディットチェック（判定式・クエリ文・テストケース）",
    "割付設計": "割付の方法・群・因子",
    "検証結果": "spec の検査の結果（エラー・警告）",
    "確認事項": "抽出メモの確認事項（未回答は色付き）",
    "プロトコル外の追加": "プロトコルにない追加の項目など",
}
# 幅の広いシートは横 2 ページに分け、左の列を各ページに繰り返す（同じ行の続きが次のページに来る順。2026-12-13 のユーザーの選択。
# 幅 1 ページでは項目定義が約 40% に縮んで読めないため）
WIDE_SHEETS = {"項目定義": "A:E", "エディットチェック": "A:B"}
LEGEND_REVIEW = ("OK / 要修正 / 削除 / 質問 から選ぶ（削除: 収集しない要素。行は消さずに印を付ける。"
                 "本番の後は削除でなく使用終了になる）")


def ja(v):
    return text(v, "ja")


def en(v):
    return v.get("en", "") if isinstance(v, dict) else ""


def src(s):
    if not s:
        return ""
    doc = s.get("document", "protocol")
    ver = f' v{s["version"]}' if s.get("version") else ""
    return f'{doc}{ver} §{s["section"]}' + (f' ({s["note"]})' if s.get("note") else "")


def dtype_text(it):
    """データ型の欄。partial_date は不明を許す範囲を添える（allow_unknown。省略時は日だけ）"""
    if it["data_type"] == "partial_date":
        return "partial_date（月日の不明可）" if it.get("allow_unknown") == "month_day" else "partial_date（日の不明可）"
    return it["data_type"]


def sdtm_text(it):
    if it.get("not_submitted"):
        return "[NOT SUBMITTED]"
    out = []
    for a in it.get("sdtm", []):
        if a["domain"].startswith("SUPP"):
            out.append(f'{a["qnam"]} in {a["domain"]}')
        else:
            out.append(f'{a["domain"]}.{a["variable"]}' + (f' when {a["when"]}' if a.get("when") else ""))
        out += [f'{a["domain"]}.{k} = {v}' for k, v in a.get("fixed", {}).items()]
    return "\n".join(out)


def md_section_table(md: str, prefix: str):
    """抽出メモ（Markdown）から、見出し '## <prefix>' の節にある最初の表を (見出し行, 行リスト) で返す。"""
    lines, inside, table = md.splitlines(), False, []
    for ln in lines:
        if ln.startswith("## "):
            if inside:
                break
            inside = ln[3:].lstrip().startswith(prefix)
            continue
        if inside:
            s = ln.strip()
            if s.startswith("|"):
                table.append([c.strip() for c in s.strip("|").split("|")])
            elif table:
                break
    if len(table) < 2:
        return None, []
    body = [r for r in table[2:] if any(r)]           # 2 行目は区切り（|---|）
    return table[0], body


def table_sheet(wb, title, headers, rows, widths, review=True, ai_col=None):
    ws = wb.create_sheet(title)
    hdr = headers + (REVIEW_COLS if review else [])
    ws.append(hdr)
    for r in rows:
        ws.append(list(r) + (["", ""] if review else []))
    for c in range(1, len(hdr) + 1):
        cell = ws.cell(row=1, column=c)
        cell.font = Font(name=FONT, bold=True, size=9)
        cell.fill = REVIEW_FILL if review and c > len(headers) else HEAD_FILL
        cell.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        cell.border = BORDER
        ws.column_dimensions[get_column_letter(c)].width = (widths + [12, 30])[c - 1] if c <= len(widths) + 2 else 12
    for row in ws.iter_rows(min_row=2, max_row=ws.max_row):
        is_ai = ai_col is not None and row[ai_col].value == "ai"
        for cell in row:
            cell.font = Font(name=FONT, size=9)
            cell.alignment = Alignment(vertical="top", wrap_text=True)
            cell.border = BORDER
            if is_ai and cell.column <= len(headers):
                cell.fill = AI_FILL
    if review and ws.max_row > 1:
        col = get_column_letter(len(headers) + 1)
        dv = DataValidation(type="list", formula1='"OK,要修正,削除,質問"', allow_blank=True)
        ws.add_data_validation(dv)
        dv.add(f"{col}2:{col}{ws.max_row}")
    ws.freeze_panes = "B2" if len(headers) > 3 else "A2"
    ws.auto_filter.ref = ws.dimensions
    return ws


def text_width(v) -> int:
    """表示の幅（全角は 2）。表紙の結合した欄の行の高さを決める"""
    import unicodedata
    return sum(2 if unicodedata.east_asian_width(ch) in "WFA" else 1 for ch in str(v))


def cover_sheet(wb, info_rows, sheet_names, legend=True):
    """表紙（先頭のシート）: ロゴ・表題・文書の情報・署名欄（作成・承認）・凡例・シートの一覧。info_rows は (見出し, 値)"""
    ws = wb.create_sheet("表紙", 0)
    st_font = lambda size, bold=False, color=None: Font(name=FONT, size=size, bold=bold, color=color)  # noqa: E731
    for i, w in enumerate(COVER_WIDTHS, start=1):
        ws.column_dimensions[get_column_letter(i)].width = w
    try:  # ロゴは Pillow があるときだけ（CI の venv にはない。セルの値は変わらない）
        from openpyxl.drawing.image import Image
        img = Image(str(LOGO)) if LOGO.exists() else None
    except ImportError:
        img = None
    if img is not None:
        img.height, img.width = 46, round(46 * img.width / img.height)
        ws.add_image(img, "A1")
    ws.row_dimensions[1].height = 40
    ws.row_dimensions[2].height = 6
    ws["A3"] = "CRF 仕様書"
    ws["A3"].font = st_font(22, True, NAVY)
    ws.row_dimensions[3].height = 34
    ws["A4"] = info_rows[0][1]                                         # 試験名
    ws["A4"].font = st_font(13, True, NAVY)
    ws["A4"].alignment = Alignment(wrap_text=True, vertical="center")
    ws.row_dimensions[4].height = 22 * max(1, -(-text_width(info_rows[0][1]) // 90))
    ws["A5"] = "試験スペック（spec YAML）から自動生成"
    ws["A5"].font = st_font(9, color="666666")
    for r in (3, 4, 5):
        ws.merge_cells(f"A{r}:D{r}")
    for c in range(1, 5):
        ws.cell(row=6, column=c).fill = NAVY_FILL
    ws.row_dimensions[6].height = 4
    row = 8

    def section(title):
        nonlocal row
        ws.cell(row=row, column=1, value=title).font = st_font(11, True, NAVY)
        for c in range(1, 5):
            ws.cell(row=row, column=c).border = NAVY_LINE
        ws.row_dimensions[row].height = 20
        row += 1

    def pair(key, value, key_fill=KEY_FILL):
        nonlocal row
        a = ws.cell(row=row, column=1, value=key)
        a.font, a.fill, a.border = st_font(10, True), key_fill, BORDER
        a.alignment = Alignment(vertical="center", wrap_text=True)
        b = ws.cell(row=row, column=2, value=value)
        b.font = st_font(10)
        b.alignment = Alignment(vertical="center", wrap_text=True)
        for c in range(2, 5):
            ws.cell(row=row, column=c).border = BORDER
        ws.merge_cells(start_row=row, start_column=2, end_row=row, end_column=4)
        ws.row_dimensions[row].height = 17 * max(1, -(-text_width(value) // 72))
        row += 1

    section("文書の情報")
    for k, v in info_rows:
        pair(k, v)
    row += 1
    section("作成・承認")                                             # レビュー者の署名欄は置かない（2026-12-13 のユーザーの指示）
    for c, h in enumerate(["役割", "氏名", "日付", "署名"], start=1):
        x = ws.cell(row=row, column=c, value=h)
        x.font, x.fill, x.border = st_font(10, True), KEY_FILL, BORDER
        x.alignment = Alignment(horizontal="center", vertical="center")
    row += 1
    for role in ["作成（DM）", "承認"]:
        ws.cell(row=row, column=1, value=role).font = st_font(10, True)
        for c in range(1, 5):
            ws.cell(row=row, column=c).border = BORDER
            ws.cell(row=row, column=c).alignment = Alignment(vertical="center")
        ws.row_dimensions[row].height = 30
        row += 1
    if legend:
        row += 1
        section("凡例")
        pair("黄色の行", "AI が生成した要素（origin: ai）", key_fill=AI_FILL)
        pair("レビュー結果", LEGEND_REVIEW)
    row += 1
    section("シートの一覧")
    for name in sheet_names:
        pair(name, SHEET_NOTES.get(name, ""))
    return ws


def page_setup(wb, footer_left):
    """ページ設定: A4。表紙は縦で 1 ページ（左右の中央）、ほかは横で幅を 1 ページ（WIDE_SHEETS は 2 ページ）に合わせ、
    見出しの行を繰り返す。下の欄は左に試験、中央にページ番号、右にシート名"""
    for ws in wb.worksheets:
        cover = ws.title == "表紙"
        ws.page_setup.paperSize = ws.PAPERSIZE_A4
        ws.page_setup.orientation = "portrait" if cover else "landscape"
        ws.sheet_properties.pageSetUpPr.fitToPage = True
        ws.page_setup.fitToWidth = 2 if ws.title in WIDE_SHEETS else 1
        ws.page_setup.fitToHeight = 1 if cover else 0
        if ws.title in WIDE_SHEETS:
            ws.print_title_cols = WIDE_SHEETS[ws.title]
            ws.page_setup.pageOrder = "overThenDown"
        ws.page_margins = PageMargins(left=0.4, right=0.4, top=0.5, bottom=0.6, header=0.3, footer=0.3)
        if cover:
            ws.print_options.horizontalCentered = True
        else:
            ws.print_title_rows = "1:1"
        for part, txt in ((ws.oddFooter.left, footer_left.replace("&", "&&")), (ws.oddFooter.center, "&P / &N"),
                          (ws.oddFooter.right, "&A")):
            part.text, part.size, part.font = txt, 8, f"{FONT},Regular"


def footer_text(spec) -> str:
    return f'{spec["study"]["oid"]}  CRF 仕様書  スペック版 {spec["spec_version"]}'


def sig_summary(st):
    sg = st.get("signatures", {})
    if not sg.get("enabled", st["regulatory_category"] == "gcp"):
        return "使わない"
    if sg.get("level", "subject") == "form":
        return "フォームごと（" + "、".join(sg.get("forms", [])) + "）"
    return "症例ごと（全フォームの入力完了後）"


def sdv_summary(st):
    sd = st.get("sdv", {})
    if not sd.get("enabled", st["regulatory_category"] == "gcp"):
        return "使わない"
    n = sd.get("full_first_subjects", 0)
    return "フォーム・項目の「SDV」列が ○ の項目" + (f"。各施設の最初の {n} 例は全項目" if n else "")


def build(spec, lint_report, extraction: str | None = None) -> Workbook:
    ix = index(spec)
    st = spec["study"]
    wb = Workbook()
    wb.remove(wb.active)

    # ---- 表紙の文書の情報（表紙はすべてのシートの後で先頭に入れる）
    p = st["protocol"]
    rows = [
        ("試験", ja(st["name"])),
        ("Study OID", st["oid"]),
        ("プロトコル", f'{p["number"]} v{p["version"]}' + (f' ({p["date"]})' if p.get("date") else "")),
        ("規制区分 / 盲検性", f'{st["regulatory_category"]} / {st["blinding"]}'),
        ("スペック版", spec["spec_version"]),
        ("出力日時", dt.datetime.now().strftime("%Y-%m-%d %H:%M")),
        ("責任医師の署名", sig_summary(st)),
        ("SDV", sdv_summary(st)),
        ("検証結果", f'エラー {len(lint_report.errors)} 件 / 警告 {len(lint_report.warnings)} 件（「検証結果」シート参照）'),
    ]

    # ---- SoA
    evs = spec["events"]
    def mark(e, fo):
        ref = dict(event_form_refs(e))
        return "" if fo not in ref else ("●（使用終了）" if ref[fo] else "●")
    soa_rows = [[f["oid"], ja(f["name"])] + [mark(e, f["oid"]) for e in evs] for f in spec["forms"]]
    w = table_sheet(wb, "SoA", ["Form", "フォーム名"] + [f'{e["oid"]}\n{ja(e["name"])}' for e in evs],
                    soa_rows, [10, 28] + [12] * len(evs), review=False)
    for row in w.iter_rows(min_row=2, min_col=3):
        for c in row:
            c.alignment = Alignment(horizontal="center", vertical="center")
    ev_rows = []
    for e in evs:
        win = e.get("window")
        ev_rows.append([e["oid"], ja(e["name"]), en(e["name"]), e["type"], e.get("visitnum", ""),
                        (f'{win["anchor"]} Day {win["target_day"]} (-{win.get("minus", 0)}/+{win.get("plus", 0)})'
                         + (f'、以降 {win["interval_days"]} 日ごと' if win.get("interval_days") else "")) if win else "",
                        "はい" if e.get("repeating") else "",
                        ", ".join(fo + ("（" + retired_note(ret, reason=False) + "）" if ret else "")
                                  for fo, ret in event_form_refs(e)), src(e.get("source")),
                        retired_note(e.get("retired"))])
    table_sheet(wb, "イベント", ["Event", "名称", "名称(英)", "種別", "VISITNUM", "Visit ウィンドウ", "繰り返し", "フォーム", "出典",
                               "使用終了"],
                ev_rows, [10, 22, 22, 11, 9, 26, 8, 30, 20, 24])

    # ---- フォーム一覧
    f_rows = []
    for f in spec["forms"]:
        n = sum(len(g["items"]) for g in f["item_groups"])
        visits = ", ".join(e["oid"] + ("（使用終了）" if dict(event_form_refs(e))[f["oid"]] else "")
                           for e in evs if f["oid"] in dict(event_form_refs(e)))
        f_rows.append([f["oid"], ja(f["name"]), en(f["name"]), ", ".join(f.get("domains", [])), n, visits,
                       ja(f.get("instructions")), src(f.get("source")), f.get("origin", ""), retired_note(f.get("retired")),
                       "○（全項目）" if f.get("sdv") else ""])
    table_sheet(wb, "フォーム一覧", ["Form", "名称", "名称(英)", "ドメイン", "項目数", "使用 Visit", "記入上の注意", "出典", "生成元",
                                 "使用終了", "SDV"],
                f_rows, [10, 22, 22, 10, 7, 22, 36, 20, 8, 24, 10], ai_col=8)

    # ---- 項目定義
    i_rows = []
    for f in spec["forms"]:
        no = 0
        for g in f["item_groups"]:
            for it in g["items"]:
                no += 1
                rng = it.get("range", {})
                i_rows.append([
                    f["oid"], g["oid"] + (" (繰返)" if g.get("repeating") else ""), no, it["oid"],
                    ja(it["label"]), en(it["label"]), dtype_text(it), it.get("length", ""),
                    it.get("significant_digits", ""), it.get("codelist", ""), ja(it.get("unit")),
                    (f'{rng.get("min", "")} - {rng.get("max", "")}' if rng else ""),
                    "○" if it.get("required") else "", it.get("show_if", ""), it.get("derivation", ""),
                    it.get("control", "auto"), "○" if it.get("identifiable") else "", it.get("ai_exposure", "(既定)"),
                    it.get("cdash", ""), sdtm_text(it), ja(it.get("help")), src(it.get("source") or f.get("source")),
                    it.get("origin", f.get("origin", "")),
                    retired_note(it.get("retired")) or ("（フォームが使用終了）" if f.get("retired") else ""),
                    "○" if it.get("sdv") else ("○（フォーム）" if f.get("sdv") else ""),
                ])
    table_sheet(wb, "項目定義",
                ["Form", "Item Group", "No", "Item OID", "ラベル", "ラベル(英)", "データ型", "桁数", "小数桁", "コードリスト",
                 "単位", "ハードレンジ", "必須", "表示条件", "自動計算", "入力方式", "個人特定", "AI 提供", "CDASH",
                 "SDTM 注釈", "ヘルプ", "出典", "生成元", "使用終了", "SDV"],
                i_rows, [8, 14, 5, 10, 22, 20, 12, 6, 6, 11, 8, 11, 5, 20, 20, 9, 7, 11, 9, 28, 20, 18, 7, 24, 11], ai_col=22)

    # ---- コードリスト
    c_rows = []
    for c in spec["codelists"]:
        ct = c.get("cdisc_ct", {})
        for i in c["items"]:
            c_rows.append([c["oid"], ja(c["name"]), c["data_type"], ct.get("codelist_code", ""), ct.get("version", ""),
                           i["code"], ja(i["decode"]), en(i["decode"]), i.get("submission_value", i["code"]),
                           retired_note(i.get("retired"))])
    # 割付の群のコードリスト（randomization.arms から自動。spec のコードリストの後。2026-12-17 のユーザーの決定）。2 段目からは段ごと
    for arm in spec_lint.arm_codelists(spec):
        for i in arm["items"]:
            c_rows.append([arm["oid"], ja(arm["name"]) + "（割付設計から自動）", arm["data_type"], "", "",
                           i["code"], ja(i["decode"]), en(i["decode"]), i["code"], ""])
    table_sheet(wb, "コードリスト", ["Codelist", "名称", "型", "CT Code", "CT 版", "コード", "表示(日)", "表示(英)", "提出値",
                                 "使用終了"],
                c_rows, [12, 20, 8, 10, 11, 16, 30, 28, 18, 24])

    # ---- エディットチェック
    e_rows = []
    for ec in spec.get("edit_checks", []):
        tests = ec.get("tests", [])
        def visit(t):
            parts = []
            if "event" in t:
                parts.append(t["event"] + (f' {t["repeat"]} 回目' if "repeat" in t else ""))
            if "row" in t:
                parts.append(f'{t["row"]} 行目を評価')
            return f'[{" / ".join(parts)}] ' if parts else ""
        tsum = "\n".join(f'{t["expect"]}: {visit(t)}' + json.dumps(t["data"], ensure_ascii=False) for t in tests)
        e_rows.append([ec["oid"], ja(ec.get("name")), ec.get("category", ""), ec["target"], ec.get("condition", ""),
                       ec["assert"], ja(ec["message"]), en(ec["message"]), ", ".join(ec.get("run_on", ["entry", "batch"])),
                       "逸脱一覧" if ec.get("deviation") else "",
                       "有効" if ec.get("active", True) else "無効", len(tests), tsum, src(ec.get("source")),
                       ec.get("origin", "")])
    table_sheet(wb, "エディットチェック",
                ["Check", "名称", "区分", "対象項目", "前提条件", "判定式（満たすべき条件）", "クエリ文(日)", "クエリ文(英)",
                 "実行", "確認後", "状態", "テスト数", "テストケース", "出典", "生成元"],
                e_rows, [12, 22, 11, 13, 20, 28, 34, 30, 10, 8, 6, 6, 48, 16, 7], ai_col=14)

    # ---- 割付設計（複数の割付は、群の項目・割付ごとの群か段と対象・設計・決まった群。DS-09 決定 22・23）
    def design_rows(rz):
        r_rows.append(["方法", {"permuted_block": "置換ブロック法", "stratified_block": "層別ブロック法", "minimization": "最小化法",
                                "list": "割付表方式"}.get(rz["method"], rz["method"]) + f'（{rz["method"]}）'])
        r_rows.append(["割付イベント", rz["trigger_event"]])
        r_rows.append(["適格性フォーム", rz.get("eligibility_form", "")])
        for a in rz["arms"]:
            r_rows.append([f'群 {a["code"]}', f'{ja(a["name"])}（比 {a["ratio"]}）'])
        if rz.get("block_sizes"):
            r_rows.append(["ブロックサイズ", ", ".join(map(str, rz["block_sizes"]))])
        for fct in rz.get("factors", []):
            k = spec_lint.arm_factor_stage(fct["item"])
            lv = "; ".join(f'{l["code"]}: {l["condition"]}' for l in fct.get("levels", [])) or (
                "施設コード" if fct["item"] == "SYS.SITE" else f"{k} 段目の群のコード" if k else "コードリストの各値")
            r_rows.append([f'因子 {fct["item"]}', f'重み {fct.get("weight", 1)} / 水準 {lv}'])
        if rz.get("minimization"):
            m = rz["minimization"]
            r_rows.append(["最小化法", f'不均衡指標 {m.get("imbalance", "range")} / p_best {m.get("p_best", "")}'])

    r_rows = []
    rs = spec.get("randomizations")
    if spec.get("randomization"):
        design_rows(spec["randomization"])
    elif rs:
        if rs.get("cohort_item"):
            r_rows.append(["群の項目", rs["cohort_item"]])
        for e in rs["list"]:
            st = e.get("stage", 1)
            if st > 1:
                r_rows.append([f'割付 {e["id"]}', f'{st} 段目（再割付）。対象: {spec_lint.target_text(e.get("target"), st)}'])
            elif rs.get("cohort_item"):
                r_rows.append([f'割付 {e["id"]}', f'群（{rs["cohort_item"]} の値）: {"・".join(e.get("cohorts") or [])}'])
            else:
                r_rows.append([f'割付 {e["id"]}', "1 段目（すべての症例）"])
            design_rows(e)
        for fa in rs.get("fixed_arms", []):
            r_rows.append([f'決まった群（群 {fa["cohort"]}）', f'{fa["code"]}: {ja(fa["name"])}（割付なし）'])
    if r_rows:
        r_rows.append(["注記", "割付表・乱数シードは本仕様書に含めない（非盲検統計担当者が EDC 画面で登録。URS-RND-010）"])
    table_sheet(wb, "割付設計", ["項目", "内容"], r_rows or [["割付", "なし"]], [22, 80])

    # ---- 検証結果
    l_rows = [[m.split("]")[0].strip("[ "), m.split("] ", 1)[1]] for m in lint_report.errors + lint_report.warnings]
    table_sheet(wb, "検証結果", ["区分", "内容"], l_rows or [["OK", "エラー・警告なし"]], [8, 110], review=False)

    # ---- 抽出メモからの転記（確認事項・プロトコル外の追加）
    if extraction is not None:
        hdr, body = md_section_table(extraction, "H.")
        if hdr:
            ws = table_sheet(wb, "確認事項", hdr, body, [5, 48, 22, 22, 48])
            st_col = next((i for i, h in enumerate(hdr) if h == "状態"), None)
            open_n = 0
            if st_col is not None:
                for row in ws.iter_rows(min_row=2, max_row=ws.max_row):
                    if not str(row[st_col].value or "").startswith("回答済み"):
                        open_n += 1
                        for c in row[:len(hdr)]:
                            c.fill = OPEN_FILL
            rows.append(("確認事項", f"{len(body)} 件（未回答 {open_n} 件。「確認事項」シート参照）"))
        hdr, body = md_section_table(extraction, "I.")
        if hdr:
            table_sheet(wb, "プロトコル外の追加", hdr, body, [40, 70])
            rows.append(("プロトコル外の追加", f"{len(body)} 件（「プロトコル外の追加」シート参照）"))
    cover_sheet(wb, rows, [w.title for w in wb.worksheets])
    page_setup(wb, footer_text(spec))
    return wb


def main(argv=None):
    ap = argparse.ArgumentParser(description="CRF 仕様書（Excel）出力")
    ap.add_argument("spec")
    ap.add_argument("--out")
    ap.add_argument("--extraction", help="抽出メモ（extraction.md）。確認事項・プロトコル外の追加のシートを加える")
    a = ap.parse_args(argv)

    spec = load_spec(a.spec)
    schema = json.loads(spec_lint.DEFAULT_SCHEMA.read_text(encoding="utf-8"))
    rep = spec_lint.Report()
    spec_lint.check_schema(spec, schema, rep)
    if rep.errors:
        for e in rep.errors:
            print(e)
        raise SystemExit("スキーマエラーがあるため出力しません。spec_lint.py で修正してください。")
    ix = spec_lint.check_refs(spec, rep)
    spec_lint.check_edit_checks(spec, ix, rep)
    spec_lint.check_randomization(spec, ix, rep)
    spec_lint.check_signatures(spec, ix, rep)
    spec_lint.report_ai(rep)

    out = Path(a.out or Path(a.spec).with_name(f'CRF仕様書_{spec["study"]["oid"]}.xlsx'))
    md = Path(a.extraction).read_text(encoding="utf-8") if a.extraction else None
    build(spec, rep, md).save(out)
    print(f"出力: {out}（エラー {len(rep.errors)} 件 / 警告 {len(rep.warnings)} 件）")


if __name__ == "__main__":
    main()
