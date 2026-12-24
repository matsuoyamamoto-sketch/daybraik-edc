"""spec のロールの検査（spec/tools/access_check.py、spec_lint の 9）のテスト（design/open_items.md OI-A11）

  python spec/tests/test_roles.py

1. 写しの一致: access_rules.yaml と DS-01 5.1（権限と範囲）・5.5（職務分離）、tools.yaml の permissions がその部分集合
2. 標準のロール（standard_roles.yaml）が検査に通り、少人数の最小の構成（中央 2 人）が職務分離に合う
3. 見本の spec（roles を書いた sample_study、roles を省いた EX-001）がエラーなしで通る
4. sample_study に誤りを 1 つずつ入れ、期待するエラー・警告が出る
"""
from __future__ import annotations

import contextlib
import copy
import io
import re
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "spec" / "tools"))
import access_check  # noqa: E402
import spec_lint  # noqa: E402
from specio import load_spec  # noqa: E402

SAMPLE = ROOT / "spec" / "examples" / "sample_study.yaml"
EX001 = ROOT / "studies" / "EX-001" / "EX-001_spec.yaml"
DS01 = ROOT / "design" / "detailed" / "DS-01_共通基盤.md"
TOOLS = ROOT / "mcp" / "schema" / "tools.yaml"

results = []


def check(label, ok, detail=""):
    results.append(ok)
    print(f"{'OK' if ok else 'NG'}  {label}" + ("" if ok else f"\n      {detail}"))


def lint(spec: dict):
    """spec を spec_lint で検査し、(終了コード, エラー, 警告, 情報) を返す"""
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "spec.yaml"
        p.write_text(yaml.safe_dump(spec, allow_unicode=True, sort_keys=False), encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()):
            code = spec_lint.main([str(p), "--report", str(Path(td) / "r.txt")])
        lines = (Path(td) / "r.txt").read_text(encoding="utf-8").splitlines()
    pick = lambda tag: [x for x in lines if x.startswith(tag)]   # noqa: E731
    return code, pick("[ERROR]"), pick("[WARN ]"), pick("[INFO ]")


def role(d, code):
    return next(x for x in d["roles"] if x["code"] == code)


# ---------------------------------------------------------------- 1. 写しの一致
def test_copies():
    scopes, sod = access_check.load_access_rules()
    ds = DS01.read_text(encoding="utf-8")
    sec = ds[ds.index("### 5.1 権限の一覧"):ds.index("### 5.2 表")]
    sc = {"試験": "study", "試験・施設": "study_site", "全体": "global"}
    doc = {c: sc[s.strip()] for c, s in re.findall(r"^\| `([a-z_]+\.[a-z_]+)` \| ([^|]+?) \|", sec, re.M)}
    check(f"access_rules.yaml の権限と範囲が DS-01 5.1 と一致（{len(doc)} 件）", doc == scopes,
          f"DS-01 だけ: {sorted(set(doc.items()) - set(scopes.items()))} / 写しだけ: {sorted(set(scopes.items()) - set(doc.items()))}")
    s55 = ds[ds.index("### 5.5 職務分離"):]
    s55 = s55[:s55.index("\n- 組の判定")]
    pairs = set()
    for line in s55.splitlines():
        if line.startswith("| `"):
            left, right = line.split("|")[1].split(" と ")
            for a in re.findall(r"`([a-z_.]+)`", left):
                for b in re.findall(r"`([a-z_.]+)`", right):
                    pairs.add((a, b))
    mine = {(a, b) for rule in sod for a in rule["left"] for b in rule["right"]}
    check(f"access_rules.yaml の職務分離が DS-01 5.5 と一致（{len(pairs)} 組）", pairs == mine,
          f"DS-01 だけ: {sorted(pairs - mine)} / 写しだけ: {sorted(mine - pairs)}")
    tools = yaml.safe_load(TOOLS.read_text(encoding="utf-8"))
    extra = sorted(set(tools["permissions"]) - set(scopes))
    check("tools.yaml の permissions が DS-01 5.1 の部分集合", not extra, f"一覧にない: {extra}")


# ---------------------------------------------------------------- 2. 標準のロール
def test_standard():
    scopes, sod = access_check.load_access_rules()
    std = access_check.load_standard_roles()
    r = spec_lint.Report()
    access_check.check_roles(std, scopes, sod, r, "double_blind")
    check(f"標準のロール {len(std)} 個がエラー・警告なしで通る", not r.errors and not r.warnings, f"{r.errors + r.warnings}")
    perms = {x["code"]: set(x["permissions"]) for x in std}
    hits = lambda *codes: access_check.sod_hits(set().union(*[perms[c] for c in codes]), sod)   # noqa: E731
    check("少人数の構成: DM と LEAD_DM は別の人（1 人が兼ねると職務分離に反する）", len(hits("DM", "LEAD_DM")) == 1,
          f"{hits('DM', 'LEAD_DM')}")
    check("少人数の構成: LEAD_DM は RAND_MGR を兼ねられる（盲検の試験で割付表を扱う人を増やさずに済む）",
          not hits("LEAD_DM", "RAND_MGR"))
    check("少人数の構成: DM・PI・CRC は RAND_MGR を兼ねられない",
          all(hits(c, "RAND_MGR") for c in ("DM", "PI", "CRC")))
    asks = {"release.request": "release.approve", "study.lifecycle": "study.lifecycle_approve", "form.lock": "form.unlock_approve",
            "rand.key_open_request": "rand.key_open_approve"}
    split = all(a in perms["DM"] and b in perms["LEAD_DM"] and b not in perms["DM"] for a, b in asks.items())
    check("少人数の構成: 申請（DM）と承認（LEAD_DM）が分かれている（公開・終了・ロック解除・キーオープン）", split)
    check("DM と LEAD_DM は試験全体の利用者の管理（user.manage）を持つ（LEAD_DM は 2026-12-16 から）",
          "user.manage" in perms["DM"] and "user.manage" in perms["LEAD_DM"])
    check("DM と LEAD_DM は uat.test（UAT のテスト用の役の切り替え。DS-01 5.7）を持ち、施設単位のロールは持たない（2026-12-16）",
          "uat.test" in perms["DM"] and "uat.test" in perms["LEAD_DM"]
          and not any("uat.test" in perms[c] for c in perms if c in ("PI", "SUBI", "CRC")))
    observe = {"study.read", "query.read", "kri.read"}
    check("研究事務局（STUDY_OFFICE）は進み具合だけを見る（試験の設定・クエリ・KRI。判断・入力・出力・入力値・監査証跡の権限がない）",
          perms["STUDY_OFFICE"] == observe, f"{sorted(perms['STUDY_OFFICE'])}")
    excl = access_check.load_site_role_exclusive()
    check("施設単位のロールと併せて持てる試験全体のロールは、研究事務局と同じ見るだけの権限だけ（DS-01 5.5。2026-12-16）",
          set(excl["observe_only"]) == observe, f"{excl['observe_only']}")
    check("研究事務局はどのロールと兼ねても職務分離に反しない（判断の権限を持たない）",
          not any(hits("STUDY_OFFICE", c) for c in perms if c != "STUDY_OFFICE" and not access_check.sod_hits(perms[c], sod)))
    check("標準のロールの施設単位は PI・SUBI・CRC", sorted(c for c in perms if next(x for x in std if x["code"] == c).get("site_scoped"))
          == ["CRC", "PI", "SUBI"])
    check("施設のロール（PI・SUBI・CRC）は study.read（範囲「試験・施設」）を持つ（試験の定義・プロトコル原本・CRF 見本を見る）",
          scopes.get("study.read") == "study_site" and all("study.read" in perms[c] for c in ("PI", "SUBI", "CRC")))


# ---------------------------------------------------------------- 3. 見本
def test_samples():
    code, errs, warns, infos = lint(load_spec(str(SAMPLE)))
    check("sample_study（roles を書いた形）がエラーなし（警告は AI 生成の 1 件だけ）",
          code == 0 and not errs and all("origin" in w for w in warns), f"{errs + warns}")
    code, errs, warns, infos = lint(load_spec(str(EX001)))
    check("EX-001（roles を省いた形）がエラーなしで、標準のロールを使う",
          code == 0 and not errs and any("標準のロール 9 個" in x for x in infos), f"{errs + warns}")
    # 例の spec（開発の DEMO-003 の元）は標準のロールをそのまま書き、足すのは独自のロールだけ（標準を変えたら例も直す。
    # 2026-12-16 に PI へ user.manage を足したときに足した）
    std = {x["code"]: x for x in access_check.load_standard_roles()}
    sample = {x["code"]: x for x in load_spec(str(SAMPLE))["roles"]}
    differ = sorted(c for c, x in std.items()
                    if c not in sample or set(sample[c]["permissions"]) != set(x["permissions"])
                    or bool(sample[c].get("site_scoped")) != bool(x.get("site_scoped")))
    check("sample_study の標準のロールは標準と同じ権限・施設単位", not differ, f"{differ}")


# ---------------------------------------------------------------- 4. 誤りを入れる
def cases():
    C = []

    def add(label, f, expect):
        C.append((label, f, expect))

    add("標準のロールが足りない", lambda d: d["roles"].remove(role(d, "STAT")), "E:標準のロール STAT がありません")
    add("使わない標準のロールは retired で残せる",
        lambda d: role(d, "STAT").update(retired={"reason": {"ja": "架空: 統計は外部に委託"}}), "OK")
    add("知らない権限", lambda d: role(d, "STAT")["permissions"].append("data.delete"), "E:DS-01 5.1 の一覧にありません")
    add("範囲が「全体」の権限", lambda d: role(d, "DM")["permissions"].append("user.admin"), "E:範囲が「全体」")
    add("盲検ロールに rand.unblinded_view", lambda d: role(d, "RAND_MGR").pop("blinded"), "E:盲検ロールにできません")
    add("rand.unblinded_view のない非盲検ロール", lambda d: role(d, "STAT").update(blinded=False), "W:rand.unblinded_view がありません")
    add("1 つのロールに職務分離の組", lambda d: role(d, "DM")["permissions"].append("release.approve"), "E:1 つのロールに入れています")
    add("施設単位のロールに範囲「試験」の権限", lambda d: role(d, "CRC")["permissions"].append("kri.read"),
        "E:site_scoped: true）に範囲が「試験」")
    add("ロールの重複", lambda d: d["roles"].append(copy.deepcopy(role(d, "STAT"))), "E:ロール STAT が 2 回")
    add("ロールのスキーマ（コードの形）", lambda d: role(d, "STAT").update(code="stat"), "E:does not match")
    add("roles を省くと標準のロール", lambda d: d.pop("roles"), "OK")
    return C


def test_mutations():
    for label, f, expect in cases():
        d = load_spec(str(SAMPLE))
        f(d)
        code, errs, warns, _ = lint(d)
        warns = [w for w in warns if "origin" not in w]     # 見本の AI 生成の警告は除く
        if expect == "OK":
            ok, detail = code == 0 and not errs and not warns, f"{errs + warns}"
        else:
            kind, text = expect.split(":", 1)
            pool = errs if kind == "E" else warns
            ok = any(text in x for x in pool) and (kind == "E") == (code == 1)
            detail = f"期待 {expect} / 終了コード {code} / {errs + warns}"
        check(label, ok, detail)


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    test_copies()
    test_standard()
    test_samples()
    test_mutations()
    ok = all(results)
    print(f"\n{len(results)} ケース  結果: {'すべて合格' if ok else '不合格あり'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
