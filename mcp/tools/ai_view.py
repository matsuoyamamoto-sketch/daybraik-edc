"""AI に返す値の変換（URS-MCP-007 / URS-AI-002）の参照実装。

Rails 実装は mcp/tests/ai_view_cases.yaml の全ケースで、この実装と同じ結果を返すこと。
規則の説明は mcp/docs/mcp_tool_design.md の 6 章。

    anchor, basis = resolve_anchor(study_ai, has_randomization, values)
    out = to_ai(value, item, codelists, anchor, lang="ja")
"""
from __future__ import annotations

import calendar
import datetime as dt
import re

DATE_TYPES = ("date", "partial_date", "datetime")
UNKNOWN_TOKENS = {"UNK", "UN", "UNKN", "UN-UN-UN", "UNK-UN-UN"}

# 自由記載（ai_exposure: pass）から伏せる表現。上から順に置換する
SCRUB_RULES = [
    ("[メール]", re.compile(r"[\w.+-]+@[\w-]+(\.[\w-]+)+")),
    ("[電話]", re.compile(r"(?<![\d-])0\d{1,4}-\d{1,4}-\d{3,4}(?![\d-])")),   # 日付より先に置換する
    ("[日付]", re.compile(r"(令和|平成|昭和|R|H|S)\s?\d{1,2}\s?[年./-]\s?\d{1,2}\s?[月./-]\s?\d{1,2}\s?日?")),
    ("[日付]", re.compile(r"(?<![\d-])\d{4}\s?[年./-]\s?\d{1,2}\s?[月./-]\s?\d{1,2}\s?日?")),
    ("[日付]", re.compile(r"(?<![\d-])\d{4}\s?[年./-]\s?\d{1,2}\s?月?(?![\d-])")),
    ("[日付]", re.compile(r"(?<![\d/])\d{1,2}\s?月\s?\d{1,2}\s?日")),
    ("[日付]", re.compile(r"(?<![\d/.-])\d{1,2}/\d{1,2}(?![\d/])")),
    ("[番号]", re.compile(r"(?<!\d)\d{6,}(?!\d)")),
]


def scrub(text: str) -> str:
    for repl, pat in SCRUB_RULES:
        text = pat.sub(repl, text)
    return text


# ------------------------------------------------------------ クエリ下書きの文面の検査（query_draft_plan）
# 施設向けの文面では日付を「発現日」「転帰日」など項目名で示す（確認事項 No.7 で決定）。
# 実日付も相対日（Day n）も書かない。Day n は DM 向けの判断理由（reason）にだけ書く。
DAY_PATTERNS = [
    re.compile(r"\bday\s?-?\d+\b", re.I),
    re.compile(r"第\s?-?\d+\s?日"),
    re.compile(r"(?<![A-Za-z0-9])D-?\d{1,4}(?![\d.])"),
]
BLINDED_WORDS = ["プラセボ", "placebo", "実薬", "割付群", "割付け群", "割り付け群", "投与群", "対照群"]


def check_query_text(text: str, blinded: bool, arm_terms: list[str] | None = None) -> list[str]:
    """クエリ文の問題を返す（query_draft_plan の除外理由）。空リストなら問題なし。"""
    issues = []
    if scrub(text).count("[日付]") > text.count("[日付]"):
        issues.append("real_date_in_text")
    if any(p.search(text) for p in DAY_PATTERNS):
        issues.append("day_in_text")
    if blinded:
        words = BLINDED_WORDS + [t for t in (arm_terms or []) if len(t) >= 3]
        low = text.lower()
        if any(w.lower() in low for w in words):
            issues.append("blinded_term")
    return issues


# ------------------------------------------------------------ 起点
def default_reference(has_randomization: bool) -> str:
    return "SYS.RANDDT" if has_randomization else "SYS.ENRLDT"


def resolve_anchor(study_ai: dict, has_randomization: bool, values: dict):
    """症例ごとの起点。values には SYS.* と起点に使う FORM.ITEM の値（YYYY-MM-DD）を入れる。
    戻り値: (date | None, 'reference' | 'fallback' | 'none')"""
    ref = study_ai.get("reference_date") or default_reference(has_randomization)
    fb = study_ai.get("reference_fallback")
    for key, basis in ((ref, "reference"), (fb, "fallback")):
        if key and values.get(key):
            return dt.date.fromisoformat(values[key]), basis
    return None, "none"


# ------------------------------------------------------------ 相対日
def study_day(d: dt.date, anchor: dt.date) -> int:
    """Day 1 = 起点。Day 0 はない（起点の前日は Day -1）。SDTM の --DY と同じ。"""
    delta = (d - anchor).days
    return delta + 1 if delta >= 0 else delta


def relative(value: str, anchor: dt.date | None, data_type: str):
    v = value.strip()
    if v.upper() in UNKNOWN_TOKENS:
        return {"unknown": True}
    if anchor is None:
        return {"masked": True, "reason": "no_anchor"}
    time = None
    if "T" in v:
        v, time = v.split("T", 1)
        time = time[:5]
    parts = v.split("-")
    if len(parts) == 3 and all(p.isdigit() for p in parts):
        out = {"dy": study_day(dt.date.fromisoformat(v), anchor)}
        if time and data_type == "datetime" and re.fullmatch(r"[0-2]\d:[0-5]\d", time):
            out["time"] = time
        return out
    if len(parts) == 2 and all(p.isdigit() for p in parts):        # YYYY-MM
        y, m = int(parts[0]), int(parts[1])
        lo, hi = dt.date(y, m, 1), dt.date(y, m, calendar.monthrange(y, m)[1])
        return {"dy_min": study_day(lo, anchor), "dy_max": study_day(hi, anchor), "precision": "month"}
    if len(parts) == 1 and parts[0].isdigit() and len(parts[0]) == 4:  # YYYY
        y = int(parts[0])
        return {"dy_min": study_day(dt.date(y, 1, 1), anchor), "dy_max": study_day(dt.date(y, 12, 31), anchor),
                "precision": "year"}
    raise ValueError(f"日付として解釈できません: {value!r}")


# ------------------------------------------------------------ 値の変換
def exposure_of(item: dict) -> str:
    """ai_exposure の実効値（spec ガイド 6 章）。日付項目は pass を指定されても相対日にする（多重防御）。"""
    exp = item.get("ai_exposure")
    dtp = item["data_type"]
    if dtp in DATE_TYPES and exp in (None, "pass"):
        return "relative_date"
    if exp:
        return exp
    if item.get("identifiable"):
        return "mask"
    if dtp == "text":
        return "redact"
    return "pass"


def decode(code, codelist: dict, lang: str):
    for c in codelist["items"]:
        if str(c["code"]) == str(code):
            d = c["decode"]
            return {"code": c["code"], "decode": d.get(lang) or d["ja"] if isinstance(d, dict) else d}
    return {"code": code, "decode": "（コードリストにない値）"}


def to_ai(value, item: dict, codelists: dict, anchor: dt.date | None, lang: str = "ja", state: str = "value"):
    """state は item_data.state（value / not_done。DS-05 6.2）。未実施は値がなくても {not_done: true} で返す"""
    exp = exposure_of(item)
    if exp == "mask":
        return {"masked": True, "reason": "identifiable" if item.get("identifiable") else "ai_exposure"}
    if state == "not_done":
        return {"not_done": True}
    if exp == "redact":
        return {"redacted": True, "present": value not in (None, "", [])}
    if value in (None, ""):
        return None
    if exp == "relative_date":
        return relative(str(value), anchor, item["data_type"])
    dtp = item["data_type"]
    if dtp == "single_choice":
        return decode(value, codelists[item["codelist"]], lang)
    if dtp == "multi_choice":
        return [decode(v, codelists[item["codelist"]], lang) for v in value]
    if dtp == "text":
        return scrub(str(value))
    return value
