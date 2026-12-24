"""運用マスタの検査（spec/tools/ops_lint.py）のテスト

  python spec/tests/test_ops_lint.py

1. 項目の一致: 運用マスタの施設・付与の項目と、MCP の site_plan・user_plan の rows の項目
2. サンプル（spec/examples/sample_ops.yaml、spec は sample_study.yaml）がエラー・警告なしで通り、MCP の入力が inputSchema に合う
3. サンプル（運用マスタか spec）に誤りを 1 つずつ入れ、期待するエラー・警告が出る
4. --spec は必須（ロールは spec から読む。design/open_items.md OI-A11）

権限の範囲・職務分離の写し（access_rules.yaml）とロールそのものの検査は test_roles.py で確かめる。
"""
from __future__ import annotations

import contextlib
import io
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import ops_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_ops.yaml"
SPEC = ROOT / "spec" / "examples" / "sample_study.yaml"
TOOLS = ROOT / "mcp" / "schema" / "tools.yaml"

results = []


def check(label, ok, detail=""):
    results.append(ok)
    print(f"{'OK' if ok else 'NG'}  {label}" + ("" if ok else f"\n      {detail}"))


def run(ops=None, text=None, spec=None):
    """運用マスタ（dict か YAML の文字列）と spec（dict。省くと見本）を検査し、(終了コード, エラー, 警告) を返す"""
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "ops.yaml"
        p.write_text(text if text is not None else yaml.safe_dump(ops, allow_unicode=True, sort_keys=False),
                     encoding="utf-8")
        sp = Path(td) / "spec.yaml"
        sp.write_text(SPEC.read_text(encoding="utf-8") if spec is None
                      else yaml.safe_dump(spec, allow_unicode=True, sort_keys=False), encoding="utf-8")
        argv = [str(p), "--spec", str(sp), "--report", str(Path(td) / "r.txt")]
        with contextlib.redirect_stdout(io.StringIO()):
            code = ops_lint.main(argv)
        lines = []
        for x in (Path(td) / "r.txt").read_text(encoding="utf-8").splitlines():
            if x.startswith("        ") and lines:      # 続きの行（→ の助言）は前の行に付ける
                lines[-1] += x
            else:
                lines.append(x)
    return code, [x for x in lines if x.startswith("[ERROR]")], [x for x in lines if x.startswith("[WARN ]")]


def base():
    return load_spec(str(SAMPLE))


def base_spec():
    return load_spec(str(SPEC))


def role(s, code):
    return next(x for x in s["roles"] if x["code"] == code)


def user(d, email):
    return next(x for x in d["users"] if x["email"] == email)


def site(d, code):
    return next(x for x in d["sites"] if x["site"] == code)


def non_gcp(s):
    s["study"]["regulatory_category"] = "non_gcp"


# ---------------------------------------------------------------- 1. 項目の一致
def test_fields():
    schema = yaml.safe_load((ROOT / "spec" / "schema" / "ops_master.schema.json").read_text(encoding="utf-8"))
    tools = {t["name"]: t for t in yaml.safe_load(TOOLS.read_text(encoding="utf-8"))["tools"]}
    rows = lambda n: tools[n]["inputSchema"]["properties"]["rows"]["items"]["properties"]   # noqa: E731
    site_props = set(schema["$defs"]["Site"]["properties"])
    check("施設の項目が site_plan の rows と同じ", site_props == set(rows("site_plan")),
          f"運用マスタ {sorted(site_props)} / MCP {sorted(rows('site_plan'))}")
    user_props = set(schema["$defs"]["Grant"]["properties"]) | {"email", "name", "action"}
    check("付与の項目（＋ email・name・action）が user_plan の rows と同じ", user_props == set(rows("user_plan")),
          f"運用マスタ {sorted(user_props)} / MCP {sorted(rows('user_plan'))}")
    check("運用マスタにロールの項目がない（spec に書く。OI-A11）",
          "roles" not in set(schema["properties"]), f"{sorted(schema['properties'])}")


# ---------------------------------------------------------------- 2. サンプル
def test_sample():
    code, errs, warns = run(base())
    check("サンプルがエラー・警告なしで通る", code == 0 and not errs and not warns, f"{errs + warns}")
    calls = ops_lint.to_mcp(base())
    check("MCP の呼び出しの順（施設 → 利用者 → 施設の状態）",
          [n for n, _, _ in calls] == ["01_site_plan.json", "02_user_plan.json", "03_site_status.json"], f"{calls}")
    check("最初の site_plan には状態を入れない", all("status" not in x for x in calls[0][2]["rows"]))
    rows = [x for x in calls[1][2]["rows"] if x["email"] == "crc.b@example.jp"]
    check("同じ人の取り消しを付与より先に並べる", [x["action"] for x in rows] == ["revoke", "grant"], f"{rows}")
    big = base()
    big["users"] = [{"email": f"u{i}@example.org", "grant": [{"role": "CRC", "site": "001"}]} for i in range(501)]
    names = [n for n, _, _ in ops_lint.to_mcp(big)]
    check("500 行を超える付与は分けて呼ぶ", "02_user_plan_1.json" in names and "02_user_plan_2.json" in names, f"{names}")


# ---------------------------------------------------------------- 3. 誤りを入れる
def mutate_cases():
    # (説明, 運用マスタの変更（関数 f(ops) か YAML の置き換え）, 期待（"E:文言" / "W:文言" / "OK"）, spec の変更 g(spec))
    C = []

    def add(label, f, expect, g=None):
        C.append((label, f, expect, g))

    add("施設番号の引用符を外すと数になる", ('- site: "002"', "- site: 002"), "E:引用符で囲んでください")
    add("YAML の 60 進数の形", ("change_reason: 試験開始時", "change_reason: 12:30\nx_dummy: 試験開始時"), "E:引用符で囲んでください")
    add("grant も revoke もない利用者", lambda d: user(d, "cra@example.org").pop("grant"), "E:grant と revoke のどちらもありません")
    add("運用マスタにロールを書くと spec へ案内する",
        lambda d: d.update(roles=[{"code": "VIEWER", "name": "閲覧", "permissions": ["data.view"]}]), "E:spec に書きます")
    add("施設番号の重複", lambda d: d["sites"].append({"site": "001"}), "E:施設番号 001 が 2 回")
    add("医療機関コードの重複", lambda d: site(d, "002").update(institution_code="9900000001"), "E:医療機関コード 9900000001 が 2 回")
    add("IANA でない時刻帯", lambda d: site(d, "002").update(timezone="JST"), "E:IANA の名前ではありません")
    add("メールの重複（大文字と小文字）", lambda d: d["users"].append({"email": "DM@example.org", "grant": [{"role": "STAT"}]}),
        "E:メール dm@example.org が 2 回")
    add("知らないロールの付与", lambda d: user(d, "stat@example.org")["grant"].append({"role": "NURSE"}),
        "E:ロール NURSE は試験のロール")
    add("spec にあるロール（標準にない PHARMACIST）は付与できる",
        lambda d: user(d, "crc.a@example.org")["grant"].append({"role": "PHARMACIST", "site": "001"}), "OK")
    add("spec に roles がなければ標準のロール（PHARMACIST はない）",
        lambda d: user(d, "crc.a@example.org")["grant"].append({"role": "PHARMACIST", "site": "001"}),
        "E:ロール PHARMACIST は試験のロール", lambda s: s.pop("roles"))
    add("使用終了のロールは付与できない", lambda d: None, "E:ロール STAT は使用終了",
        lambda s: role(s, "STAT").update(retired={"reason": {"ja": "架空: 統計は外部に委託"}}))
    add("使用終了のロールでも取り消しはできる",
        lambda d: user(d, "stat@example.org").update(grant=None, revoke=[{"role": "STAT"}]) or user(d, "stat@example.org").pop("grant"),
        "OK", lambda s: role(s, "STAT").update(retired={"reason": {"ja": "架空: 統計は外部に委託"}}))
    add("知らない施設への付与", lambda d: user(d, "crc.a@example.org")["grant"].append({"role": "CRC", "site": "009"}),
        "E:施設 009 は sites にありません")
    add("施設単位のロールに施設がない", lambda d: user(d, "subi.001@example.org")["grant"][0].pop("site"), "E:site を書いてください")
    add("範囲「試験」の権限を持つロールを施設を限って付与", lambda d: user(d, "cra@example.org")["grant"][0].update(site="001"),
        "E:施設を限って付与できません")
    add("同じ付与を 2 回", lambda d: user(d, "pi.001@example.org")["grant"].append({"role": "PI", "site": "001"}), "E:grant に 2 回")
    add("付与と取り消しの両方", lambda d: user(d, "crc.b@example.jp")["grant"].append({"role": "CRC", "site": "001"}),
        "E:grant と revoke の両方")
    add("全施設と特定の施設の両方で付与",
        lambda d: user(d, "stat@example.org")["grant"].extend([{"role": "VIEWER"}, {"role": "VIEWER", "site": "001"}]),
        "W:全施設と特定の施設の両方",
        lambda s: s["roles"].append({"code": "VIEWER", "name": {"ja": "閲覧"}, "permissions": ["data.view"]}))
    add("利用者の職務分離（定義の作成と公開の承認）", lambda d: user(d, "dm@example.org")["grant"].append({"role": "LEAD_DM"}),
        "E:spec.define と release.approve を同時に")
    add("利用者の職務分離（非盲検と入力）", lambda d: user(d, "rand@example.org")["grant"].append({"role": "CRC", "site": "002"}),
        "E:rand.unblinded_view と data.entry を同時に")
    add("取り消すロールは職務分離に数えない", lambda d: user(d, "rand@example.org").update(revoke=[{"role": "CRC", "site": "002"}]),
        "OK")
    add("施設単位のロールと試験全体のロールは併せて付与できない（PI と LEAD_DM。2026-12-16）",
        lambda d: user(d, "lead@example.org")["grant"].append({"role": "PI", "site": "001"}),
        "E:施設単位のロール PI と試験全体のロール LEAD_DM を併せて付与できません")
    add("施設単位のロールと試験全体のモニターも併せて付与できない",
        lambda d: user(d, "crc.a@example.org")["grant"].append({"role": "MONITOR"}),
        "E:施設単位のロール CRC と試験全体のロール MONITOR を併せて付与できません")
    add("研究事務局（見るだけ）は施設単位のロールと兼ねられる",
        lambda d: user(d, "office@example.org")["grant"].append({"role": "CRC", "site": "001"}), "OK")
    add("施設を限って付与したロールは試験全体に数えない",
        lambda d: user(d, "crc.a@example.org")["grant"].append({"role": "SITE_MON", "site": "002"}), "OK",
        lambda s: s["roles"].append({"code": "SITE_MON", "name": {"ja": "施設のモニター"},
                                     "permissions": ["study.read", "data.view", "query.read", "query.raise", "sdv.record"]}))
    add("GCP の登録中の施設に責任医師がいない", lambda d: user(d, "pi.003@example.jp").update(grant=[{"role": "SUBI", "site": "003"}]),
        "E:責任医師")
    add("GCP の登録終了の施設に責任医師がいない", lambda d: user(d, "pi.003@example.jp").update(grant=[{"role": "SUBI", "site": "003"}])
        or site(d, "003").update(status="enrollment_closed"), "W:責任医師")
    add("GCP の登録中の施設に契約の確認がない", lambda d: site(d, "001").pop("contract_signed"), "E:contract_signed が true ではありません")
    add("GCP の登録中の施設の実施医療機関の長の許可が false", lambda d: site(d, "001").update(head_approved=False),
        "E:head_approved が true ではありません")
    add("確認の印は真偽値だけ（準備中の施設でも）", lambda d: site(d, "002").update(irb_approved="2027-01-12"),
        "E:sites/1/irb_approved: '2027-01-12' is not of type 'boolean'")
    add("GCP 非適用なら契約の確認は要らない", lambda d: site(d, "001").pop("contract_signed"), "OK", non_gcp)
    add("GCP 非適用でも責任医師は要る（2026-12-16 の決定）",
        lambda d: user(d, "pi.001@example.org").update(grant=[{"role": "SUBI", "site": "001"}]), "E:責任医師", non_gcp)
    add("GCP 非適用でも承認の確認は要る", lambda d: site(d, "003").pop("irb_approved"), "E:irb_approved が true ではありません",
        non_gcp)
    add("GCP 非適用でも許可の確認は要る", lambda d: site(d, "003").pop("head_approved"), "E:head_approved が true ではありません",
        non_gcp)
    add("準備中の施設は確認がなくてよい", lambda d: site(d, "001").update(status="pending", irb_approved=False), "OK")
    add("中止の施設は確認と責任医師がなくてよい（2026-12-16）",
        lambda d: (site(d, "003").update(status="cancelled", irb_approved=False),
                   user(d, "pi.003@example.jp").update(grant=[{"role": "SUBI", "site": "003"}])), "OK")
    add("知らない状態", lambda d: site(d, "002").update(status="stopped"), "E:")
    add("spec と試験 OID が違う", lambda d: d.update(study="EXAMPLE-002"), "E:spec（EXAMPLE-001）と違います")
    return C


def test_mutations():
    sample_text = SAMPLE.read_text(encoding="utf-8")
    for label, f, expect, g in mutate_cases():
        spec = None
        if g is not None:
            spec = base_spec()
            g(spec)
        if isinstance(f, tuple):
            assert sample_text.count(f[0]) == 1, f[0]
            code, errs, warns = run(text=sample_text.replace(*f), spec=spec)
        else:
            d = base()
            f(d)
            code, errs, warns = run(d, spec=spec)
        if expect == "OK":
            ok, detail = code == 0 and not errs and not warns, f"{errs + warns}"
        else:
            kind, text = expect.split(":", 1)
            pool = errs if kind == "E" else warns
            ok = any(text in x for x in pool) and (kind == "E") == (code == 1)
            detail = f"期待 {expect} / 終了コード {code} / {errs + warns}"
        check(label, ok, detail)


# ---------------------------------------------------------------- 4. --spec は必須
def test_spec_required():
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            ops_lint.main([str(SAMPLE)])
        code = 0
    except SystemExit as e:
        code = e.code
    check("--spec がなければ実行しない（ロールは spec から読む）", code == 2, f"終了コード {code}")


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    test_fields()
    test_sample()
    test_mutations()
    test_spec_required()
    ok = all(results)
    print(f"\n{len(results)} ケース  結果: {'すべて合格' if ok else '不合格あり'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
