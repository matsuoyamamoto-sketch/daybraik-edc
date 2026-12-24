"""スペックファイル検証ツール（試作）

  python spec_lint.py <spec.yaml> [--schema <schema.json>]

1. JSON Schema による構造検証
2. 参照整合性（OID の重複・存在しない参照）
3. EC-DSL 式の構文と参照先の検証
4. エディットチェックのテストケース実行（期待値との照合）
5. 規約上の警告（出典なし、AI 生成でレビュー前、テストに pass/fail の両方がない 等）
6. 使用終了（retired）の検査（後継の参照、使用中の要素からの参照、割付・起点への影響）
7. 出力の名前（データセット名・固定の列名・SAS のフォーマット名。DS-12 6 章）
8. 引用符のない値のうち、Python（PyYAML）と Rails（Psych）で読み込んだ値が変わるもの（12:30、1,000 など）
9. ロール（権限の範囲・盲検の区分・職務分離・標準のロール。access_check.py、OI-A11）

終了コード: エラーがあれば 1、警告のみなら 0
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter
from pathlib import Path

import jsonschema
import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ecdsl import (CTX_EVENT, CTX_GROUPS, CTX_REPEAT, CTX_ROW, CTX_TARGET_GROUP,  # noqa: E402
                   CTX_WINDOWS, SYSTEM_VALUES, DslError, parse, refs_of, run_check, walk)
from specio import event_form_oids, event_form_refs, index, item_retired, load_spec  # noqa: E402
import access_check  # noqa: E402

DEFAULT_SCHEMA = Path(__file__).resolve().parent.parent / "schema" / "study_spec.schema.json"


class Report:
    def __init__(self):
        self.errors, self.warnings, self.infos = [], [], []

    def err(self, where, msg):
        self.errors.append(f"[ERROR] {where}: {msg}")

    def warn(self, where, msg):
        self.warnings.append(f"[WARN ] {where}: {msg}")

    def info(self, where, msg):
        self.infos.append(f"[INFO ] {where}: {msg}")


def check_schema(spec, schema, r: Report):
    v = jsonschema.Draft202012Validator(schema, format_checker=jsonschema.FormatChecker())
    for e in sorted(v.iter_errors(spec), key=lambda e: list(e.absolute_path)):
        path = "/".join(str(p) for p in e.absolute_path) or "(root)"
        msg = e.message
        if "': None" in msg and "is not valid under any" in msg:
            msg += "\n        → 1 行形式（{ja: ..., en: ...}）の値に半角カンマがあり、そこで分割された可能性があります。値を引用符で囲んでください"
        r.err(f"schema {path}", msg)


def check_summary_items(f, g, r: Report):
    """入力画面でたたんだ行の要約に出す項目（summary_items）: その項目グループの項目であること。繰り返さないグループでは使わない"""
    if "summary_items" not in g:
        return
    where = f"forms/{f['oid']}/{g['oid']}"
    own = {it["oid"] for it in g["items"]}
    for oid in g["summary_items"]:
        if oid not in own:
            r.err(where, f"要約の項目（summary_items）'{oid}' がこの項目グループにありません")
    if not g.get("repeating"):
        r.warn(where, "summary_items は繰り返す項目グループ（repeating: true）でだけ使います（入力画面でたたんだ行の要約）")


NAMING_SUFFIX = {"date": "DAT", "partial_date": "DAT", "datetime": "DAT", "time": "TIM"}


def check_naming(f, it, where, r: Report):
    """項目 OID の命名ルール（spec ガイド 4.1。2026-12-14）。合わなければ警告（取り込み・公開はできる）。
    標準の名前（CDASHIG の変数名・CT の検査コード）は cdash に書き、OID と同じにする。ほかはフォームの domains のどれかで始める。
    日付は DAT、時刻は TIM で終える"""
    oid, cdash = it["oid"], it.get("cdash")
    if cdash:
        if cdash != oid:
            r.warn(where, f"項目 OID が cdash の名前 {cdash} と違います（標準の名前の項目は OID を cdash と同じにします。spec ガイド 4.1）")
    elif f.get("domains") and not any(oid.startswith(d) for d in f["domains"]):
        r.warn(where, f"項目 OID がフォームの domains（{'・'.join(f['domains'])}）のどれでも始まりません"
                      "（固有の項目はドメイン＋語幹、標準の名前は cdash に書きます。spec ガイド 4.1）")
    suffix = NAMING_SUFFIX.get(it["data_type"])
    if suffix and not oid.endswith(suffix):
        kind = "時刻" if suffix == "TIM" else "日付"
        r.warn(where, f"{kind}の項目の OID は {suffix} で終えます（spec ガイド 4.1）")


def dup(seq, where, r: Report):
    for k, n in Counter(seq).items():
        if n > 1:
            r.err(where, f"OID '{k}' が {n} 回定義されています")


ai_count = Counter()


def report_ai(r: Report):
    if sum(ai_count.values()):
        detail = " / ".join(f"{k} {v}" for k, v in ai_count.items() if v)
        r.warn("origin", f"AI 生成（origin: ai）の要素が {sum(ai_count.values())} 件あります（{detail}）。"
                         "EDC で人のレビューが済むまで UAT に展開できません（URS-PRT-005）")


def check_refs(spec, r: Report):
    ai_count.clear()
    ix = index(spec)
    dup([c["oid"] for c in spec["codelists"]], "codelists", r)
    dup([e["oid"] for e in spec["events"]], "events", r)
    dup([f["oid"] for f in spec["forms"]], "forms", r)
    dup([c["oid"] for c in spec.get("edit_checks", [])], "edit_checks", r)

    for f in spec["forms"]:
        dup([g["oid"] for g in f["item_groups"]], f"forms/{f['oid']} item_groups", r)
        dup([it["oid"] for g in f["item_groups"] for it in g["items"]], f"forms/{f['oid']} items", r)
        if "source" not in f:
            r.warn(f"forms/{f['oid']}", "出典（source）がありません（URS-PRT-003）")
        if f.get("origin") == "ai":
            ai_count["フォーム"] += 1
        for g in f["item_groups"]:
            for it in g["items"]:
                where = f"forms/{f['oid']}/{it['oid']}"
                cl = it.get("codelist")
                if cl and cl not in ix["codelists"]:
                    r.err(where, f"コードリスト '{cl}' が存在しません")
                if it.get("origin", f.get("origin")) == "ai":   # 項目はフォームの origin を継承
                    ai_count["項目"] += 1
                check_naming(f, it, where, r)
                if not it.get("sdtm") and not it.get("not_submitted"):
                    r.warn(where, "SDTM 注釈（sdtm）も not_submitted もありません（aCRF が空欄になります）")
                for a in it.get("sdtm", []):
                    dom = a["domain"].removeprefix("SUPP")
                    if f.get("domains") and dom not in f["domains"]:
                        r.warn(where, f"注釈のドメイン {a['domain']} がフォームの domains {f['domains']} にありません")
                    fixed = a.get("fixed", {})
                    for k in fixed:
                        if not a["domain"].startswith("SUPP") and not k.startswith(a["domain"]):
                            r.err(where, f"fixed の変数 '{k}' がドメイン {a['domain']} の変数ではありません")
                        if k == a["variable"]:
                            r.err(where, f"fixed に収集する変数自身（{k}）は書けません")
                    if a.get("when") and re.search(r"\b[A-Z]{2}(ORRESU|DOSU)\b", a["when"]):
                        r.warn(where, "単位が when に書かれています。fixed に移してください（例: fixed: {LBORRESU: g/dL}）")
                    if it.get("unit") and a["variable"].endswith("ORRES") and f'{a["domain"]}ORRESU' not in fixed:
                        r.warn(where, f"単位付きの項目ですが {a['domain']}ORRESU の固定値（fixed）がありません")
                if it["data_type"] == "text" and it.get("ai_exposure") == "pass":
                    r.info(where, "自由記載を伏せ字（日付・電話・6 桁以上の番号）付きで AI に渡します。"
                                  "氏名が書かれうる項目なら redact にしてください")
                if it["data_type"] in ("date", "partial_date", "datetime") and it.get("ai_exposure") == "pass":
                    r.err(where, "日付項目を AI にそのまま渡すことはできません（URS-AI-002）。"
                                 "relative_date か mask にしてください")
                if it.get("ai_exposure") == "relative_date" and it["data_type"] not in ("date", "partial_date", "datetime"):
                    r.err(where, "relative_date は日付項目（date / partial_date / datetime）にだけ指定できます")
                if "allow_unknown" in it and it["data_type"] != "partial_date":
                    r.err(where, "allow_unknown（不明を許す範囲）は partial_date の項目にだけ指定できます")
                for key in ("show_if", "derivation"):
                    if key in it:
                        check_expr(it[key], f"{where}.{key}", ix, r)
        for g in f["item_groups"]:
            check_summary_items(f, g, r)

    used = set()
    for e in spec["events"]:
        oids = event_form_oids(e)
        for fo in sorted({x for x in oids if oids.count(x) > 1}):
            r.err(f"events/{e['oid']}", f"フォーム '{fo}' が forms に 2 回あります")
        if not oids and e["oid"] not in rand_trigger_events(spec):
            r.err(f"events/{e['oid']}", "forms が空です（フォームのない Visit にできるのは割付の Visit（randomization.trigger_event）だけです）")
        for fo in oids:
            used.add(fo)
            if fo not in ix["forms"]:
                r.err(f"events/{e['oid']}", f"フォーム '{fo}' が存在しません")
        check_window_anchor(spec, ix, e, r)
        if e.get("window", {}).get("interval_days") and not e.get("repeating"):
            r.warn(f"events/{e['oid']}", "interval_days は繰り返しイベント（repeating: true）でのみ意味があります")
        if e.get("repeating") and e.get("window") and not e["window"].get("interval_days"):
            r.warn(f"events/{e['oid']}", "繰り返しイベントのウィンドウに interval_days がありません（2 回目以降も同じ予定日で判定されます）")
    for fo in ix["forms"]:
        if fo not in used:
            r.warn(f"forms/{fo}", "どのイベントにも割り当てられていません")

    check_ai_reference(spec, ix, r)
    check_subject_dates(spec, ix, r)
    check_log_forms(spec, r)
    check_retired(spec, ix, r)
    check_export_names(spec, r)
    check_cutoff(spec, ix, r)
    return ix


# 出力（DS-12 6 章）。DB の edc_export_reserved_names・export_datasets・edc_export_format_name と同じ規則
EXPORT_RESERVED_COLUMNS = {"STUDYID", "SITEID", "SUBJID", "EXCLFL", "VISIT", "VISITNUM", "VISITREP", "IGSEQ", "NOTDONE",
                           "CUTONGO", "CUTITEMS", "FORMSTAT"}
EXPORT_RESERVED_DATASETS = {"SUBJECTS"}
# 割付の一覧（DS-09 決定 22。2026-12-17）。割付が 1 つの試験は randomization（id は R1）、群ごとの割付は randomizations の list。
# DB の edc_rand_designs、Ruby の EdcSpec::Randomizations と同じ形・同じ順
SINGLE_RAND_ID = "R1"


def rand_designs(spec):
    """[{id, stage, cohorts（None は群によらずすべての症例）, target（再割付の対象。1 段目は None）, design, where}]。
    割付のない spec は []。群の項目（cohort_item）のない randomizations の 1 段目は cohorts が None（すべての症例）"""
    rz = spec.get("randomization")
    if rz:
        return [{"id": SINGLE_RAND_ID, "stage": 1, "cohorts": None, "target": None, "design": rz, "where": "randomization"}]
    rs = spec.get("randomizations") or {}
    out = []
    for e in rs.get("list") or []:
        stage = e.get("stage", 1)
        cohorts = list(e.get("cohorts") or []) if stage == 1 and rs.get("cohort_item") else None
        out.append({"id": e.get("id"), "stage": stage, "cohorts": cohorts, "target": e.get("target") if stage > 1 else None,
                    "design": e, "where": f"randomizations/{e.get('id')}"})
    return out


def rand_stages(spec):
    """割付のある段（昇順）"""
    return sorted({d["stage"] for d in rand_designs(spec)})


# 前の段の群の因子（2 段目からの割付。DS-09 決定 23）: SYS.ARMCD は 1 段目の群、SYS.ARMCD2 は 2 段目の群…
_ARM_FACTOR = re.compile(r"^SYS\.ARMCD([2-5]?)$")
# 段ごとの割付日: SYS.RANDDT は 1 段目、SYS.RANDDT2 は 2 段目…
_RAND_DATE = re.compile(r"^SYS\.RANDDT([2-5]?)$")


def arm_factor_stage(item):
    """前の段の群の因子なら、その段（SYS.ARMCD は 1）。ほかは None"""
    m = _ARM_FACTOR.match(item or "")
    return int(m.group(1) or 1) if m else None


def rand_date_stage(ref):
    """段ごとの割付日のシステム値なら、その段（SYS.RANDDT は 1）。ほかは None"""
    m = _RAND_DATE.match(ref or "")
    return int(m.group(1) or 1) if m else None


def rand_fixed_arms(spec):
    """割付のない群の決まった群（randomizations.fixed_arms）"""
    return list((spec.get("randomizations") or {}).get("fixed_arms") or [])


def rand_trigger_events(spec):
    return [d["design"].get("trigger_event") for d in rand_designs(spec)]


# 割付の群のコードリスト（2026-12-17。DS-12 6.4）。1 段目の割付の群と割付のない群の決まった群から作り、spec の codelists には
# 書かない（予約の OID）。同じコードは最初のものだけ。2 段目からは段ごとに CL.ARM2…（DS-09 決定 23）。
# Ruby 版は web/lib/edc_spec/arm_codelist.rb
ARM_CODELIST_OID = "CL.ARM"
ARM_CODELIST_NAME = {"ja": "割付群", "en": "Arm"}
_ARM_CODELIST_RESERVED = re.compile(r"^CL\.ARM[2-5]?$")


def arm_codelist_oid(stage=1):
    return ARM_CODELIST_OID if stage == 1 else f"{ARM_CODELIST_OID}{stage}"


def arm_list(spec, stage=1):
    """段の群（割付の順に群の順、1 段目はその後に決まった群）。[{code, name}]（同じコードは最初のものだけ）"""
    out, seen = [], set()
    arms = [a for d in rand_designs(spec) if d["stage"] == stage for a in d["design"].get("arms") or []]
    if stage == 1:
        arms += rand_fixed_arms(spec)
    for a in arms:
        code = str(a.get("code", ""))
        if code not in seen:
            seen.add(code)
            out.append({"code": code, "name": a.get("name")})
    return out


def arm_codelist(spec, stage=1):
    """段の群のコードリスト（コード = 群のコード、表示 = 群の名前）。その段の割付のない spec は None"""
    arms = arm_list(spec, stage)
    if not arms:
        return None
    name = ARM_CODELIST_NAME if stage == 1 else {"ja": f"割付群（{stage} 段目）", "en": f"Arm (stage {stage})"}
    return {"oid": arm_codelist_oid(stage), "name": name, "data_type": "text",
            "items": [{"code": a["code"], "decode": a["name"]} for a in arms]}


def arm_codelists(spec):
    """すべての段の群のコードリスト（段の順）"""
    return [cl for st in rand_stages(spec) if (cl := arm_codelist(spec, st))]


def export_datasets(spec):
    """データセット（名前, フォーム OID, 項目グループ OID の一覧）。フォームの繰り返さないグループはまとめて 1 つ（フォーム OID）、
    繰り返すグループは 1 つずつ（フォーム OID の先頭 6 文字 + R + 順番。繰り返すグループだけが 1 つのフォームはフォーム OID）"""
    out = []
    for f in spec.get("forms", []):
        flat = [g for g in f["item_groups"] if not g.get("repeating")]
        rep = [g for g in f["item_groups"] if g.get("repeating")]
        if flat:
            out.append((f["oid"], f["oid"], [g["oid"] for g in flat]))
        for n, g in enumerate(rep, 1):
            out.append((f["oid"] if not flat and len(rep) == 1 else f"{f['oid'][:6]}R{n}", f["oid"], [g["oid"]]))
    return out


def export_format_name(codelist_oid: str, numeric: bool) -> str:
    x = codelist_oid[3:]
    return ("" if numeric else "$") + "CL" + x + ("F" if x[-1:].isdigit() else "")


def check_export_names(spec, r: Report):
    for f in spec.get("forms", []):
        for g in f["item_groups"]:
            for it in g["items"]:
                if it["oid"] in EXPORT_RESERVED_COLUMNS:
                    r.err(f"forms/{f['oid']}/{it['oid']}",
                          "項目 OID が出力の固定の列名（STUDYID・SITEID・SUBJID・EXCLFL・VISIT・VISITNUM・VISITREP・IGSEQ・NOTDONE・"
                          "CUTONGO・CUTITEMS・FORMSTAT）と重なります（DS-12 6.2）")
    seen = Counter()
    for name, fo, _ in export_datasets(spec):
        seen[name] += 1
        if len(name) > 8:
            r.err(f"forms/{fo}", f"出力のデータセット名 {name} が 8 文字を超えます"
                                 "（SAS XPORT v5。フォーム OID が 6 文字以上なら、繰り返す項目グループは 9 個まで。DS-12 6.1）")
        if name in EXPORT_RESERVED_DATASETS:
            r.err(f"forms/{fo}", f"出力のデータセット名 {name} は症例のデータセットの名前と重なります（DS-12 6.1）")
    for name, n in seen.items():
        if n > 1:
            r.err("forms", f"出力のデータセット名 {name} が重なります（フォーム OID と、別のフォームの繰り返す項目グループの名前"
                           "「フォーム OID の先頭 6 文字 + R + 順番」。DS-12 6.1）")
    for c in spec.get("codelists", []):
        if _ARM_CODELIST_RESERVED.match(c["oid"]):
            r.err(f"codelists/{c['oid']}", f"コードリスト OID {c['oid']} は割付の群のコードリスト（randomization.arms から自動で作る）"
                                           "に予約しています。別の OID にします（DS-12 6.4）")
        fmt = export_format_name(c["oid"], c.get("data_type") == "integer")
        if len(fmt) > 32:
            r.err(f"codelists/{c['oid']}", f"SAS のフォーマット名 {fmt} が 32 文字を超えます（コードリスト OID を短くします。DS-12 6.4）")


# カットオフ（DS-12 決定 24）: 基準の日付（cutoff_date）と終了の日付（cutoff_end）。対応する項目・置き換える項目は同じデータセットの中
CUTOFF_DATE_TYPES = ("date", "partial_date", "datetime")


def cutoff_value_error(target, value, ix):
    """cutoff_end.set の値の誤り（なければ None）"""
    text = str(value)
    dt = target["data_type"]
    if dt in ("single_choice", "multi_choice"):
        cl = ix["codelists"].get(target.get("codelist"), {})
        codes = {str(c["code"]) for c in cl.get("items", []) if not c.get("retired")}
        parts = text.split(",") if dt == "multi_choice" else [text]
        if not all(x in codes for x in parts):
            return f"の値 {text} がコードリスト {target.get('codelist')} の使えるコードにありません"
    elif dt == "integer" and not re.fullmatch(r"-?[0-9]+", text):
        return f"の値 {text} が整数ではありません"
    elif dt == "float" and not re.fullmatch(r"-?[0-9]+(\.[0-9]+)?", text):
        return f"の値 {text} が数ではありません"
    elif dt == "text" and len(text) > target.get("length", 0):
        return f"の値が桁数 {target.get('length')} を超えます"
    elif dt in CUTOFF_DATE_TYPES + ("time",):
        return "は日付・時刻の項目です（置き換えられるのは文字・数・選択肢の項目）"
    return None


def check_cutoff(spec, ix, r: Report):
    forms = {f["oid"]: f for f in spec.get("forms", [])}
    for name, fo, group_oids in export_datasets(spec):
        f = forms[fo]
        items = [it for g in f["item_groups"] if g["oid"] in group_oids for it in g["items"]]
        own = {it["oid"]: it for it in items}
        defaults = [it["oid"] for it in items if it.get("cutoff_date") is True]
        if len(defaults) > 1:
            r.err(f"forms/{fo}", f"データセット {name} にデータセットの基準の日付（cutoff_date: true）が {len(defaults)} 個あります"
                                 f"（{'・'.join(defaults)}。1 つまで）")
        claimed = {}
        for it in items:
            where = f"forms/{fo}/{it['oid']}"
            cd, ce = it.get("cutoff_date"), it.get("cutoff_end")
            for key, val in (("cutoff_date", cd), ("cutoff_end", ce)):
                if val is not None and it["data_type"] not in CUTOFF_DATE_TYPES:
                    r.err(where, f"{key} は日付の項目（date / partial_date / datetime）にだけ指定できます")
            if cd is not None and ce is not None:
                r.err(where, "1 つの項目に cutoff_date と cutoff_end の両方は指定できません")
            for oid in (cd.get("items", []) if isinstance(cd, dict) else []):
                if oid == it["oid"]:
                    r.err(where, "cutoff_date.items に項目自身は書けません（基準の日付は自分にも対応します）")
                elif oid not in own:
                    r.err(where, f"cutoff_date.items の項目 '{oid}' が同じデータセット（{name}）にありません")
                elif own[oid].get("cutoff_date") is not None:
                    r.err(where, f"cutoff_date.items の項目 '{oid}' は別の基準の日付です")
                elif oid in claimed:
                    r.err(where, f"項目 '{oid}' が 2 つの基準の日付（{claimed[oid]}・{it['oid']}）の cutoff_date.items にあります")
                else:
                    claimed[oid] = it["oid"]
            for oid, value in ((ce.get("set") or {}).items() if isinstance(ce, dict) else []):
                target = own.get(oid)
                if oid == it["oid"]:
                    r.err(where, "cutoff_end.set に終了の日付自身は書けません（終了の日付は空にします）")
                elif target is None:
                    r.err(where, f"cutoff_end.set の項目 '{oid}' が同じデータセット（{name}）にありません")
                elif target.get("derivation"):
                    r.err(where, f"cutoff_end.set の項目 '{oid}' は自動計算の項目です")
                elif target.get("cutoff_date") is not None or target.get("cutoff_end") is not None:
                    r.err(where, f"cutoff_end.set の項目 '{oid}' はカットオフの日付の項目です")
                else:
                    msg = cutoff_value_error(target, value, ix)
                    if msg:
                        r.err(where, f"cutoff_end.set の '{oid}' {msg}")


def check_replaced_by(where, rb, self_key, exists, is_retired, r: Report):
    """後継（replaced_by）の検査。exists / is_retired は後継のキーを受け取る関数"""
    if rb is None:
        return
    if rb == self_key:
        r.err(where, "retired.replaced_by が自分自身です")
    elif not exists(rb):
        r.err(where, f"retired.replaced_by '{rb}' が存在しません")
    elif is_retired(rb):
        r.warn(where, f"後継 '{rb}' も使用終了です。最新の後継を指定してください")


def check_retired(spec, ix, r: Report):
    """使用終了（retired）の検査（基本設計書 2.4）。使用終了の要素は新規入力では表示しない"""
    forms, events = ix["forms"], ix["events"]

    for f in spec["forms"]:
        where = f"forms/{f['oid']}"
        if f.get("retired"):
            check_replaced_by(where, f["retired"].get("replaced_by"), f["oid"],
                              lambda k: k in forms, lambda k: bool(forms[k].get("retired")), r)
        else:
            its = [it for g in f["item_groups"] for it in g["items"]]
            if its and all(it.get("retired") for it in its):
                r.warn(where, "すべての項目が使用終了です。フォームごと使用終了（retired）にしてください")
        for g in f["item_groups"]:
            for it in g["items"]:
                if not it.get("retired"):
                    continue
                w = f"{where}/{it['oid']}"
                rb = it["retired"].get("replaced_by")
                if rb is not None:
                    rb = str(rb) if "." in str(rb) else f"{f['oid']}.{rb}"   # 同じフォームなら OID だけで書ける
                check_replaced_by(w, rb, f"{f['oid']}.{it['oid']}", lambda k: k in ix["items"],
                                  lambda k: item_retired(ix, k), r)
                if it.get("required"):
                    r.warn(w, "使用終了の項目に required: true があります（新規入力では表示しないため無効です）")

    for c in spec["codelists"]:
        codes = {str(i["code"]): i for i in c["items"]}
        for i in c["items"]:
            if i.get("retired"):
                rb = i["retired"].get("replaced_by")
                check_replaced_by(f"codelists/{c['oid']}/{i['code']}", None if rb is None else str(rb), str(i["code"]),
                                  lambda k: k in codes, lambda k: bool(codes[k].get("retired")), r)
        if all(i.get("retired") for i in c["items"]):
            users = [k for k, (_, _, it) in ix["items"].items()
                     if it.get("codelist") == c["oid"] and not item_retired(ix, k)]
            if users:
                r.err(f"codelists/{c['oid']}", f"すべての選択肢が使用終了ですが、使用中の項目 {', '.join(users)} が使っています")

    for e in spec["events"]:
        where = f"events/{e['oid']}"
        if e.get("retired"):
            check_replaced_by(where, e["retired"].get("replaced_by"), e["oid"],
                              lambda k: k in events, lambda k: bool(events[k].get("retired")), r)
            continue
        anc = e.get("window", {}).get("anchor")
        if anc in ix["items"] and item_retired(ix, anc):
            r.warn(where, f"ウィンドウの起点 '{anc}' が使用終了の項目です（新しい症例では予定が出ません）")
        for fo, ret in event_form_refs(e):
            if not ret:
                continue
            if forms.get(fo, {}).get("retired"):
                r.warn(f"{where}/{fo}", "フォームごと使用終了のため、この Visit での使用終了は要りません")
            else:
                check_replaced_by(f"{where}/{fo}", ret.get("replaced_by"), fo,
                                  lambda k: k in forms, lambda k: bool(forms[k].get("retired")), r)
        if event_form_refs(e) and all(forms.get(fo, {}).get("retired") or ret for fo, ret in event_form_refs(e)):
            r.warn(where, "すべてのフォームが使用終了です。Visit ごと使用終了（retired）にしてください")

    # 使用中の要素から使用終了の項目への参照
    def retired_refs(src):
        try:
            _, refs = parse(src)
        except DslError:
            return set()                   # 構文エラーは check_expr で報告する
        bases = {x.partition("@")[0] for x in refs}
        return {b for b in bases if b in ix["items"] and item_retired(ix, b)}

    for k, (f, _, it) in ix["items"].items():
        if item_retired(ix, k):
            continue
        for key in ("show_if", "derivation"):
            if key in it and (rr := retired_refs(it[key])):
                r.warn(f"forms/{f['oid']}/{it['oid']}.{key}",
                       f"使用終了の項目 {', '.join(sorted(rr))} を参照しています（新しい症例では空欄になります）")
    for ec in spec.get("edit_checks", []):
        if not ec.get("active", True):
            continue
        where = f"edit_checks/{ec['oid']}"
        if ec["target"] in ix["items"] and item_retired(ix, ec["target"]):
            r.warn(where, "target が使用終了の項目です。チェックを無効（active: false）にするか、後継の項目に付け替えてください")
        rr = retired_refs(ec["assert"]) | (retired_refs(ec["condition"]) if "condition" in ec else set())
        if rr:
            r.warn(where, f"使用終了の項目 {', '.join(sorted(rr))} を参照しています（新しい症例では判定不能（skip）になります）")

    cohort = (spec.get("randomizations") or {}).get("cohort_item")
    if not spec.get("randomization") and cohort in ix["items"] and item_retired(ix, cohort):
        r.err("randomizations", f"群の項目 '{cohort}' が使用終了の項目です（新しい症例を割り付けられません）")
    for d in rand_designs(spec):
        rz, w = d["design"], d["where"]
        if forms.get(rz.get("eligibility_form"), {}).get("retired"):
            r.err(w, f"eligibility_form '{rz['eligibility_form']}' が使用終了のフォームです")
        if events.get(rz["trigger_event"], {}).get("retired"):
            r.err(w, f"trigger_event '{rz['trigger_event']}' が使用終了の Visit です")
        if any(fo == rz.get("eligibility_form") and ret for fo, ret in event_form_refs(events.get(rz["trigger_event"], {}))):
            r.err(w, f"eligibility_form '{rz['eligibility_form']}' が trigger_event '{rz['trigger_event']}' で使用終了です")
        for fct in rz.get("factors", []):
            if fct["item"] in ix["items"] and item_retired(ix, fct["item"]):
                r.err(w, f"割付因子 '{fct['item']}' が使用終了の項目です（新しい症例を割り付けられません）")
        cond_item = target_item(d["target"])
        if cond_item in ix["items"] and item_retired(ix, cond_item):
            r.err(w, f"target.condition の項目 '{cond_item}' が使用終了の項目です（新しい症例を割り付けられません）")
    ai = spec["study"].get("ai", {})
    for key in ("reference_date", "reference_fallback"):
        v = ai.get(key)
        if v in ix["items"] and item_retired(ix, v):
            r.warn(f"study.ai.{key}", f"'{v}' が使用終了の項目です（新しい症例では起点が決まりません）")


def check_ai_reference(spec, ix, r: Report):
    """AI に渡す相対日の起点（study.ai.reference_date / reference_fallback）の検査。"""
    ai = spec["study"].get("ai", {})
    has_rand = bool(rand_designs(spec))
    default = "SYS.RANDDT" if has_rand else "SYS.ENRLDT"
    ref = ai.get("reference_date") or default
    fb = ai.get("reference_fallback")
    for key, v in (("reference_date", ai.get("reference_date")), ("reference_fallback", fb)):
        if not v:
            continue
        path = f"study.ai.{key}"
        if v.startswith("SYS."):
            if v not in SYSTEM_VALUES:
                r.err(path, f"システム値 '{v}' はありません（使えるもの: {', '.join(SYSTEM_VALUES)}）")
            elif v == "SYS.RANDDT" and not has_rand:
                r.err(path, "SYS.RANDDT（割付日）は randomization のある試験でだけ使えます")
            elif (k := rand_date_stage(v)) and k > 1 and k not in rand_stages(spec):
                r.err(path, f"{v}（{k} 段目の割付日）は {k} 段目の割付のある試験でだけ使えます")
        elif v not in ix["items"]:
            r.err(path, f"項目 '{v}' が存在しません")
        elif ix["items"][v][2]["data_type"] != "date":
            r.err(path, "相対日の起点は date 型の項目にしてください（部分日付は不可）")
    if fb and fb == ref:
        r.err("study.ai.reference_fallback", "reference_fallback が reference_date と同じです")
    if has_rand and ref != "SYS.RANDDT":
        r.warn("study.ai.reference_date",
               f"割付のある試験ですが、起点が '{ref}' です。Visit ウィンドウ（Day 1 = 割付日）と Day がずれます")
    if ref == "SYS.RANDDT" and not fb:
        r.warn("study.ai.reference_fallback",
               "起点が割付日のため、割付前の症例（スクリーニング脱落など）の日付は AI に渡せません。"
               "reference_fallback（同意取得日の項目など）を指定してください")


def check_window_anchor(spec, ix, e, r: Report):
    """Visit の予定の起点（events[].window.anchor。DS-05 7.2）の検査。日付（システム値か date 型の項目）だけを書く。"""
    anc = e.get("window", {}).get("anchor")
    if not anc:
        return
    where = f"events/{e['oid']}"
    if anc.startswith("SYS."):
        if anc not in SYSTEM_VALUES:
            r.err(where, f"window.anchor のシステム値 '{anc}' はありません（使えるもの: {', '.join(SYSTEM_VALUES)}）")
        elif anc == "SYS.RANDDT" and not rand_designs(spec):
            r.err(where, "window.anchor の SYS.RANDDT（割付日）は randomization のある試験でだけ使えます")
        elif (k := rand_date_stage(anc)) and k > 1 and k not in rand_stages(spec):
            r.err(where, f"window.anchor の {anc}（{k} 段目の割付日）は {k} 段目の割付のある試験でだけ使えます")
        return
    if anc in ix["events"]:
        r.err(where, f"window.anchor '{anc}' は Visit です。起点の日付（SYS.RANDDT・SYS.ENRLDT・date 型の項目）を書いてください")
        return
    if anc not in ix["items"]:
        r.err(where, f"window.anchor '{anc}' が存在しません")
        return
    f, g, it = ix["items"][anc]
    if it["data_type"] != "date":
        r.err(where, "window.anchor は date 型の項目にしてください（部分日付は不可）")
    if g.get("repeating"):
        r.err(where, "window.anchor に繰り返しの項目グループの項目は使えません")
    evs = [x for x in spec["events"] if f["oid"] in event_form_oids(x)]
    if len(evs) != 1 or evs[0].get("repeating") or evs[0]["type"] in ("log", "unscheduled"):
        r.err(where, f"window.anchor のフォーム '{f['oid']}' は、繰り返さない 1 つの Visit（log・unscheduled を除く）だけで使ってください"
                     f"（今: {', '.join(x['oid'] for x in evs) or 'なし'}）")
    elif evs[0]["oid"] == e["oid"]:
        r.warn(where, f"window.anchor '{anc}' がこの Visit のフォームの項目です（入力するまで予定が出ません）")


def check_log_forms(spec, r: Report):
    """log の Visit のフォームは繰り返しの項目グループ 1 つだけ（行ごとに入力完了にするため。DS-05 決定 12）。"""
    forms = {f["oid"]: f for f in spec.get("forms", [])}
    seen = set()
    for e in spec.get("events", []):
        if e["type"] != "log":
            continue
        for fo in event_form_oids(e):
            if fo in seen or fo not in forms:
                continue
            seen.add(fo)
            gs = forms[fo]["item_groups"]
            if len(gs) != 1 or not gs[0].get("repeating"):
                r.err(f"forms/{fo}", f"log の Visit（{e['oid']}）のフォーム '{fo}' は、繰り返しの項目グループ 1 つだけにしてください"
                                     "（行ごとに入力完了にするため。DS-05 決定 12）")


def check_subject_dates(spec, ix, r: Report):
    """症例の日付の項目（study.subjects の consent_date・treatment_end・observation_end。DS-05 4.2）の検査。"""
    c = spec["study"].get("subjects", {})
    o = c.get("observation_end")
    refs = [("study.subjects.consent_date", c.get("consent_date"), "date"),
            ("study.subjects.treatment_end", c.get("treatment_end"), "date")]
    if o:
        refs += [("study.subjects.observation_end.date", o["date"], "date"),
                 ("study.subjects.observation_end.reason", o["reason"], "choice"),
                 ("study.subjects.observation_end.withdrawal_date", o.get("withdrawal_date"), "date")]
    for path, v, kind in refs:
        if not v:
            continue
        if v not in ix["items"]:
            r.err(path, f"項目 '{v}' が存在しません")
            continue
        f, g, it = ix["items"][v]
        if kind == "date" and it["data_type"] != "date":
            r.err(path, "症例の日付は date 型の項目にしてください（部分日付は不可）")
        if kind == "choice" and it["data_type"] != "single_choice":
            r.err(path, "終了理由は選択肢（single_choice）の項目にしてください")
        if g.get("repeating"):
            r.err(path, "繰り返しの項目グループの項目は使えません")
        evs = [e for e in spec["events"] if f["oid"] in event_form_oids(e)]
        if len(evs) != 1 or evs[0].get("repeating") or evs[0]["type"] in ("log", "unscheduled"):
            r.err(path, f"フォーム '{f['oid']}' は、繰り返さない 1 つの Visit（log・unscheduled を除く）だけで使ってください"
                        f"（今: {', '.join(e['oid'] for e in evs) or 'なし'}）")
        if item_retired(ix, v):
            r.warn(path, f"'{v}' が使用終了の項目です（新しい症例では日付が入りません）")
    if o:
        fo = o["date"].split(".")[0]
        for k in ("reason", "withdrawal_date"):
            if o.get(k) and o[k].split(".")[0] != fo:
                r.err(f"study.subjects.observation_end.{k}", f"観察終了日（{o['date']}）と同じフォームの項目にしてください")
        cl = ix["items"][o["reason"]][2].get("codelist") if o["reason"] in ix["items"] else None
        if cl in ix["codelists"]:
            codes = {str(x["code"]) for x in ix["codelists"][cl]["items"]}
            for code in o["completed"]:
                if str(code) not in codes:
                    r.err("study.subjects.observation_end.completed", f"コード '{code}' が終了理由のコードリスト {cl} にありません")
        if c.get("treatment_end") == o["date"]:
            r.err("study.subjects.treatment_end", "治療終了日と観察終了日に同じ項目は使えません")


def check_where(ast, where, ix, r: Report):
    """行の絞り込み（REF where 条件）の検査。戻り値: 問題がなければ True"""
    ok = True
    for node in walk(ast):
        if node[0] != "where":
            continue
        src = node[1][1]
        base, _, ev = src.partition("@")
        if base not in ix["items"]:
            continue                      # 存在しない項目は参照の検査で報告する
        f, g, _ = ix["items"][base]
        if not g.get("repeating"):
            r.err(where, f"where の左側 {src} は繰り返し項目ではありません")
            ok = False
        for ref in refs_of(node[2]):
            b, _, e = ref.partition("@")
            if b not in ix["items"]:
                continue
            f2, g2, _ = ix["items"][b]
            if f2["oid"] == f["oid"] and g2["oid"] != g["oid"] and g2.get("repeating"):
                r.err(where, f"where の条件の {ref} は、{src} とは別の繰り返しグループ（{g2['oid']}）の項目です。行を対応づけられません")
                ok = False
            if g2["oid"] == g["oid"] and e and e != ev:
                r.err(where, f"where の条件の {ref} のイベント指定が左側（{src}）と異なります。条件側の @ は省略できます")
                ok = False
    return ok


def check_this(src, where, target, ix, r: Report):
    """this()（評価中の行の値）の検査: where の条件の中だけ、target と同じ繰り返しグループの項目だけ"""
    try:
        ast, _ = parse(src)
    except DslError:
        return False                       # 構文エラーは check_expr で報告する
    inside = set()
    for node in walk(ast):
        if node[0] == "where":
            inside |= {id(n) for n in walk(node[2])}
    tg = ix["items"][target][1] if target in ix["items"] else None
    found = False
    for node in walk(ast):
        if node[0] != "call" or node[1] != "this":
            continue
        found = True
        if id(node) not in inside:
            r.err(where, "this() は where の条件の中でだけ使えます")
        arg = node[2][0]
        if arg[0] != "ref":
            r.err(where, "this() の引数は項目の参照にしてください")
            continue
        base = arg[1].partition("@")[0]
        if base in ix["items"] and tg is not None and ix["items"][base][1]["oid"] != tg["oid"]:
            r.err(where, f"this({arg[1]}) は target（{target}）と同じ繰り返しグループの項目にしてください")
    if found and tg is not None and not tg.get("repeating"):
        r.err(where, f"this() を使うチェックの target（{target}）は繰り返し項目にしてください")
    return found


def check_expr(src, where, ix, r: Report):
    try:
        ast, refs = parse(src)
    except DslError as e:
        r.err(where, f"式の構文エラー: {e}  式: {src}")
        return False
    ok = check_where(ast, where, ix, r)
    for ref in refs:
        base, _, ev = ref.partition("@")
        if base.startswith("SYS."):
            if base not in SYSTEM_VALUES:
                r.err(where, f"システム値 '{base}' は定義されていません（使用可能: {', '.join(SYSTEM_VALUES)}）")
                ok = False
            continue
        if base not in ix["items"]:
            r.err(where, f"項目 '{base}' が存在しません")
            ok = False
        if ev and ev not in ix["events"]:
            r.err(where, f"イベント '{ev}' が存在しません")
            ok = False
    return ok


def check_visit_refs(ec, where, ix, r: Report):
    """評価中の Visit によって決まらない参照（DS-06 4.2）を警告する。
    @ のない別フォームの参照は、評価中の Visit にそのフォームがあればその値、なければ
    「そのフォームを使うイベントが 1 つだけで繰り返しでない」ときだけ値が決まる。それ以外は常に不明（skip）。"""
    form_t = ec["target"].split(".")[0]
    events = list(ix["events"].values())
    ev_t = [e for e in events if form_t in event_form_oids(e)]
    seen = set()
    for key in ("assert", "condition"):
        if key not in ec:
            continue
        try:
            _, refs = parse(ec[key])
        except DslError:
            continue
        for ref in refs:
            base, _, ev = ref.partition("@")
            if ev or base.startswith("SYS.") or base in seen:
                continue
            seen.add(base)
            form = base.split(".")[0]
            if form == form_t or all(form in event_form_oids(e) for e in ev_t):
                continue
            ev_f = [e for e in events if form in event_form_oids(e)]
            fixed = len(ev_f) == 1 and not (ev_f[0].get("repeating") or ev_f[0].get("type") == "unscheduled")
            if not fixed:
                lacking = [e["oid"] for e in ev_t if form not in event_form_oids(e)]
                r.warn(where, f"参照 '{base}' は Visit {', '.join(lacking)} で評価するとき値が決まらず、判定不能（skip）になります。"
                              f"'{base}@<イベント>' と書いてください")


def uses_visit(ec):
    """(in_window を使うか, 割付日が必要か)。in_window の起点は Visit ごとの window.anchor（check_window_anchor が確かめる）"""
    exprs = " ".join([ec["assert"], ec.get("condition", "")])
    return "in_window" in exprs, "SYS.RANDDT" in exprs


def check_edit_checks(spec, ix, r: Report):
    windows = {e["oid"]: e["window"] for e in spec["events"] if e.get("window")}
    groups = {k: v[1]["oid"] for k, v in ix["items"].items()}   # 行の対応づけに使う（項目 → グループ）
    rz = rand_designs(spec)
    for ec in spec.get("edit_checks", []):
        where = f"edit_checks/{ec['oid']}"
        if ec["target"] not in ix["items"]:
            r.err(where, f"target '{ec['target']}' が存在しません")
        need_ev, need_rand = uses_visit(ec)
        need_row = False
        n_err = len(r.errors)
        for key in ("assert", "condition"):
            if key in ec:
                need_row = check_this(ec[key], f"{where}.{key}", ec["target"], ix, r) or need_row
        this_ok = len(r.errors) == n_err
        if need_rand and not rz:
            r.err(where, "割付日（SYS.RANDDT）を使うチェックですが、randomization が定義されていません")
        for k in sorted({int(x) for x in re.findall(r"SYS\.RANDDT([2-5])\b", " ".join([ec["assert"], ec.get("condition", "")]))}):
            if rz and k not in {d["stage"] for d in rz}:
                r.err(where, f"{k} 段目の割付日（SYS.RANDDT{k}）を使うチェックですが、{k} 段目の割付がありません")
        if need_ev:
            form = ec["target"].split(".")[0]
            evs = [e["oid"] for e in spec["events"] if form in event_form_oids(e) and e.get("window")]
            if not evs:
                r.warn(where, f"フォーム {form} を含むイベントにウィンドウがなく、in_window() は常に判定不能（skip）になります")
        if ec.get("category") == "visit_window" and not ec.get("deviation"):
            r.warn(where, "Visit ウィンドウのチェックに deviation: true がありません（確認後に逸脱一覧へ載りません）")
        ok = check_expr(ec["assert"], f"{where}.assert", ix, r)
        if "condition" in ec:
            ok = check_expr(ec["condition"], f"{where}.condition", ix, r) and ok
        if ok and ec["target"] in ix["items"]:
            check_visit_refs(ec, where, ix, r)
        if ec.get("origin") == "ai":
            ai_count["チェック"] += 1
        tests = ec.get("tests", [])
        kinds = {t["expect"] for t in tests}
        if not {"pass", "fail"} <= kinds:
            r.warn(where, "テストケースに pass と fail の両方がありません（URS-EC-005）")
        if not (ok and this_ok):
            continue
        for i, t in enumerate(tests, 1):
            for k in t["data"]:
                base = k.partition("@")[0]
                if base not in ix["items"] and base not in SYSTEM_VALUES:
                    r.err(f"{where}.tests[{i}]", f"データのキー '{k}' が存在しない項目です")
            data = dict(t["data"])
            data[CTX_GROUPS] = groups
            if "row" in t:
                data.update({CTX_ROW: t["row"], CTX_TARGET_GROUP: groups.get(ec["target"])})
            elif need_row:
                r.err(f"{where}.tests[{i}]", "this() を使うチェックのテストには row（評価する行）が必要です")
            if "event" in t:
                form = ec["target"].split(".")[0]
                if t["event"] not in ix["events"]:
                    r.err(f"{where}.tests[{i}]", f"event '{t['event']}' が存在しません")
                elif form not in event_form_oids(ix["events"][t["event"]]):
                    r.warn(f"{where}.tests[{i}]", f"event {t['event']} にフォーム {form} がありません")
                data.update({CTX_EVENT: t["event"], CTX_REPEAT: t.get("repeat", 1), CTX_WINDOWS: windows})
            elif need_ev:
                r.err(f"{where}.tests[{i}]", "in_window() を使うチェックのテストには event（評価する Visit）が必要です")
            got = run_check(ec.get("condition"), ec["assert"], data)
            label = t.get("name", f"#{i}")
            if got != t["expect"]:
                r.err(f"{where}.tests[{label}]", f"期待 {t['expect']} に対して結果 {got}")
            else:
                r.info(f"{where}.tests[{label}]", f"OK（{got}）")


# 水準の条件の形（DS-09 4.2）: その因子の項目と定数の比較を and でつなぐか、「項目 in [定数, ...]」。DB（edc_rand_cond）と同じ規則
_RZ_CONST = r"(-?[0-9]+(?:\.[0-9]+)?|'[^'|]*')"    # 文字列は EC-DSL と同じ一重引用符
_RZ_ITEM = r'([A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})'
_RZ_IN = re.compile(r'^\s*' + _RZ_ITEM + r'\s+in\s+\[(.*)\]\s*$')
_RZ_LIST = re.compile(r'^\s*' + _RZ_CONST + r'(\s*,\s*' + _RZ_CONST + r')*\s*$')
_RZ_CMP = re.compile(r'^\s*' + _RZ_ITEM + r'\s*(==|!=|<=|>=|<|>)\s*' + _RZ_CONST + r'\s*$')


def rz_condition_ok(item: str, cond: str) -> bool:
    m = _RZ_IN.match(cond)
    if m:
        return m.group(1) == item and bool(_RZ_LIST.match(m.group(2)))
    for part in re.split(r'\s+and\s+', cond):
        m = _RZ_CMP.match(part)
        if not m or m.group(1) != item:
            return False
    return True


def check_randomization(spec, ix, r: Report):
    """割付（DS-09 4 章）。割付ごとの設計と、複数の割付（randomizations。決定 22・23）の群の項目・群・決まった群・段と対象"""
    if spec.get("randomization") and spec.get("randomizations"):
        r.err("randomizations", "randomization と randomizations は一緒に書けません（割付が 1 つなら randomization、群ごとの割付なら randomizations）")
    elif spec.get("randomizations"):
        check_rand_list(spec, ix, r)
    designs = rand_designs(spec)
    for d in designs:
        check_rand_design(d["design"], d["where"], ix, r, d["stage"])
    if designs and spec["study"]["blinding"] != "open":
        r.info(designs[0]["where"] if len(designs) == 1 else "randomizations", "盲検試験: 割付群は MCP・盲検ロールの出力から除外されます（URS-RND-008）")


def check_rand_list(spec, ix, r: Report):
    """複数の割付（DS-09 決定 22・23）: 割付の id、群の項目と 1 段目の群・決まった群、2 段目からの段と対象、段ごとの群のコード"""
    rs = spec["randomizations"]
    ids = [e["id"] for e in rs["list"]]
    for x in sorted({x for x in ids if ids.count(x) > 1}):
        r.err("randomizations", f"割付の id '{x}' が重複しています")
    if rs.get("cohort_item"):
        check_cohorts(spec, ix, r)
    else:
        check_no_cohort(spec, r)
    check_stages(spec, ix, r)
    check_stage_arms(spec, r)


def check_cohorts(spec, ix, r: Report):
    """群ごとの割付（DS-09 決定 22）: 群の項目・1 段目の割付ごとの群・決まった群"""
    rs = spec["randomizations"]
    where = "randomizations"
    item = rs["cohort_item"]
    codes = None
    it = ix["items"].get(item)
    if item.startswith("SYS."):
        r.err(where, "群の項目にシステム値は使えません（CRF の single_choice の項目にしてください）")
    elif not it:
        r.err(where, f"群の項目 '{item}' が存在しません")
    elif it[1].get("repeating"):
        r.err(where, "繰り返すグループの項目は群の項目にできません（1 症例 1 値でないため）")
    elif it[2]["data_type"] != "single_choice":
        r.err(where, f"群の項目 '{item}' は single_choice にしてください（値のコードが群）")
    else:
        cl = next((c for c in spec.get("codelists", []) if c["oid"] == it[2].get("codelist")), None)
        codes = [str(x["code"]) for x in cl["items"]] if cl else None
    owner = {}
    first = [e for e in rs["list"] if e.get("stage", 1) == 1]
    for e in first:
        w = f"{where}/{e['id']}"
        if not e.get("cohorts"):
            r.err(w, "群の項目（cohort_item）のある試験では、1 段目の割付に cohorts（この割付で割り付ける群）が要ります")
        for c in e.get("cohorts") or []:
            if codes is not None and c not in codes:
                r.err(w, f"群 '{c}' が群の項目 {item} のコードリストにありません")
            if c in owner:
                r.err(w, f"群 '{c}' が割付 {owner[c]} にもあります（1 段目の割付は群ごとに 1 つ）")
            else:
                owner[c] = e["id"]
    fixed = {}
    for fa in rand_fixed_arms(spec):
        c = fa["cohort"]
        w = f"{where}.fixed_arms[{c}]"
        if codes is not None and c not in codes:
            r.err(w, f"群 '{c}' が群の項目 {item} のコードリストにありません")
        if c in owner:
            r.err(w, f"群 '{c}' には割付 {owner[c]} があるため、決まった群は書けません")
        if c in fixed:
            r.err(w, "群が重複しています")
        fixed[c] = fa
    for c in codes or []:
        if c not in owner and c not in fixed:
            r.info(where, f"群 '{c}' には割付も決まった群もありません（出力の ARMCD・ARM は空）")
    parts = [f"{e['id']}: {'・'.join(e.get('cohorts') or [])}" for e in first]
    parts += [f"{fa['cohort']} は {fa['code']}" for fa in rand_fixed_arms(spec)]
    r.info(where, f"群ごとの割付: 群の項目 {item}（{'、'.join(parts)}）")


def check_no_cohort(spec, r: Report):
    """群の項目のない randomizations（群に分けずに再割付だけをする試験。決定 23）: 1 段目の割付は 1 つ、群・決まった群は書かない"""
    rs = spec["randomizations"]
    first = [e for e in rs["list"] if e.get("stage", 1) == 1]
    if len(first) != 1:
        r.err("randomizations", "群の項目（cohort_item）がないときは、1 段目の割付を 1 つにしてください（群ごとに割り付けるなら cohort_item を書きます）")
    for e in first:
        if "cohorts" in e:
            r.err(f"randomizations/{e['id']}", "群の項目（cohort_item）がないため、cohorts は書けません")
    if rand_fixed_arms(spec):
        r.err("randomizations.fixed_arms", "決まった群は群の項目（cohort_item）のある試験でだけ書けます")


_RZ_HEAD = re.compile(r"^\s*" + _RZ_ITEM)


def target_item(target):
    """再割付の対象の条件の項目（条件がなければ None）"""
    m = _RZ_HEAD.match((target or {}).get("condition") or "")
    return m.group(1) if m else None


def target_text(target, stage):
    """再割付の対象の説明（検査の情報・CRF 仕様書）"""
    t = target or {}
    parts = []
    if t.get("arms"):
        parts.append(f"{stage - 1} 段目の群 {'・'.join(t['arms'])}")
    if t.get("condition"):
        parts.append(t["condition"])
    return " かつ ".join(parts) or f"{stage - 1} 段目に割り付けたすべての症例"


def check_stages(spec, ix, r: Report):
    """2 段目からの割付（同じ症例の再割付。決定 23）: 段の並び・群は書かない・対象（直前の段の群と 1 つの項目の条件）"""
    rs = spec["randomizations"]
    stages = {e.get("stage", 1) for e in rs["list"]}
    blinded = spec["study"]["blinding"] != "open"
    for e in rs["list"]:
        st = e.get("stage", 1)
        w = f"randomizations/{e['id']}"
        if st == 1:
            if "target" in e:
                r.err(w, "target（再割付の対象）は 2 段目からの割付だけに書けます")
            continue
        if "cohorts" in e:
            r.err(w, "cohorts は 1 段目の割付だけに書けます（2 段目からは target で対象を書きます）")
        if st - 1 not in stages:
            r.err(w, f"{st - 1} 段目の割付がないため、{st} 段目の割付は書けません")
        t = e.get("target") or {}
        prev = {str(a["code"]) for d in rs["list"] if d.get("stage", 1) == st - 1 for a in d.get("arms") or []}
        for a in t.get("arms") or []:
            if prev and a not in prev:
                r.err(w, f"target.arms の群 '{a}' が {st - 1} 段目の割付の群にありません")
        if "condition" in t:
            check_target_condition(t["condition"], w, ix, r)
        if t.get("arms") and blinded:
            r.warn(w, f"盲検の試験で、前の段の群で {st} 段目の対象を決めています。対象かどうか（割付待ちなど）で、"
                      "盲検の人にも前の段の群が推測できます（画面は対象かだけを出し、理由と群は出しません。DS-09 決定 23）")
    check_target_overlap(rs, r)
    for st in sorted(x for x in stages if x > 1):
        parts = [f"{e['id']}（{target_text(e.get('target'), st)}）" for e in rs["list"] if e.get("stage", 1) == st]
        r.info("randomizations", f"{st} 段目の割付（再割付）: {'、'.join(parts)}")


def check_target_condition(cond, w, ix, r: Report):
    """再割付の対象の条件: 1 つの項目（CRF の繰り返さないグループの項目）の条件"""
    m = _RZ_HEAD.match(cond)
    item = m.group(1) if m else None
    if not item or not rz_condition_ok(item, cond):
        r.err(w, f"target.condition「{cond}」は使えない形です。1 つの項目と定数の比較を and でつなぐか、項目 in [...] にしてください"
                 "（計算・関数・or・2 つ以上の項目は使えない。DS-09 4.5）")
    elif item.startswith("SYS."):
        r.err(w, "target.condition にシステム値は使えません（CRF の項目にしてください）")
    elif item not in ix["items"]:
        r.err(w, f"target.condition の項目 '{item}' が存在しません")
    elif ix["items"][item][1].get("repeating"):
        r.err(w, "繰り返すグループの項目は target.condition に使えません（1 症例 1 値でないため）")


def _in_values(cond):
    """「項目 in [...]」の定数の集合（ほかの形は None）"""
    m = _RZ_IN.match(cond or "")
    return {x for x in re.findall(_RZ_CONST, m.group(2))} if m else None


def check_target_overlap(rs, r: Report):
    """同じ段の 2 つの割付の対象が重なりうる（重なった症例は割り付けられない）。前の段の群が重ならないか、
    同じ項目の in [...] の値が重ならなければ重ならない。分かる範囲で警告する"""
    by_stage = {}
    for e in rs["list"]:
        if e.get("stage", 1) > 1:
            by_stage.setdefault(e.get("stage", 1), []).append(e)
    for st, es in by_stage.items():
        for i, a in enumerate(es):
            for b in es[i + 1:]:
                ta, tb = a.get("target") or {}, b.get("target") or {}
                if ta.get("arms") and tb.get("arms") and not set(ta["arms"]) & set(tb["arms"]):
                    continue
                va, vb = _in_values(ta.get("condition")), _in_values(tb.get("condition"))
                if va is not None and vb is not None and target_item(ta) == target_item(tb) and not va & vb:
                    continue
                r.warn(f"randomizations/{b['id']}", f"{st} 段目の割付 {a['id']} と対象が重なるかもしれません"
                                                    "（両方に当たる症例は割り付けられません。target の群か条件で分けてください）")


def check_stage_arms(spec, r: Report):
    """段ごとの群のコード（出力の ARMCD・ARMCD2…）が割付をまたいで重ならない。1 段目の決まった群は同じコードなら同じ名前"""
    rs = spec["randomizations"]
    owners = {}
    for e in rs["list"]:
        st = e.get("stage", 1)
        arm_owner = owners.setdefault(st, {})
        col = "ARMCD" if st == 1 else f"ARMCD{st}"
        for a in e["arms"]:
            if a["code"] in arm_owner and arm_owner[a["code"]] != e["id"]:
                r.err(f"randomizations/{e['id']}", f"群のコード '{a['code']}' が割付 {arm_owner[a['code']]} の群と重なっています"
                                                   f"（出力の {col} で見分けるため、{st} 段目の群のコードは割付をまたいで別にしてください）")
            arm_owner.setdefault(a["code"], e["id"])
    arm_owner = owners.get(1, {})
    names = {}
    for fa in rand_fixed_arms(spec):
        w = f"randomizations.fixed_arms[{fa['cohort']}]"
        if fa["code"] in arm_owner:
            r.err(w, f"群のコード '{fa['code']}' が割付 {arm_owner[fa['code']]} の群と重なっています")
        elif fa["code"] in names and names[fa["code"]] != fa["name"]:
            r.err(w, f"群のコード '{fa['code']}' がほかの決まった群と同じで、名前が違います（同じ群なら名前も同じにしてください）")
        names.setdefault(fa["code"], fa["name"])


def check_rand_design(rz, where, ix, r: Report, stage=1):
    """1 つの割付の設計（方式・Visit・群・ブロック・因子）。stage はその割付の段（前の段の群の因子を確かめる）"""
    if rz["trigger_event"] not in ix["events"]:
        r.err(where, f"trigger_event '{rz['trigger_event']}' が存在しません")
    if rz.get("eligibility_form") and rz["eligibility_form"] not in ix["forms"]:
        r.err(where, f"eligibility_form '{rz['eligibility_form']}' が存在しません")
    codes = [a["code"] for a in rz["arms"]]
    if len(set(codes)) != len(codes):
        r.err(where, "群のコードが重複しています")
    total = sum(a["ratio"] for a in rz["arms"])
    for b in rz.get("block_sizes", []):
        if b % total:
            r.err(where, f"ブロックサイズ {b} が割付比の合計 {total} の倍数ではありません")
    seen = set()
    for fct in rz.get("factors", []):
        item = fct["item"]
        w = f"{where}.factors[{item}]"
        if item in seen:
            r.err(w, "因子が重複しています")
        seen.add(item)
        k = arm_factor_stage(item)
        if k is not None:
            if k >= stage:
                r.err(w, f"因子 {item}（{k} 段目の群）は {k + 1} 段目からの割付でだけ使えます")
            elif "levels" not in fct:
                r.info(w, f"{k} 段目の群のコードを水準とします（盲検の人には水準を出しません。DS-09 決定 23）")
        elif item.startswith("SYS."):
            if item != "SYS.SITE":
                r.err(w, "因子に使えるシステム値は SYS.SITE（症例の施設）と、2 段目からの割付の前の段の群（SYS.ARMCD・SYS.ARMCD2…）だけです")
            elif "levels" not in fct:
                r.info(w, "施設コードを水準とします")
        else:
            it = ix["items"].get(item)
            if not it:
                r.err(w, f"因子 '{item}' が存在しません")
                continue
            if it[1].get("repeating"):
                r.err(w, "繰り返すグループの項目は因子にできません（1 症例 1 値でないため）")
            if "levels" not in fct and it[2]["data_type"] != "single_choice":
                r.err(w, f"因子 '{item}' は single_choice ではないため levels が必要です")
        lcodes = [lv["code"] for lv in fct.get("levels", [])]
        if len(set(lcodes)) != len(lcodes):
            r.err(w, "水準のコードが重複しています")
        for lv in fct.get("levels", []):
            if "|" in lv["code"]:
                r.err(f"{w}.{lv['code']}", "水準のコードに | は使えません（層の名前の区切り）")
            if not rz_condition_ok(item, lv["condition"]):
                r.err(f"{w}.{lv['code']}",
                      f"条件「{lv['condition']}」は使えない形です。因子の項目と定数の比較を and でつなぐか、{item} in [...] にしてください"
                      "（計算・関数・or・ほかの項目は使えない。DS-09 4.2）")
        if "levels" in fct and len(fct["levels"]) < 2:
            r.err(w, "levels は 2 つ以上必要です")
    if rz["method"] == "list":
        r.info(where, "割付表方式: 割付表は非盲検統計担当者が画面から登録します（spec には書かない。URS-RND-010）")
    if rz["method"] == "permuted_block" and rz.get("factors"):
        r.warn(where, "permuted_block では factors を使いません（層別するなら stratified_block）")


def check_signatures(spec, ix, r: Report):
    """電子署名と SDV の設定（DS-10 3 章、5.1）"""
    st = spec["study"]
    gcp = st["regulatory_category"] == "gcp"
    sg = st.get("signatures", {})
    sig_on = sg.get("enabled", gcp)
    if gcp and sg.get("enabled") is False:
        r.warn("study.signatures", "GCP の試験で責任医師の署名を使わない設定です（URS-ESG。理由を記録してください）")
    if sig_on and sg.get("level", "subject") == "form":
        for oid in sg.get("forms", []):
            f = ix["forms"].get(oid)
            if not f:
                r.err("study.signatures.forms", f"フォーム '{oid}' が存在しません")
            elif f.get("retired"):
                r.warn("study.signatures.forms", f"フォーム '{oid}' は使用終了です")
    if sig_on:
        r.info("study.signatures", "責任医師の署名: " + (
            "症例ごと（全フォームが入力完了の後）" if sg.get("level", "subject") == "subject"
            else "フォームごと（" + "・".join(sg.get("forms", [])) + "）"))

    sd = st.get("sdv", {})
    sdv_on = sd.get("enabled", gcp)
    if gcp and sd.get("enabled") is False:
        r.warn("study.sdv", "GCP の試験で SDV を使わない設定です（モニタリング計画と合っているか確認してください）")
    flagged = [f["oid"] for f in spec["forms"] if f.get("sdv")] + [
        f"{f['oid']}/{it['oid']}" for f in spec["forms"] if not f.get("sdv")
        for g in f["item_groups"] for it in g["items"] if it.get("sdv")]
    if "full_first_subjects" in sd and not sdv_on:
        r.warn("study.sdv", "SDV を使わない試験では full_first_subjects は効きません")
    if flagged and not sdv_on:
        r.warn("forms", "SDV を使わない試験では sdv: true は効きません（study.sdv.enabled）")
    if sdv_on and not flagged and not sd.get("full_first_subjects"):
        r.warn("study.sdv", "SDV を使う設定ですが、対象（フォーム・項目の sdv: true、full_first_subjects）がありません")
    if sdv_on:
        r.info("study.sdv", f"SDV の対象: 印 {len(flagged)} 件"
               + (f"、各施設の最初の {sd['full_first_subjects']} 例は全項目" if sd.get("full_first_subjects") else ""))


# YAML の値で、Python（PyYAML）と Rails（Psych）で読み込んだ値が変わる書き方。引用符で囲めば、どちらも同じ文字列になる
# （spec/tests/test_ecdsl_diff.py の読み込みの突き合わせで見つけた。基本設計 5.3）
_YAML_AMBIGUOUS = [
    (re.compile(r"^[-+]?[0-9][0-9_]*(?::[0-5]?[0-9])+(?:\.[0-9_]*)?$"),
     "時刻・60 進数の形（Python は 12:30 を 750、Rails は 45000 と読み、どちらも時刻にならない）"),
    (re.compile(r"^[-+]?[0-9][0-9_]*(?:,[0-9_]*)+(?:\.[0-9_]*)?$"),
     "桁区切りの数の形（Python は文字列、Rails は数と読む）"),
]
_YAML_BOOL_NULL = {"yes", "no", "true", "false", "on", "off", "null"}
_PYYAML_BOOL_NULL = {w for b in _YAML_BOOL_NULL for w in (b, b.capitalize(), b.upper())}


def check_yaml_scalars(path, r: Report):
    """引用符のない値のうち、読み込むツールで値が変わるものをエラーにする"""
    try:
        root = yaml.compose(Path(path).read_text(encoding="utf-8"), Loader=yaml.SafeLoader)
    except yaml.YAMLError:
        return
    found, stack = [], [root] if root is not None else []
    while stack:
        n = stack.pop()
        if isinstance(n, yaml.MappingNode):
            stack += [x for kv in n.value for x in kv]
        elif isinstance(n, yaml.SequenceNode):
            stack += n.value
        elif isinstance(n, yaml.ScalarNode) and n.style is None:
            why = next((w for rx, w in _YAML_AMBIGUOUS if rx.match(n.value)), None)
            if why is None and n.value.lower() in _YAML_BOOL_NULL and n.value not in _PYYAML_BOOL_NULL:
                why = "大文字と小文字の混じった真偽値・null の形（Python は文字列、Rails は真偽値・null と読む）"
            if why:
                found.append((n.start_mark.line + 1, n.start_mark.column + 1, n.value, why))
    for line, col, v, why in sorted(found):
        r.err(f"YAML {line} 行 {col} 桁", f"値 {v} は引用符で囲んでください: {why}")


def main(argv=None):
    ap = argparse.ArgumentParser(description="スペックファイル検証")
    ap.add_argument("spec")
    ap.add_argument("--schema", default=str(DEFAULT_SCHEMA))
    ap.add_argument("-q", "--quiet", action="store_true", help="INFO を表示しない")
    ap.add_argument("--report", help="結果を UTF-8 のテキストファイルにも保存する")
    a = ap.parse_args(argv)

    try:
        spec = load_spec(a.spec)
    except yaml.YAMLError as e:
        m = getattr(e, "problem_mark", None)
        where = f"{m.line + 1} 行 {m.column + 1} 桁" if m else "不明"
        msg = (f"[ERROR] YAML の文法エラー（{where}）: {getattr(e, 'problem', e)}\n"
               "        → 1 行形式（{ja: ..., en: ...}）の値に「, 」や「: 」があると区切りとして読まれます。値を引用符で囲んでください")
        print(msg)
        if a.report:
            Path(a.report).write_text(msg + "\n", encoding="utf-8")
        return 1
    schema = json.loads(Path(a.schema).read_text(encoding="utf-8"))
    r = Report()
    check_yaml_scalars(a.spec, r)
    check_schema(spec, schema, r)
    if not r.errors:
        ix = check_refs(spec, r)
        check_edit_checks(spec, ix, r)
        check_randomization(spec, ix, r)
        check_signatures(spec, ix, r)
        access_check.check_spec_access(spec, r)
        report_ai(r)

    n_items = sum(len(g["items"]) for f in spec.get("forms", []) for g in f["item_groups"])
    lines = r.errors + r.warnings + ([] if a.quiet else r.infos) + [
        "", f"対象: {spec['study']['oid']}  フォーム {len(spec.get('forms', []))} / 項目 {n_items} / "
            f"エディットチェック {len(spec.get('edit_checks', []))}",
        f"結果: エラー {len(r.errors)} 件、警告 {len(r.warnings)} 件"]
    print("\n".join(lines))
    if a.report:
        Path(a.report).write_text("\n".join(r.errors + r.warnings + r.infos + lines[-3:]) + "\n", encoding="utf-8")
    return 1 if r.errors else 0


if __name__ == "__main__":
    sys.exit(main())
