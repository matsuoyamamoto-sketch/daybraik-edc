"""spec の検査の差分テスト: Python の参照実装 spec_lint.py と Ruby 版（web/lib/edc_spec/lint.rb）の結果の一致（DS-03 4.3・16 章）

  python spec/tests/test_speclint_diff.py [--ruby <ruby の実行ファイル>] [--keep <フォルダ>]

1. 見本の spec（spec/examples/sample_study.yaml、studies/EX-001）と、それを書き換えた spec（test_retired・test_roles・
   test_export_names・test_cohort_rand（群ごとの割付）の誤りの例と、ここで足す誤りの例）を YAML に書き出し、両方で検査する。
2. 比べるもの: JSON Schema 以外のエラー・警告・情報は、種類・位置・文言・順番まで一致すること。
   JSON Schema のエラーは文言が検査器ごとに違うため、位置（データのパス）だけを比べる（一方の位置が他方の位置と同じか、その下）。
3. 引用符のない値の検査（test_yaml_scalars の YAML）も比べる。
Ruby は --ruby、環境変数 EDC_RUBY、PATH の順で探す。web/Gemfile の gem（json_schemer）を使う。
"""
from __future__ import annotations

import argparse
import copy
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
sys.path.insert(0, str(ROOT / "spec" / "tests"))
import access_check  # noqa: E402
import spec_lint  # noqa: E402
from specio import index, load_spec  # noqa: E402

import test_cohort_rand  # noqa: E402
import test_cutoff  # noqa: E402
import test_export_names  # noqa: E402
import test_log_forms  # noqa: E402
import test_naming  # noqa: E402
import test_rerand  # noqa: E402
import test_retired  # noqa: E402
import test_roles  # noqa: E402
import test_yaml_scalars  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
EX001 = ROOT / "studies" / "EX-001" / "EX-001_spec.yaml"
SCHEMA = json.loads((ROOT / "spec" / "schema" / "study_spec.schema.json").read_text(encoding="utf-8"))
RB_LINT = ROOT / "web" / "bin" / "spec_lint"
LINE = re.compile(r"^\[(ERROR|WARN |INFO )\] (.*?): (.*)\Z", re.S)
LEVEL = {"ERROR": "error", "WARN ": "warn", "INFO ": "info"}


# ---------------------------------------------------------------- Python 版
def py_lint(path: Path):
    try:
        spec = load_spec(str(path))
    except yaml.YAMLError as e:
        return {"yaml_error": str(e)}
    r = spec_lint.Report()
    spec_lint.check_yaml_scalars(str(path), r)
    spec_lint.check_schema(spec, SCHEMA, r)
    try:
        if not r.errors:
            ix = spec_lint.check_refs(spec, r)
            spec_lint.check_edit_checks(spec, ix, r)
            spec_lint.check_randomization(spec, ix, r)
            spec_lint.check_signatures(spec, ix, r)
            access_check.check_spec_access(spec, r)
            spec_lint.report_ai(r)
    except Exception as e:  # noqa: BLE001  Python 版が止まる入力は比べない（Ruby 版はエラーとして記録する）
        return {"crash": f"{type(e).__name__}: {e}"}
    out = []
    for line in r.errors + r.warnings + r.infos:
        m = LINE.match(line)
        out.append({"level": LEVEL[m.group(1)], "where": m.group(2), "msg": m.group(3)})
    return {"entries": out}


# ---------------------------------------------------------------- 書き換えの例（ここで足すもの）
def item(s, ref):
    return index(s)["items"][ref][2]


def ec(s, oid):
    return next(x for x in s["edit_checks"] if x["oid"] == oid)


def first_ec(s):
    return s["edit_checks"][0]


EXTRA = [
    ("フォームの出典なし", lambda s: s["forms"][0].pop("source", None)),
    ("フォームの重複", lambda s: s["forms"].append(copy.deepcopy(s["forms"][0]))),
    ("コードリストがない", lambda s: item(s, "DM.SEX").update(codelist="CL.NOPE")),
    ("日付を AI にそのまま", lambda s: item(s, "IC.DSSTDAT").update(ai_exposure="pass")),
    ("日付でない項目に relative_date", lambda s: item(s, "DM.SEX").update(ai_exposure="relative_date")),
    ("partial_date でない項目に allow_unknown", lambda s: item(s, "IC.DSSTDAT").update(allow_unknown="month_day")),
    ("partial_date に allow_unknown（正しい）", lambda s: item(s, "DM.BRTHDAT").update(allow_unknown="month_day")),
    ("自由記載を pass", lambda s: item(s, "AE.AETERM").update(ai_exposure="pass")),
    ("注釈なし", lambda s: item(s, "DM.SEX").pop("sdtm", None)),
    ("fixed に別ドメインの変数", lambda s: item(s, "DM.SEX")["sdtm"][0].update(fixed={"AEXX": "Y"})),
    ("when に単位", lambda s: item(s, "DM.SEX")["sdtm"][0].update(when="LBORRESU = g/dL")),
    ("式の構文エラー", lambda s: first_ec(s).update({"assert": "DM.AGE >= "})),
    ("存在しない項目の参照", lambda s: first_ec(s).update({"assert": "DM.NOPE >= 18"})),
    ("存在しないイベントの参照", lambda s: first_ec(s).update({"assert": "DM.AGE@NOPE >= 18"})),
    ("存在しないシステム値", lambda s: first_ec(s).update({"assert": "SYS.NOPE == 1"})),
    ("target がない", lambda s: first_ec(s).update(target="DM.NOPE")),
    ("テストの期待が違う", lambda s: first_ec(s)["tests"][0].update(expect="fail" if first_ec(s)["tests"][0]["expect"] == "pass" else "pass")),
    ("テストに pass と fail がない", lambda s: first_ec(s).update(tests=first_ec(s)["tests"][:1])),
    ("テストのデータに知らない項目", lambda s: first_ec(s)["tests"][0]["data"].update({"DM.NOPE": 1})),
    ("this() を where の外で", lambda s: first_ec(s).update({"assert": "this(DM.AGE) >= 18"})),
    ("表示条件の構文エラー", lambda s: item(s, "AE.AETERM").update(show_if="(")),
    ("Visit のフォームがない", lambda s: s["events"][0]["forms"].append("NOPE")),
    ("割付の Visit のフォームを空にする", lambda s: next(e for e in s["events"] if e["oid"] == s["randomization"]["trigger_event"]).update(forms=[])),
    ("割付でない Visit のフォームを空にする", lambda s: s["events"][0].update(forms=[])),
    ("割付のない spec で Visit のフォームを空にする", lambda s: (s.pop("randomization"), next(e for e in s["events"] if e["oid"] == "RAND").update(forms=[]))),
    ("ウィンドウの起点がない", lambda s: next(e for e in s["events"] if e.get("window"))["window"].update(anchor="NOPE")),
    ("ウィンドウの起点が Visit", lambda s: next(e for e in s["events"] if e.get("window"))["window"].update(anchor="RAND")),
    ("ウィンドウの起点が知らないシステム値", lambda s: next(e for e in s["events"] if e.get("window"))["window"].update(anchor="SYS.NOPE")),
    ("ウィンドウの起点が日付型でない", lambda s: next(e for e in s["events"] if e.get("window"))["window"].update(anchor="DM.SEX")),
    ("ウィンドウの起点が繰り返しの項目", lambda s: next(e for e in s["events"] if e.get("window"))["window"].update(anchor="AE.AESTDAT")),
    ("ウィンドウの起点が自分の Visit の項目", lambda s: next(e for e in s["events"] if e["oid"] == "EOT").update(
        window={"anchor": "DSEOT.DSSTDAT", "target_day": 1})),
    ("入力の猶予日数が範囲外", lambda s: s["study"].update(visit_schedule={"entry_grace_days": 91})),
    ("割付のブロックサイズ", lambda s: s["randomization"].update(block_sizes=[3])),
    ("割付の群の重複", lambda s: s["randomization"]["arms"].append(copy.deepcopy(s["randomization"]["arms"][0]))),
    ("割付の trigger_event がない", lambda s: s["randomization"].update(trigger_event="NOPE")),
    ("割付因子の条件の形", lambda s: s["randomization"]["factors"].append(
        {"item": "DM.AGE", "levels": [{"code": "Y", "condition": "DM.AGE + 1 > 65"}, {"code": "O", "condition": "DM.AGE >= 65"}]})),
    ("割付因子に知らないシステム値", lambda s: s["randomization"]["factors"].append({"item": "SYS.RANDDT"})),
    ("割付なしで SYS.RANDDT", lambda s: s.pop("randomization")),
    ("署名をフォームごと（知らないフォーム）", lambda s: s["study"].update(signatures={"level": "form", "forms": ["NOPE", "DM"]})),
    ("GCP で署名なし", lambda s: s["study"].update(signatures={"enabled": False})),
    ("SDV なしで sdv: true", lambda s: (s["study"].update(sdv={"enabled": False}), s["forms"][0].update(sdv=True))),
    ("起点が日付型でない", lambda s: s["study"]["ai"].update(reference_fallback="DM.SEX")),
    ("起点と代替が同じ", lambda s: s["study"]["ai"].update(reference_fallback="SYS.RANDDT")),
    ("要約の項目がグループにない", lambda s: next(g for f in s["forms"] for g in f["item_groups"] if g.get("repeating")).update(
        summary_items=[next(g for f in s["forms"] for g in f["item_groups"] if g.get("repeating"))["items"][0]["oid"], "NOPE"])),
    ("繰り返さないグループに要約の項目", lambda s: s["forms"][0]["item_groups"][0].update(
        summary_items=[s["forms"][0]["item_groups"][0]["items"][0]["oid"]])),
    ("スキーマ: 要約の項目の重複", lambda s: s["forms"][0]["item_groups"][0].update(summary_items=["X", "X"])),
    ("スキーマ: 必須の項目がない", lambda s: s["study"].pop("name")),
    ("スキーマ: OID の形", lambda s: s["forms"][0].update(oid="dm")),
    ("症例の日付: 項目がない", lambda s: s["study"]["subjects"].update(consent_date="IC.NOPE")),
    ("症例の日付: date 型でない", lambda s: s["study"]["subjects"].update(treatment_end="DM.SEX")),
    ("症例の日付: 繰り返しの Visit のフォーム", lambda s: s["study"]["subjects"].update(treatment_end="SURV.SSDAT")),
    ("症例の日付: log の繰り返しのグループ", lambda s: s["study"]["subjects"].update(consent_date="AE.AESTDAT")),
    ("症例の日付: 2 つの Visit で使うフォーム", lambda s: s["study"]["subjects"].update(treatment_end="VS.VSDAT")),
    ("症例の日付: 終了理由が選択肢でない", lambda s: s["study"]["subjects"]["observation_end"].update(reason="DSEOS.DSTERM")),
    ("症例の日付: 終了理由が別のフォーム", lambda s: s["study"]["subjects"]["observation_end"].update(reason="DSEOT.DSDECOD")),
    ("症例の日付: 完了のコードがない", lambda s: s["study"]["subjects"]["observation_end"].update(completed=["COMPLETED", "NOPE"])),
    ("症例の日付: 治療終了と観察終了が同じ項目", lambda s: s["study"]["subjects"].update(treatment_end="DSEOS.DSSTDAT")),
    ("症例の日付: 使用終了の項目", lambda s: item(s, "DSEOT.DSSTDAT").update(retired={"protocol_version": "2.0", "reason": "架空"})),
    ("スキーマ: observation_end に completed がない", lambda s: s["study"]["subjects"]["observation_end"].pop("completed")),
    ("スキーマ: 知らない属性", lambda s: s["forms"][0].update(colour="red")),
    ("スキーマ: 型", lambda s: item(s, "DM.SEX").update(required="yes")),
    ("スキーマ: 1 行形式の分割", lambda s: item(s, "DM.SEX").update(label={"ja": "性別", "en": None})),
    ("スキーマ: 日付の形", lambda s: s["study"]["protocol"].update(date="2026-13-01")),
]


def mutated_specs():
    """(名前, spec) の一覧"""
    out = [("sample", load_spec(str(SAMPLE)))]
    if EX001.exists():
        out.append(("EX-001", load_spec(str(EX001))))
    base = load_spec(str(SAMPLE))
    out.append(("retired: 正しい使用終了", test_retired.amended(copy.deepcopy(base))))
    for label, m, *_ in test_retired.CASES:
        s = test_retired.amended(copy.deepcopy(base))
        m(s)
        out.append((f"retired: {label}", s))
    for label, m, *_ in test_export_names.CASES:
        s = copy.deepcopy(base)
        m(s)
        out.append((f"export: {label}", s))
    ok = copy.deepcopy(base)
    test_cutoff.two_dates(ok)
    out.append(("cutoff: 基準の日付が 2 つ", ok))
    for label, m, *_ in test_cutoff.CASES:
        s = copy.deepcopy(base)
        m(s)
        out.append((f"cutoff: {label}", s))
    for label, m in test_cutoff.SCHEMA_CASES:
        s = copy.deepcopy(base)
        m(s)
        out.append((f"cutoff: スキーマ: {label}", s))
    for label, m, *_ in test_log_forms.CASES:
        s = copy.deepcopy(base)
        m(s)
        out.append((f"log: {label}", s))
    for label, m, *_ in test_naming.CASES:
        s = copy.deepcopy(base)
        m(s)
        out.append((f"naming: {label}", s))
    ok = copy.deepcopy(base)
    test_naming.ok_custom(ok)
    out.append(("naming: 正しい例", ok))
    for label, m in test_naming.SCHEMA_CASES:
        s = copy.deepcopy(base)
        m(s)
        out.append((f"naming: スキーマ: {label}", s))
    for label, f, _ in test_roles.cases():
        s = copy.deepcopy(base)
        f(s)
        out.append((f"roles: {label}", s))
    for label, f in EXTRA:
        s = copy.deepcopy(base)
        f(s)
        out.append((f"extra: {label}", s))
    out.append(("cohort: 正しい例", test_cohort_rand.cohort(copy.deepcopy(base))))
    for label, m, *_ in test_cohort_rand.CASES:
        s = test_cohort_rand.cohort(copy.deepcopy(base))
        m(s)
        out.append((f"cohort: {label}", s))
    for label, m in test_cohort_rand.SCHEMA_CASES:
        s = test_cohort_rand.cohort(copy.deepcopy(base))
        m(s)
        out.append((f"cohort: スキーマ: {label}", s))
    out.append(("rerand: 正しい例", test_rerand.rerand(copy.deepcopy(base))))
    for label, m, *_ in test_rerand.CASES:
        s = test_rerand.rerand(copy.deepcopy(base))
        m(s)
        out.append((f"rerand: {label}", s))
    for label, m in test_rerand.SCHEMA_CASES:
        s = test_rerand.rerand(copy.deepcopy(base))
        m(s)
        out.append((f"rerand: スキーマ: {label}", s))
    s = test_rerand.rerand(copy.deepcopy(base))
    test_rerand.entry(s, "R2S")["target"] = {"condition": "RESP.RSORRES in ['PR', 'SD']"}
    out.append(("rerand: 対象が重なりうる", s))
    return out


class NoAliasDumper(yaml.SafeDumper):
    """同じ辞書を何度も使っても別名（& / *）にしない（Ruby 版は別名を禁止しているため。DS-03 4.2）"""

    def ignore_aliases(self, data):
        return True


# ---------------------------------------------------------------- 比べる
def split_schema(entries):
    schema = sorted({e["where"][len("schema "):] for e in entries if e["where"].startswith("schema ")})
    rest = [(e["level"], e["where"], e["msg"]) for e in entries if not e["where"].startswith("schema ")]
    return schema, rest


def covered(p, others):
    return any(o == p or p == "(root)" or o == "(root)" or o.startswith(p + "/") or p.startswith(o + "/") for o in others)


def compare(py, rb):
    """違いの説明の一覧（なければ空）"""
    if "crash" in py:
        return []
    if ("yaml_error" in py) != ("yaml_error" in rb):
        return [f"YAML の読み込み: Python {py.get('yaml_error', 'OK')} / Ruby {rb.get('yaml_error', 'OK')}"]
    if "yaml_error" in py:
        return []
    ps, pr = split_schema(py["entries"])
    rs, rr = split_schema(rb["entries"])
    diffs = []
    if bool(ps) != bool(rs) or any(not covered(p, rs) for p in ps) or any(not covered(r, ps) for r in rs):
        diffs.append(f"JSON Schema の位置: Python {ps} / Ruby {rs}")
    if pr != rr:
        for i in range(max(len(pr), len(rr))):
            a = pr[i] if i < len(pr) else None
            b = rr[i] if i < len(rr) else None
            if a != b:
                diffs.append(f"{i} 番目: Python {a} / Ruby {b}")
                break
        diffs.append(f"件数: Python {len(pr)} / Ruby {len(rr)}")
    return diffs


def find_ruby(arg):
    for c in (arg, os.environ.get("EDC_RUBY"), shutil.which("ruby")):
        if c:
            return c
    sys.exit("ruby が見つかりません（--ruby か EDC_RUBY で指定してください）")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ruby")
    ap.add_argument("--keep", help="書き出した spec をこのフォルダに残す")
    a = ap.parse_args(argv)
    ruby = find_ruby(a.ruby)

    td = Path(a.keep) if a.keep else Path(tempfile.mkdtemp())
    td.mkdir(parents=True, exist_ok=True)
    cases = []
    for i, (label, spec) in enumerate(mutated_specs()):
        p = td / f"case{i:03d}.yaml"
        p.write_text(yaml.dump(spec, Dumper=NoAliasDumper, allow_unicode=True, sort_keys=False), encoding="utf-8")
        cases.append((label, p))
    for i, (text, _, label) in enumerate(test_yaml_scalars.CASES):
        p = td / f"scalar{i:03d}.yaml"
        p.write_text(text, encoding="utf-8")
        cases.append((f"yaml: {label}", p))

    env = dict(os.environ, BUNDLE_GEMFILE=str(ROOT / "web" / "Gemfile"))
    proc = subprocess.run([ruby, str(RB_LINT), *[str(p) for _, p in cases]], capture_output=True, env=env,
                          encoding="utf-8", check=False)
    if proc.returncode != 0:
        print(proc.stderr)
        return 2
    rb = {}
    for line in proc.stdout.splitlines():
        d = json.loads(line)
        rb[d["path"]] = d

    failed = 0
    compared = 0
    entries = 0
    crashed = []
    for label, p in cases:
        py = py_lint(p)
        r = rb[str(p)]
        if label.startswith("yaml: "):   # 引用符のない値の検査だけを比べる（スキーマのない YAML のため）
            py = {"entries": [e for e in py.get("entries", []) if e["where"].startswith("YAML ")]}
            r = {"entries": [e for e in r.get("entries", []) if e["where"].startswith("YAML ")]}
        diffs = compare(py, r)
        if "crash" in py:
            crashed.append(f"{label}: {py['crash']}")
        else:
            compared += 1
            entries += len(py.get("entries", []))
        if diffs:
            failed += 1
            print(f"NG {label}（{p.name}）")
            for d in diffs:
                print(f"   {d}")
    if not a.keep:
        shutil.rmtree(td, ignore_errors=True)
    for c in crashed:
        print(f"比べない（Python 版が止まる）: {c}")
    print(f"比べた spec {compared} 件（結果の行 {entries} 行）、不一致 {failed} 件")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
