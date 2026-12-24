"""群ごとの割付のテスト（DS-09 決定 22。2026-12-17 のユーザーの決定「群は CRF の項目で決める」「割付なしの群に決まった群を書ける」
「1 つなら今のまま、複数なら一覧」）

  python spec/tests/test_cohort_rand.py

サンプル試験（spec/examples/sample_study.yaml）をメモリ上で群ごとの割付（randomizations）に書き換えて確かめる。
1. 正しい例: エラー・警告なし。割付の一覧（rand_designs）・群のコードリスト（1 段目の群と決まった群）・割付の Visit
2. 誤りの例（CASES）: 群の項目・割付の id と段・群・決まった群・群のコードの重なり・randomization と一緒に書く
3. JSON Schema: 割付に知らない属性・群のない割付・決まった群の形
4. CRF 仕様書（Excel）の割付のシート
test_speclint_diff.py が CASES を Ruby 版と比べる。
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import spec_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))


def cohort(s):
    """見本を群ごとの割付にする: 群の項目 DM.DMCOHORT（パート A・B・C）。パート B は見本の最小化法の割付 RB、
    パート C は置換ブロック法の割付 RC、パート A は割付なしで決まった群 XA"""
    s["codelists"].append({"oid": "CL.COHORT", "name": {"ja": "パート", "en": "Part"}, "data_type": "text",
                           "items": [{"code": c, "decode": {"ja": f"パート {c}", "en": f"Part {c}"}} for c in "ABC"]})
    dm = next(f for f in s["forms"] if f["oid"] == "DM")
    dm["item_groups"][0]["items"].append({"oid": "DMCOHORT", "label": {"ja": "パート", "en": "Part"}, "data_type": "single_choice",
                                          "codelist": "CL.COHORT", "control": "radio", "required": True, "cdash": "DMCOHORT",
                                          "sdtm": [{"domain": "DM", "variable": "ARMNRS"}]})
    rb = copy.deepcopy(s.pop("randomization"))
    rb = {"id": "RB", "cohorts": ["B"], **rb}
    rb["arms"] = [{"code": "BA", "name": {"ja": "XY-123 群", "en": "XY-123"}, "ratio": 1},
                  {"code": "BP", "name": {"ja": "プラセボ群", "en": "Placebo"}, "ratio": 1}]
    rc = {"id": "RC", "stage": 1, "cohorts": ["C"], "method": "permuted_block", "trigger_event": "RAND", "eligibility_form": "IE",
          "arms": [{"code": "CA", "name": {"ja": "XY-123 高用量群", "en": "XY-123 high dose"}, "ratio": 2},
                   {"code": "CP", "name": {"ja": "プラセボ群（パート C）", "en": "Placebo (Part C)"}, "ratio": 1}],
          "block_sizes": [3, 6]}
    s["randomizations"] = {"cohort_item": "DM.DMCOHORT",
                           "fixed_arms": [{"cohort": "A", "code": "XA", "name": {"ja": "XY-123 群（パート A）", "en": "XY-123 (Part A)"}}],
                           "list": [rb, rc]}
    return s


def rs(s):
    return s["randomizations"]


def entry(s, rid):
    return next(e for e in rs(s)["list"] if e["id"] == rid)


# (名前, 書き換え, 位置, エラーの文)
CASES = [
    ("randomization と一緒に書く", lambda s: s.update(randomization={k: v for k, v in entry(s, "RC").items()
                                                                          if k not in ("id", "stage", "cohorts")}),
     "randomizations", "randomization と randomizations は一緒に書けません（割付が 1 つなら randomization、群ごとの割付なら randomizations）"),
    ("群の項目がない", lambda s: rs(s).update(cohort_item="DM.NOPE"), "randomizations", "群の項目 'DM.NOPE' が存在しません"),
    ("群の項目がシステム値", lambda s: rs(s).update(cohort_item="SYS.SITE"), "randomizations",
     "群の項目にシステム値は使えません（CRF の single_choice の項目にしてください）"),
    ("群の項目が選択肢でない", lambda s: rs(s).update(cohort_item="DM.AGE"), "randomizations",
     "群の項目 'DM.AGE' は single_choice にしてください（値のコードが群）"),
    ("群の項目が繰り返しのグループ", lambda s: rs(s).update(cohort_item="AE.AESER"), "randomizations",
     "繰り返すグループの項目は群の項目にできません（1 症例 1 値でないため）"),
    ("割付の id の重複", lambda s: entry(s, "RC").update(id="RB"), "randomizations", "割付の id 'RB' が重複しています"),
    ("2 段目に群を書く", lambda s: entry(s, "RC").update(stage=2), "randomizations/RC",
     "cohorts は 1 段目の割付だけに書けます（2 段目からは target で対象を書きます）"),
    ("群のない 1 段目の割付", lambda s: entry(s, "RC").pop("cohorts"), "randomizations/RC",
     "群の項目（cohort_item）のある試験では、1 段目の割付に cohorts（この割付で割り付ける群）が要ります"),
    ("知らない群", lambda s: entry(s, "RC").update(cohorts=["C", "Z"]), "randomizations/RC",
     "群 'Z' が群の項目 DM.DMCOHORT のコードリストにありません"),
    ("群が 2 つの割付に", lambda s: entry(s, "RC").update(cohorts=["B", "C"]), "randomizations/RC",
     "群 'B' が割付 RB にもあります（1 段目の割付は群ごとに 1 つ）"),
    ("決まった群が知らない群", lambda s: rs(s)["fixed_arms"][0].update(cohort="Z"), "randomizations.fixed_arms[Z]",
     "群 'Z' が群の項目 DM.DMCOHORT のコードリストにありません"),
    ("割付のある群に決まった群", lambda s: rs(s)["fixed_arms"][0].update(cohort="B"), "randomizations.fixed_arms[B]",
     "群 'B' には割付 RB があるため、決まった群は書けません"),
    ("決まった群の重複", lambda s: rs(s)["fixed_arms"].append(copy.deepcopy(rs(s)["fixed_arms"][0])), "randomizations.fixed_arms[A]",
     "群が重複しています"),
    ("群のコードが割付をまたいで重なる", lambda s: entry(s, "RC")["arms"][1].update(code="BP"), "randomizations/RC",
     "群のコード 'BP' が割付 RB の群と重なっています（出力の ARMCD で見分けるため、1 段目の群のコードは割付をまたいで別にしてください）"),
    ("決まった群のコードが割付の群と重なる", lambda s: rs(s)["fixed_arms"][0].update(code="CA"), "randomizations.fixed_arms[A]",
     "群のコード 'CA' が割付 RC の群と重なっています"),
    ("決まった群のコードが同じで名前が違う", lambda s: (s["codelists"][-1]["items"].append({"code": "D", "decode": "パート D"}),
                                                rs(s)["fixed_arms"].append({"cohort": "D", "code": "XA", "name": "別の名前"})),
     "randomizations.fixed_arms[D]", "群のコード 'XA' がほかの決まった群と同じで、名前が違います（同じ群なら名前も同じにしてください）"),
    ("割付の Visit がない", lambda s: entry(s, "RC").update(trigger_event="NOPE"), "randomizations/RC", "trigger_event 'NOPE' が存在しません"),
    ("割付ごとのブロックサイズ", lambda s: entry(s, "RC").update(block_sizes=[4]), "randomizations/RC",
     "ブロックサイズ 4 が割付比の合計 3 の倍数ではありません"),
    ("割付ごとの因子", lambda s: entry(s, "RB")["factors"].append({"item": "DM.NOPE"}), "randomizations/RB.factors[DM.NOPE]",
     "因子 'DM.NOPE' が存在しません"),
    ("群の項目が使用終了", lambda s: next(it for f in s["forms"] if f["oid"] == "DM" for g in f["item_groups"] for it in g["items"]
                                       if it["oid"] == "DMCOHORT").update(retired={"protocol_version": "2.0", "reason": "架空"}),
     "randomizations", "群の項目 'DM.DMCOHORT' が使用終了の項目です（新しい症例を割り付けられません）"),
]

# (名前, 書き換え) JSON Schema のエラーになるもの
SCHEMA_CASES = [
    ("割付に知らない属性", lambda s: entry(s, "RC").update(colour="red")),
    ("割付の id の形", lambda s: entry(s, "RC").update(id="rc")),
    ("決まった群に名前がない", lambda s: rs(s)["fixed_arms"][0].pop("name")),
    ("割付が空", lambda s: rs(s).update(list=[])),
    ("1 つの割付に群を書く", lambda s: (s.update(randomization={k: v for k, v in entry(s, "RC").items() if k != "id"}),
                                    s.pop("randomizations"))),
]


def lint(spec):
    r = spec_lint.Report()
    spec_lint.check_schema(spec, SCHEMA, r)
    if not r.errors:
        ix = spec_lint.check_refs(spec, r)
        spec_lint.check_edit_checks(spec, ix, r)
        spec_lint.check_randomization(spec, ix, r)
    return r


def entries(items):
    """Report の行（"[ERROR] 位置: 文"）を (位置, 文) に"""
    out = []
    for x in items:
        loc, _, msg = x.split("] ", 1)[1].partition(": ")
        out.append((loc, msg))
    return out


def main():
    fails = 0

    def check(name, ok, detail=""):
        nonlocal fails
        print(f"{'OK' if ok else 'NG'}  {name}" + (f"  [{detail}]" if not ok and detail else ""))
        fails += 0 if ok else 1

    base = load_spec(str(SAMPLE))
    r0 = lint(copy.deepcopy(base))
    ok = cohort(copy.deepcopy(base))
    r = lint(ok)
    check("正しい例: エラーなし", not r.errors, str(r.errors[:3]))
    check("正しい例: 警告が増えない", len(r.warnings) == len(r0.warnings), str(sorted(set(r.warnings) - set(r0.warnings))[:3]))
    infos = entries(r.infos)
    check("正しい例: 群ごとの割付の情報", ("randomizations", "群ごとの割付: 群の項目 DM.DMCOHORT（RB: B、RC: C、A は XA）") in infos,
          str([x for x in infos if x[0].startswith("random")]))
    check("正しい例: 盲検の情報は 1 回", sum(1 for _, m in infos if m.startswith("盲検試験: 割付群は")) == 1)

    designs = spec_lint.rand_designs(ok)
    check("割付の一覧: id・段・群・位置", [(d["id"], d["stage"], d["cohorts"], d["where"]) for d in designs] ==
          [("RB", 1, ["B"], "randomizations/RB"), ("RC", 1, ["C"], "randomizations/RC")], str(designs))
    single = spec_lint.rand_designs(base)
    check("割付の一覧: 1 つの randomization は id R1・群なし", [(d["id"], d["stage"], d["cohorts"], d["where"]) for d in single] ==
          [("R1", 1, None, "randomization")], str(single))
    cl = spec_lint.arm_codelist(ok)
    check("群のコードリスト: 1 段目の群と決まった群", [i["code"] for i in cl["items"]] == ["BA", "BP", "CA", "CP", "XA"],
          str([i["code"] for i in cl["items"]]))
    check("群のコードリスト: 名前", cl["items"][-1]["decode"] == {"ja": "XY-123 群（パート A）", "en": "XY-123 (Part A)"})
    two = cohort(copy.deepcopy(base))
    two["codelists"][-1]["items"].append({"code": "D", "decode": "パート D"})
    rs(two)["fixed_arms"].append({"cohort": "D", "code": "XA", "name": {"ja": "XY-123 群（パート A）", "en": "XY-123 (Part A)"}})
    check("同じ決まった群を 2 つの群に: エラーなし・コードリストは 1 行", not lint(two).errors
          and [i["code"] for i in spec_lint.arm_codelist(two)["items"]].count("XA") == 1, str(lint(two).errors))
    check("割付の Visit の一覧", spec_lint.rand_trigger_events(ok) == ["RAND", "RAND"])

    # 割付の Visit をフォームなしに（どの割付の Visit でもよい）
    s = copy.deepcopy(ok)
    next(e for e in s["events"] if e["oid"] == "RAND")["forms"] = []
    check("割付の Visit はフォームなしにできる", not lint(s).errors, str(lint(s).errors[:2]))
    s = copy.deepcopy(ok)
    s["edit_checks"][0]["assert"] = "SYS.RANDDT <= DM.BRTHDAT or true"
    check("群ごとの割付でも SYS.RANDDT を使える", not [m for _, m in entries(lint(s).errors) if "SYS.RANDDT" in m],
          str(lint(s).errors[:2]))

    for label, m, where, msg in CASES:
        s = cohort(copy.deepcopy(base))
        m(s)
        got = entries(lint(s).errors)
        check(f"誤り: {label}", (where, msg) in got, str(got[:4]))
    for label, m in SCHEMA_CASES:
        s = cohort(copy.deepcopy(base))
        m(s)
        got = entries(lint(s).errors)
        check(f"スキーマ: {label}", any(w.startswith("schema") for w, _ in got), str(got[:3]))

    # CRF 仕様書（Excel）の割付のシート
    import spec_to_xlsx
    rep = spec_lint.Report()
    wb = spec_to_xlsx.build(ok, rep) if hasattr(spec_to_xlsx, "build") else None
    if wb is not None:
        rows = [[c.value for c in row] for row in wb["割付設計"].iter_rows(min_row=2)]
        heads = [r[0] for r in rows]
        check("Excel: 群の項目・割付ごと・決まった群", heads[0] == "群の項目" and "割付 RB" in heads and "割付 RC" in heads
              and "決まった群（群 A）" in heads, str(heads))
        check("Excel: 割付の群", ["割付 RB", "群（DM.DMCOHORT の値）: B"] in [r[:2] for r in rows])
        check("Excel: 決まった群", ["決まった群（群 A）", "XA: XY-123 群（パート A）（割付なし）"] in [r[:2] for r in rows])

    print(f"\n結果: {'すべて合格' if fails == 0 else f'{fails} 件の不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
