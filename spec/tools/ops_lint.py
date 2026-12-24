"""運用マスタの検証ツール（試作。spec ガイド 12 章、design/open_items.md OI-B14・OI-A11）

  python ops_lint.py <ops.yaml> --spec <spec.yaml> [--emit-mcp <フォルダ>] [-q] [--report <ファイル>]

運用マスタは、1 つの試験の施設と利用者の付与を書く YAML（スキーマ: ../schema/ops_master.schema.json）。
施設と利用者の行は MCP の site_plan・user_plan の rows と同じ項目で、そのまま MCP の入力に展開できる。
ロールは spec に書く（spec に roles がなければ標準のロール ../schema/standard_roles.yaml）。教育訓練は EDC の外（2026-12-19）。
ロールそのものの検査は spec_lint（access_check.py）が行う。

1. YAML の値（Python と Rails で読み込んだ値が変わる書き方。spec_lint と同じ）
2. JSON Schema による構造検証、試験 OID が spec と同じか
3. 施設: 重複、登録中の条件（承認日・実施医療機関の長の許可日・責任医師、GCP は契約日も。DS-04 4.2）、許可日が承認日より前の警告
4. 利用者: 重複、存在しない・使用終了のロール、存在しない施設、施設単位のロールの施設、施設を限った付与の可否（DS-01 5.1）、
   利用者ごとの職務分離（DS-01 5.5）
5. MCP の入力への展開（site_plan → user_plan → 施設の状態の site_plan の順）と、tools.yaml の inputSchema での検証

--emit-mcp を付けると、展開した MCP の入力を JSON で書き出す（01_site_plan.json、02_user_plan.json、03_site_status.json）。

終了コード: エラーがあれば 1、警告のみなら 0
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

import jsonschema
import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
from access_check import effective_roles, load_access_rules, load_site_role_exclusive, sod_hits  # noqa: E402
from spec_lint import Report, check_yaml_scalars  # noqa: E402
from specio import load_spec  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SCHEMA = ROOT / "spec" / "schema" / "ops_master.schema.json"
MCP_TOOLS = ROOT / "mcp" / "schema" / "generated" / "tools.uat.json"
MCP_MAX_ROWS = 500          # site_plan・user_plan の rows の maxItems
PI_PERMISSION = "form.sign"  # 責任医師の判定（DS-04 4.2）


def check_schema(ops, schema, r: Report):
    v = jsonschema.Draft202012Validator(schema, format_checker=jsonschema.FormatChecker())
    for e in sorted(v.iter_errors(ops), key=lambda e: [str(p) for p in e.absolute_path]):
        path = "/".join(str(p) for p in e.absolute_path) or "(root)"
        msg = e.message
        if isinstance(e.instance, int) and not isinstance(e.instance, bool) and e.validator == "type":
            msg += "\n        → 施設番号・医療機関コードの 001 のような値は、引用符で囲んでください（囲まないと数の 1 になる）"
        if e.validator == "anyOf" and path.startswith("users/"):
            msg = "grant と revoke のどちらもありません"
        if e.validator == "additionalProperties" and path == "(root)" and "'roles'" in msg:
            msg += "\n        → ロールは spec に書きます（spec ガイド 13 章）"
        r.err(f"schema {path}", msg)


def check_sites(ops, r: Report) -> dict:
    sites = {}
    for k, n in Counter(s["site"] for s in ops["sites"]).items():
        if n > 1:
            r.err("sites", f"施設番号 {k} が {n} 回書かれています")
    for k, n in Counter(s["institution_code"] for s in ops["sites"] if "institution_code" in s).items():
        if n > 1:
            r.err("sites", f"医療機関コード {k} が {n} 回書かれています（医療機関コードは試験の中で重複できない。DS-04 6.3）")
    tz_ok = _tz_checker()
    for i, s in enumerate(ops["sites"]):
        sites.setdefault(s["site"], s)
        if "timezone" in s and tz_ok and not tz_ok(s["timezone"]):
            r.err(f"sites/{i}（{s['site']}）", f"時刻帯 {s['timezone']} は IANA の名前ではありません")
    return sites


def _tz_checker():
    try:
        import zoneinfo
        names = zoneinfo.available_timezones()
        return (lambda t: t in names) if names else None
    except Exception:  # noqa: BLE001  時刻帯のデータがない環境では検査しない
        return None


def check_users(ops, roles, sites, scopes, sod, r: Report, excl=None) -> dict:
    """利用者の検査。施設ごとの責任医師（form.sign を施設を限って付与された人）の一覧を返す。
    excl は施設単位のロールと試験全体の付与を併せて持たせない規則（DS-01 5.5。2026-12-16。省けば access_rules.yaml から）"""
    excl = excl or load_site_role_exclusive()
    observe = set(excl["observe_only"])
    pis = defaultdict(list)
    for k, n in Counter(u["email"].lower() for u in ops["users"]).items():
        if n > 1:
            r.err("users", f"メール {k} が {n} 回書かれています（大文字と小文字は区別しない）。1 人を 1 か所にまとめてください")
    for i, u in enumerate(ops["users"]):
        where = f"users/{i}（{u['email']}）"
        seen = {}
        for action in ("grant", "revoke"):
            for g in u.get(action, []):
                key = (g["role"], g.get("site"))
                label = f"{g['role']}" + (f" @ 施設 {g['site']}" if g.get("site") else "（全施設）")
                if key in seen:
                    r.err(where, f"{label} が {'grant と revoke の両方' if seen[key] != action else action + ' に 2 回'}に書かれています")
                    continue
                seen[key] = action
                role = roles.get(g["role"])
                if role is None:
                    r.err(where, f"ロール {g['role']} は試験のロール（spec の roles、なければ標準のロール）にありません")
                    continue
                if g.get("site") is not None and g["site"] not in sites:
                    r.err(where, f"施設 {g['site']} は sites にありません")
                if action == "revoke":
                    continue
                if "retired" in role:
                    r.err(where, f"ロール {g['role']} は使用終了（spec の retired）です。付与できません")
                if role.get("site_scoped") and g.get("site") is None:
                    r.err(where, f"ロール {g['role']} は施設単位のロール（site_scoped: true）です。site を書いてください")
                if g.get("site") is not None:
                    study_only = sorted(p for p in role["permissions"] if scopes.get(p) == "study")
                    if study_only and not role.get("site_scoped"):
                        r.err(where, f"{label}: ロールに範囲が「試験」の権限 {'・'.join(study_only)} があり、"
                                     "施設を限って付与できません（付与時にエラー。DS-01 5.1）")
                    if PI_PERMISSION in role["permissions"]:
                        pis[g["site"]].append(u["email"])
        granted = {k for k, a in seen.items() if a == "grant" and k[0] in roles}
        for code in {c for c, s in granted if s is not None}:
            if (code, None) in granted:
                r.warn(where, f"ロール {code} を全施設と特定の施設の両方で付与しています（全施設の付与で足ります）")
        perms = set().union(*[set(roles[c]["permissions"]) for c, _ in granted]) if granted else set()
        for left, right, why in sod_hits(perms, sod):
            r.err(where, f"職務分離に反します: {'・'.join(left)} と {'・'.join(right)} を同時に持つことになります"
                         f"（{why}。付与のときに SOD_VIOLATION。DS-01 5.5）")
        site_roles = sorted({c for c, _ in granted if roles[c].get("site_scoped")})
        wide = sorted({c for c, s in granted if s is None and not set(roles[c]["permissions"]) <= observe})
        if site_roles and wide:
            r.err(where, f"施設単位のロール {'・'.join(site_roles)} と試験全体のロール {'・'.join(wide)} を併せて付与できません"
                         f"（{excl['reason']}。研究事務局のように見るだけのロールは除く。付与のときに SOD_VIOLATION。DS-01 5.5）")
    return pis


def check_site_conditions(ops, pis, category, r: Report):
    """登録中にする条件（DS-04 4.2）。spec がなく試験の区分が分からないときは検査しない。
    実施医療機関の長の許可と、GCP でない研究の責任医師は 2026-12-16 のユーザーの決定で足した（契約は GCP だけ）。
    条件は同じ日に日付から確認の印（true）に変えた"""
    if category is None:
        return
    for i, s in enumerate(ops["sites"]):
        st, where = s.get("status"), f"sites/{i}（{s['site']}）"
        if st in (None, "pending", "cancelled"):  # 中止（2026-12-16）は登録中の条件を問わない
            continue
        need = ["irb_approved", "head_approved"] + (["contract_signed"] if category == "gcp" else [])
        miss = [k for k in need if s.get(k) is not True]
        if miss:
            r.err(where, f"状態 {st} の施設の {'・'.join(miss)} が true ではありません（{category} の登録中の条件。DS-04 4.2）")
        if not pis.get(s["site"]):
            msg = (f"責任医師（この施設に限って {PI_PERMISSION} を持つロールを付与された人）が users にいません"
                   "（登録中の条件。GCP でない研究も同じ。DS-04 4.2）")
            if st == "enrolling":
                r.err(where, msg)
            elif st == "enrollment_closed":
                r.warn(where, msg + "。署名ができません")


# ---------------------------------------------------------------- MCP の入力への展開
def _chunks(rows):
    return [rows[i:i + MCP_MAX_ROWS] for i in range(0, len(rows), MCP_MAX_ROWS)] or [[]]


def to_mcp(ops) -> list:
    """運用マスタを MCP の呼び出しの列 [(ファイル名, ツール名, 引数)] にする。

    1. site_plan: 施設の追加・属性の更新（状態は除く。新しい施設は準備中になる）
    2. user_plan: 付与と取り消し（責任医師は、施設を登録中にする前に要る。GCP でない研究も。2026-12-16）
    3. site_plan: 施設の状態の変更（状態を書いた施設だけ）
    """
    base = {"study": ops["study"], "change_reason": ops["change_reason"]}
    site_rows = [{k: v for k, v in s.items() if k != "status"} for s in ops["sites"]]
    user_rows = []
    for u in ops["users"]:
        for action in ("revoke", "grant"):       # 取り消しを先に（職務分離の判定で、外す権限が残らないように）
            for g in u.get(action, []):
                row = {"action": action, "email": u["email"], "role": g["role"]}
                if "name" in u and action == "grant":
                    row["name"] = u["name"]
                if g.get("site") is not None:
                    row["site"] = g["site"]
                user_rows.append(row)
    status_rows = [{"site": s["site"], "status": s["status"]} for s in ops["sites"] if "status" in s]
    calls = []
    for stem, tool, rows in (("01_site_plan", "site_plan", site_rows), ("02_user_plan", "user_plan", user_rows),
                             ("03_site_status", "site_plan", status_rows)):
        if not rows:
            continue
        parts = _chunks(rows)
        for j, part in enumerate(parts, 1):
            name = f"{stem}.json" if len(parts) == 1 else f"{stem}_{j}.json"
            calls.append((name, tool, dict(base, rows=part)))
    return calls


def check_mcp(calls, r: Report, tools_path=MCP_TOOLS):
    tools = {t["name"]: t for t in json.loads(Path(tools_path).read_text(encoding="utf-8"))["tools"]}
    for name, tool, args in calls:
        v = jsonschema.Draft202012Validator(tools[tool]["inputSchema"], format_checker=jsonschema.FormatChecker())
        for e in v.iter_errors(args):
            path = "/".join(str(p) for p in e.absolute_path) or "(root)"
            r.err(f"MCP {name}", f"{tool} の inputSchema に合いません（{path}）: {e.message}。"
                                 "運用マスタのスキーマと tools.yaml が食い違っています")
    n = Counter(t for _, t, _ in calls)
    r.info("MCP", "展開: " + "、".join(f"{name}（{len(a['rows'])} 行）" for name, _, a in calls)
           + f"。呼び出し {sum(n.values())} 回")


def main(argv=None):
    ap = argparse.ArgumentParser(description="運用マスタの検証")
    ap.add_argument("ops")
    ap.add_argument("--spec", required=True, help="試験のスペック（ロール・試験 OID・試験の区分を読む）")
    ap.add_argument("--schema", default=str(DEFAULT_SCHEMA))
    ap.add_argument("--emit-mcp", help="MCP の入力（JSON）を書き出すフォルダ")
    ap.add_argument("-q", "--quiet", action="store_true", help="INFO を表示しない")
    ap.add_argument("--report", help="結果を UTF-8 のテキストファイルにも保存する")
    a = ap.parse_args(argv)

    def finish(lines, code):
        print("\n".join(lines))
        if a.report:
            Path(a.report).write_text("\n".join(lines) + "\n", encoding="utf-8")
        return code

    try:
        ops = load_spec(a.ops)
        spec = load_spec(a.spec)
    except yaml.YAMLError as e:
        m = getattr(e, "problem_mark", None)
        where = f"{m.line + 1} 行 {m.column + 1} 桁" if m else "不明"
        return finish([f"[ERROR] YAML の文法エラー（{where}）: {getattr(e, 'problem', e)}"], 1)
    scopes, sod = load_access_rules()
    excl = load_site_role_exclusive()
    schema = json.loads(Path(a.schema).read_text(encoding="utf-8"))
    r = Report()
    check_yaml_scalars(a.ops, r)
    check_schema(ops, schema, r)
    if not r.errors:
        st = (spec or {}).get("study", {})
        category = st.get("regulatory_category")
        if st.get("oid") != ops["study"]:
            r.err("study", f"試験 OID {ops['study']} が spec（{st.get('oid')}）と違います")
        role_list, written = effective_roles(spec or {})
        roles = {}
        for x in role_list:
            roles.setdefault(x["code"], x)
        r.info("roles", f"ロールは {'spec の roles' if written else '標準のロール（spec に roles がない）'} の {len(roles)} 個")
        sites = check_sites(ops, r)
        pis = check_users(ops, roles, sites, scopes, sod, r, excl)
        check_site_conditions(ops, pis, category, r)
        calls = to_mcp(ops)
        check_mcp(calls, r)
        if a.emit_mcp and not r.errors:
            out = Path(a.emit_mcp)
            out.mkdir(parents=True, exist_ok=True)
            for name, tool, args in calls:
                (out / name).write_text(json.dumps({"tool": tool, "arguments": args}, ensure_ascii=False, indent=2) + "\n",
                                        encoding="utf-8")
            r.info("MCP", f"{len(calls)} ファイルを {out} に書き出しました")
        elif a.emit_mcp:
            r.info("MCP", "エラーがあるため書き出していません")

    d = ops if isinstance(ops, dict) else {}
    cnt = lambda k: len(d[k]) if isinstance(d.get(k), list) else 0   # noqa: E731
    n_rows = sum(len(u.get(k) or []) for u in (d.get("users") or []) if isinstance(u, dict) for k in ("grant", "revoke"))
    lines = r.errors + r.warnings + ([] if a.quiet else r.infos) + [
        "", f"対象: {d.get('study')}  施設 {cnt('sites')} / 利用者 {cnt('users')}（付与・取り消し {n_rows} 行）",
        f"結果: エラー {len(r.errors)} 件、警告 {len(r.warnings)} 件"]
    return finish(lines, 1 if r.errors else 0)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main())
