"""同じ症例の再割付（2 段目から）のテスト（DS-09 決定 23。2026-12-17 のユーザーの決定「対象の CRF の条件は 1 つの項目の条件」
「2 段目の割付は複数書けて症例に当たるのは 1 つ」「1 段目に割り付けた症例だけ」「3 段以上も」「前の群は直前の段の群だけ」
「層の列は STRATn の番号を続ける」「治療終了は 2 段目を待たない」「群に分けない試験は cohort_item を省ける」
「盲検の試験で前の群で対象を決めると、画面は対象かだけを出し、検査で注意」）

  python spec/tests/test_rerand.py

サンプル試験（spec/examples/sample_study.yaml）をメモリ上で再割付のある試験（randomizations。群の項目なし）に書き換えて確かめる。
1. 正しい例: エラーなし。警告は盲検の注意だけ。割付の一覧（段・対象）・段ごとの群のコードリスト・2 段目の割付日の起点
2. 誤りの例（CASES）: 段と群・対象の群と条件・段ごとの群のコード・群の項目のない 1 段目・前の段の群の因子・段の割付日
3. JSON Schema: 対象の形・段の上限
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
sys.path.insert(0, str(ROOT / "spec" / "tests"))
import spec_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))


def rerand(s):
    """見本を再割付のある試験にする（群の項目なし）: 1 段目は見本の最小化法の割付 R1（A・B）。奏効の評価のフォーム RESP
    （総合効果 RSORRES: CR・PR・SD・PD）を Visit RAND2（再割付）に置き、2 段目は R2（1 段目が A かつ CR・PR: 維持療法 M・
    経過観察 O の置換ブロック法）と R2S（SD・PD: 1 段目の群で層別した層別ブロック法の救援療法 S・T）。
    Visit W8 は 2 段目の割付日（SYS.RANDDT2）が起点"""
    s["codelists"].append({"oid": "CL.RESP", "name": {"ja": "総合効果", "en": "Overall response"}, "data_type": "text",
                           "items": [{"code": c, "decode": {"ja": c, "en": c}} for c in ("CR", "PR", "SD", "PD")]})
    s["forms"].append({"oid": "RESP", "name": {"ja": "奏効の評価", "en": "Response assessment"}, "domains": ["RS"],
                       "source": {"version": "1.0", "section": "8.2.3"},
                       "item_groups": [{"oid": "RESP_MAIN", "items": [
                           {"oid": "RSDAT", "label": {"ja": "評価日", "en": "Assessment Date"}, "data_type": "date", "required": True,
                            "sdtm": [{"domain": "RS", "variable": "RSDTC"}]},
                           {"oid": "RSORRES", "label": {"ja": "総合効果", "en": "Overall response"}, "data_type": "single_choice",
                            "codelist": "CL.RESP", "control": "radio", "required": True,
                            "sdtm": [{"domain": "RS", "variable": "RSORRES"}]}]}]})
    i = next(n for n, e in enumerate(s["events"]) if e["oid"] == "W4")
    s["events"].insert(i + 1, {"oid": "RAND2", "name": {"ja": "再割付", "en": "Re-randomization"}, "type": "scheduled",
                               "visitnum": 3.1, "forms": ["RESP"]})
    s["events"].insert(i + 2, {"oid": "W8", "name": {"ja": "再割付の 4 週後", "en": "Week 4 after re-randomization"},
                               "type": "scheduled", "visitnum": 3.2,
                               "window": {"anchor": "SYS.RANDDT2", "target_day": 29, "minus": 3, "plus": 3}, "forms": ["VS"]})
    r1 = {"id": "R1", **s.pop("randomization")}
    r2 = {"id": "R2", "stage": 2, "target": {"arms": ["A"], "condition": "RESP.RSORRES in ['CR', 'PR']"},
          "method": "permuted_block", "trigger_event": "RAND2",
          "arms": [{"code": "M", "name": {"ja": "維持療法群", "en": "Maintenance"}, "ratio": 1},
                   {"code": "O", "name": {"ja": "経過観察群", "en": "Observation"}, "ratio": 1}],
          "block_sizes": [2, 4]}
    r2s = {"id": "R2S", "stage": 2, "target": {"condition": "RESP.RSORRES in ['SD', 'PD']"},
           "method": "stratified_block", "trigger_event": "RAND2",
           "arms": [{"code": "S", "name": {"ja": "救援療法 X 群", "en": "Rescue X"}, "ratio": 1},
                    {"code": "T", "name": {"ja": "救援療法 Y 群", "en": "Rescue Y"}, "ratio": 1}],
           "block_sizes": [2], "factors": [{"item": "SYS.ARMCD"}]}
    s["randomizations"] = {"list": [r1, r2, r2s]}
    return s


def rs(s):
    return s["randomizations"]


def entry(s, rid):
    return next(e for e in rs(s)["list"] if e["id"] == rid)


def event(s, oid):
    return next(e for e in s["events"] if e["oid"] == oid)


BLIND_WARN = ("randomizations/R2", "盲検の試験で、前の段の群で 2 段目の対象を決めています。対象かどうか（割付待ちなど）で、"
              "盲検の人にも前の段の群が推測できます（画面は対象かだけを出し、理由と群は出しません。DS-09 決定 23）")
BAD_FORM = ("（計算・関数・or・2 つ以上の項目は使えない。DS-09 4.5）")

# (名前, 書き換え, 位置, エラーの文)
CASES = [
    ("2 段目に群", lambda s: entry(s, "R2").update(cohorts=["B"]), "randomizations/R2",
     "cohorts は 1 段目の割付だけに書けます（2 段目からは target で対象を書きます）"),
    ("1 段目に対象", lambda s: entry(s, "R1").update(target={"arms": ["A"]}), "randomizations/R1",
     "target（再割付の対象）は 2 段目からの割付だけに書けます"),
    ("段が飛ぶ", lambda s: (entry(s, "R2").update(stage=3), entry(s, "R2S").update(stage=3)), "randomizations/R2",
     "2 段目の割付がないため、3 段目の割付は書けません"),
    ("前の段にない群", lambda s: entry(s, "R2")["target"].update(arms=["Z"]), "randomizations/R2",
     "target.arms の群 'Z' が 1 段目の割付の群にありません"),
    ("条件が 2 つの項目", lambda s: entry(s, "R2")["target"].update(condition="RESP.RSORRES == 'CR' and DM.SEX == 'M'"),
     "randomizations/R2", "target.condition「RESP.RSORRES == 'CR' and DM.SEX == 'M'」は使えない形です。1 つの項目と定数の比較を "
                          "and でつなぐか、項目 in [...] にしてください" + BAD_FORM),
    ("条件が or", lambda s: entry(s, "R2")["target"].update(condition="RESP.RSORRES == 'CR' or RESP.RSORRES == 'PR'"),
     "randomizations/R2", "target.condition「RESP.RSORRES == 'CR' or RESP.RSORRES == 'PR'」は使えない形です。1 つの項目と定数の比較を "
                          "and でつなぐか、項目 in [...] にしてください" + BAD_FORM),
    ("条件の項目がない", lambda s: entry(s, "R2")["target"].update(condition="RESP.NOPE in ['CR']"), "randomizations/R2",
     "target.condition の項目 'RESP.NOPE' が存在しません"),
    ("条件がシステム値", lambda s: entry(s, "R2")["target"].update(condition="SYS.SITE in ['11']"), "randomizations/R2",
     "target.condition にシステム値は使えません（CRF の項目にしてください）"),
    ("条件が繰り返しのグループ", lambda s: entry(s, "R2")["target"].update(condition="AE.AESER == 'Y'"), "randomizations/R2",
     "繰り返すグループの項目は target.condition に使えません（1 症例 1 値でないため）"),
    ("条件の項目が使用終了", lambda s: next(it for f in s["forms"] if f["oid"] == "RESP" for g in f["item_groups"]
                                         for it in g["items"] if it["oid"] == "RSORRES").update(
        retired={"protocol_version": "2.0", "reason": "架空"}),
     "randomizations/R2", "target.condition の項目 'RESP.RSORRES' が使用終了の項目です（新しい症例を割り付けられません）"),
    ("2 段目の群のコードの重なり", lambda s: entry(s, "R2S")["arms"][0].update(code="M"), "randomizations/R2S",
     "群のコード 'M' が割付 R2 の群と重なっています（出力の ARMCD2 で見分けるため、2 段目の群のコードは割付をまたいで別にしてください）"),
    ("群の項目がなく 1 段目が 2 つ", lambda s: rs(s)["list"].append({**copy.deepcopy(entry(s, "R1")), "id": "R1B"}), "randomizations",
     "群の項目（cohort_item）がないときは、1 段目の割付を 1 つにしてください（群ごとに割り付けるなら cohort_item を書きます）"),
    ("群の項目がなく群を書く", lambda s: entry(s, "R1").update(cohorts=["A"]), "randomizations/R1",
     "群の項目（cohort_item）がないため、cohorts は書けません"),
    ("群の項目がなく決まった群", lambda s: rs(s).update(fixed_arms=[{"cohort": "A", "code": "XA", "name": "決まった群"}]),
     "randomizations.fixed_arms", "決まった群は群の項目（cohort_item）のある試験でだけ書けます"),
    ("前の段の群の因子を 1 段目に", lambda s: entry(s, "R1")["factors"].append({"item": "SYS.ARMCD"}), "randomizations/R1.factors[SYS.ARMCD]",
     "因子 SYS.ARMCD（1 段目の群）は 2 段目からの割付でだけ使えます"),
    ("同じ段の群の因子", lambda s: entry(s, "R2S").update(factors=[{"item": "SYS.ARMCD2"}]), "randomizations/R2S.factors[SYS.ARMCD2]",
     "因子 SYS.ARMCD2（2 段目の群）は 3 段目からの割付でだけ使えます"),
    ("ほかのシステム値の因子", lambda s: entry(s, "R2S").update(factors=[{"item": "SYS.ENRLDT"}]), "randomizations/R2S.factors[SYS.ENRLDT]",
     "因子に使えるシステム値は SYS.SITE（症例の施設）と、2 段目からの割付の前の段の群（SYS.ARMCD・SYS.ARMCD2…）だけです"),
    ("ない段の割付日を起点に", lambda s: event(s, "W8")["window"].update(anchor="SYS.RANDDT3"), "events/W8",
     "window.anchor の SYS.RANDDT3（3 段目の割付日）は 3 段目の割付のある試験でだけ使えます"),
    ("ない段の割付日をチェックに", lambda s: s["edit_checks"][0].update({"assert": "SYS.RANDDT3 <= DM.BRTHDAT or true"}), "edit_checks/{ec0}",
     "3 段目の割付日（SYS.RANDDT3）を使うチェックですが、3 段目の割付がありません"),
    ("予約のコードリスト", lambda s: s["codelists"].append({"oid": "CL.ARM2", "name": "x", "data_type": "text",
                                                          "items": [{"code": "M", "decode": "x"}]}), "codelists/CL.ARM2",
     "コードリスト OID CL.ARM2 は割付の群のコードリスト（randomization.arms から自動で作る）に予約しています。別の OID にします（DS-12 6.4）"),
]

# (名前, 書き換え) JSON Schema のエラーになるもの
SCHEMA_CASES = [
    ("対象に知らない属性", lambda s: entry(s, "R2")["target"].update(colour="red")),
    ("対象が空", lambda s: entry(s, "R2").update(target={})),
    ("対象の群のコードの形", lambda s: entry(s, "R2")["target"].update(arms=["a"])),
    ("6 段目", lambda s: entry(s, "R2").update(stage=6)),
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
    ok = rerand(copy.deepcopy(base))
    r = lint(ok)
    check("正しい例: エラーなし", not r.errors, str(r.errors[:3]))
    added = sorted(set(entries(r.warnings)) - set(entries(r0.warnings)))
    check("正しい例: 増える警告は盲検の注意だけ", added == [BLIND_WARN], str(added[:3]))
    infos = entries(r.infos)
    check("正しい例: 2 段目の割付の情報",
          ("randomizations", "2 段目の割付（再割付）: R2（1 段目の群 A かつ RESP.RSORRES in ['CR', 'PR']）、"
                             "R2S（RESP.RSORRES in ['SD', 'PD']）") in infos, str([x for x in infos if x[0].startswith("random")]))
    check("正しい例: 前の段の群の因子の情報",
          ("randomizations/R2S.factors[SYS.ARMCD]", "1 段目の群のコードを水準とします（盲検の人には水準を出しません。DS-09 決定 23）") in infos)
    check("正しい例: 群ごとの割付の情報は出ない", not [m for _, m in infos if m.startswith("群ごとの割付")])

    designs = spec_lint.rand_designs(ok)
    check("割付の一覧: id・段・群・対象", [(d["id"], d["stage"], d["cohorts"], d["target"]) for d in designs] ==
          [("R1", 1, None, None), ("R2", 2, None, {"arms": ["A"], "condition": "RESP.RSORRES in ['CR', 'PR']"}),
           ("R2S", 2, None, {"condition": "RESP.RSORRES in ['SD', 'PD']"})], str(designs))
    check("段の一覧", spec_lint.rand_stages(ok) == [1, 2])
    cls = spec_lint.arm_codelists(ok)
    check("段ごとの群のコードリスト", [(c["oid"], [i["code"] for i in c["items"]]) for c in cls] ==
          [("CL.ARM", ["A", "B"]), ("CL.ARM2", ["M", "O", "S", "T"])], str(cls))
    check("2 段目の群のコードリストの名前", cls[1]["name"] == {"ja": "割付群（2 段目）", "en": "Arm (stage 2)"})
    check("前の段の群の因子・段の割付日", (spec_lint.arm_factor_stage("SYS.ARMCD"), spec_lint.arm_factor_stage("SYS.ARMCD3"),
                                       spec_lint.arm_factor_stage("SYS.SITE"), spec_lint.rand_date_stage("SYS.RANDDT"),
                                       spec_lint.rand_date_stage("SYS.RANDDT2"), spec_lint.rand_date_stage("SYS.RANDDT6"))
          == (1, 3, None, 1, 2, None))
    check("割付の Visit の一覧", spec_lint.rand_trigger_events(ok) == ["RAND", "RAND2", "RAND2"])

    # 3 段目（2 段目の群で対象を決め、2 段目の群を因子に）
    s = copy.deepcopy(ok)
    rs(s)["list"].append({"id": "R3", "stage": 3, "target": {"arms": ["M"]}, "method": "stratified_block", "trigger_event": "RAND2",
                          "arms": [{"code": "P", "name": "延長", "ratio": 1}, {"code": "Q", "name": "中止", "ratio": 1}],
                          "block_sizes": [2], "factors": [{"item": "SYS.ARMCD2"}]})
    event(s, "W8")["window"]["anchor"] = "SYS.RANDDT3"
    check("3 段目: エラーなし", not lint(s).errors, str(lint(s).errors[:3]))
    check("3 段目: 群のコードリスト CL.ARM3", [c["oid"] for c in spec_lint.arm_codelists(s)] == ["CL.ARM", "CL.ARM2", "CL.ARM3"])

    # 対象の重なり（警告）
    s = copy.deepcopy(ok)
    entry(s, "R2S")["target"] = {"condition": "RESP.RSORRES in ['PR', 'SD']"}
    w = entries(lint(s).warnings)
    check("対象が重なりうる: 警告", ("randomizations/R2S", "2 段目の割付 R2 と対象が重なるかもしれません"
                                                     "（両方に当たる症例は割り付けられません。target の群か条件で分けてください）") in w, str(w[:3]))
    s = copy.deepcopy(ok)
    entry(s, "R2S")["target"] = {"arms": ["B"]}
    check("前の段の群が重ならない: 警告なし", not [m for _, m in entries(lint(s).warnings) if "重なるかもしれません" in m])

    # 群ごとの割付と再割付を一緒に（1 段目は群ごと、2 段目は群 B の割付の群で）
    import test_cohort_rand
    s = test_cohort_rand.cohort(copy.deepcopy(base))
    t = rerand(copy.deepcopy(base))
    s["codelists"].append(next(c for c in t["codelists"] if c["oid"] == "CL.RESP"))
    s["forms"].append(next(f for f in t["forms"] if f["oid"] == "RESP"))
    s["events"] = t["events"]
    rs(s)["list"].append({**copy.deepcopy(entry(t, "R2")), "target": {"arms": ["BA"]}})
    check("群ごとの割付と再割付を一緒に: エラーなし", not lint(s).errors, str(lint(s).errors[:3]))
    check("群ごとの割付と再割付を一緒に: 1 段目の群は RB と RC の群", [i["code"] for i in spec_lint.arm_codelist(s)["items"]]
          == ["BA", "BP", "CA", "CP", "XA"])

    # 盲検でない試験では注意を出さない
    s = copy.deepcopy(ok)
    s["study"]["blinding"] = "open"
    check("オープンの試験: 盲検の注意なし", BLIND_WARN not in entries(lint(s).warnings))

    for label, m, where, msg in CASES:
        s = rerand(copy.deepcopy(base))
        m(s)
        got = entries(lint(s).errors)
        where = where.replace("{ec0}", s["edit_checks"][0]["oid"])
        check(f"誤り: {label}", (where, msg) in got, str(got[:4]))
    for label, m in SCHEMA_CASES:
        s = rerand(copy.deepcopy(base))
        m(s)
        got = entries(lint(s).errors)
        check(f"スキーマ: {label}", any(w.startswith("schema") for w, _ in got), str(got[:3]))

    # CRF 仕様書（Excel）の割付のシートとコードリスト
    import spec_to_xlsx
    rep = spec_lint.Report()
    wb = spec_to_xlsx.build(ok, rep) if hasattr(spec_to_xlsx, "build") else None
    if wb is not None:
        rows = [[c.value for c in row] for row in wb["割付設計"].iter_rows(min_row=2)]
        heads = [r[0] for r in rows]
        check("Excel: 群の項目の行はない", "群の項目" not in heads, str(heads))
        check("Excel: 1 段目", ["割付 R1", "1 段目（すべての症例）"] in [r[:2] for r in rows])
        check("Excel: 2 段目の対象", ["割付 R2", "2 段目（再割付）。対象: 1 段目の群 A かつ RESP.RSORRES in ['CR', 'PR']"]
              in [r[:2] for r in rows])
        check("Excel: 前の段の群の因子", ["因子 SYS.ARMCD", "重み 1 / 水準 1 段目の群のコード"] in [r[:2] for r in rows])
        cl = [[c.value for c in row] for row in wb["コードリスト"].iter_rows(min_row=2)]
        check("Excel: 2 段目の群のコードリスト", ["CL.ARM2", "割付群（2 段目）（割付設計から自動）"] in [r[:2] for r in cl])

    print(f"\n結果: {'すべて合格' if fails == 0 else f'{fails} 件の不合格'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
