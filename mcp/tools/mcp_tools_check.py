"""MCP ツール定義（mcp/schema/tools.yaml）の検査と生成。

使い方:
    python mcp/tools/mcp_tools_check.py                 # 検査のみ
    python mcp/tools/mcp_tools_check.py --write         # 検査して generated/ に出力
    python mcp/tools/mcp_tools_check.py --matrix        # ツール × 環境の表（Markdown）を表示

生成物（mcp/schema/generated/）:
    tools.uat.json / tools.production.json  MCP の tools/list で返す定義（その環境で公開するツールだけ）
    policy.json                             Rails 側の認可表（スコープ・権限・環境ごとの効果）

検査規則は mcp/docs/mcp_tool_design.md の 9 章に対応する（R01〜R18）。
"""
from __future__ import annotations

import argparse
import copy
import json
import re
import sys
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "schema" / "tools.yaml"
OUT = ROOT / "schema" / "generated"

KINDS = {"read", "plan", "apply"}
EFFECTS = {"read", "direct", "request", "draft", "none"}
NAME_RE = re.compile(r"^[a-z][a-z0-9]*(_[a-z0-9]+)*$")
# 出力に現れてはならない名前（割付群・割付表・シード・キット番号）。URS-RND-008/010
DENY_NAMES = re.compile(r"^(arm|arm_code|arms|treatment|treatment_group|allocation|allocations|"
                        r"randomization_list|randomization_table|seed|random_seed|kit_no|kit_number|unblind\w*)$")
PAGING = {"cursor", "page_size"}
KIND_LABEL = {"read": "読取", "plan": "plan", "apply": "apply"}
EFFECT_LABEL = {"read": "読取", "direct": "即時反映", "request": "申請", "draft": "下書き", "none": "—"}


class Report:
    def __init__(self):
        self.errors: list[str] = []
        self.warnings: list[str] = []

    def err(self, where, msg):
        self.errors.append(f"[ERROR] {where}: {msg}")

    def warn(self, where, msg):
        self.warnings.append(f"[WARN ] {where}: {msg}")


# ------------------------------------------------------------ $ref の展開
def resolve(node, defs, stack=()):
    """'#/$defs/X' を展開する。$ref と並んだキー（description 等）は上書きとして重ねる。"""
    if isinstance(node, list):
        return [resolve(n, defs, stack) for n in node]
    if not isinstance(node, dict):
        return node
    if "$ref" in node:
        ref = node["$ref"]
        if not ref.startswith("#/$defs/"):
            raise ValueError(f"外部参照は使えません: {ref}")
        name = ref.removeprefix("#/$defs/")
        if name not in defs:
            raise ValueError(f"$defs/{name} がありません")
        if name in stack:
            raise ValueError(f"$defs の循環参照: {' -> '.join(stack + (name,))}")
        base = resolve(copy.deepcopy(defs[name]), defs, stack + (name,))
        extra = {k: resolve(v, defs, stack) for k, v in node.items() if k != "$ref"}
        base.update(extra)
        return base
    return {k: resolve(v, defs, stack) for k, v in node.items()}


def refs_in(node, acc: set):
    if isinstance(node, dict):
        if isinstance(node.get("$ref"), str):
            acc.add(node["$ref"].removeprefix("#/$defs/"))
        for v in node.values():
            refs_in(v, acc)
    elif isinstance(node, list):
        for v in node:
            refs_in(v, acc)
    return acc


def walk_props(schema, path="$"):
    """スキーマ中のすべての (パス, プロパティ名, 部分スキーマ) を列挙する。"""
    if isinstance(schema, dict):
        for name, sub in (schema.get("properties") or {}).items():
            yield path, name, sub
            yield from walk_props(sub, f"{path}.{name}")
        for key in ("items", "additionalProperties", "not"):
            if isinstance(schema.get(key), dict):
                yield from walk_props(schema[key], f"{path}[{key}]")
        for key in ("oneOf", "anyOf", "allOf"):
            for i, sub in enumerate(schema.get(key) or []):
                yield from walk_props(sub, f"{path}.{key}[{i}]")


def formats_in(schema):
    found = []
    def rec(n, path):
        if isinstance(n, dict):
            if n.get("format") in ("date", "date-time"):
                found.append(path)
            for k, v in n.items():
                rec(v, f"{path}.{k}")
        elif isinstance(n, list):
            for i, v in enumerate(n):
                rec(v, f"{path}[{i}]")
    rec(schema, "$")
    return found


def annotations(t) -> dict:
    x = t["x-edc"]
    if x["kind"] == "read":
        return {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False}
    if x["kind"] == "plan":   # 業務データは変えない（plan の記録だけを残す）
        return {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False}
    return {"readOnlyHint": False, "destructiveHint": bool(x.get("destructive", False)),
            "idempotentHint": False, "openWorldHint": False}


# ------------------------------------------------------------ 検査
def check(doc) -> tuple[Report, list[dict]]:
    r = Report()
    defs = doc.get("$defs", {})
    limits = doc["limits"]
    scopes, perms, envs = set(doc["scopes"]), set(doc["permissions"]), list(doc["envs"])
    tools = doc["tools"]
    names = [t.get("name", "?") for t in tools]
    by_name = {t["name"]: t for t in tools}

    # R01 名前
    for n in names:
        if not NAME_RE.match(n) or len(n) > 64:
            r.err(n, "ツール名は英小文字と _ だけで 64 文字以内（例: spec_plan）")
    for n in {n for n in names if names.count(n) > 1}:
        r.err(n, "ツール名が重複しています")

    used_defs: set = set()
    bundled = []
    for t in tools:
        n = t["name"]
        x = t.get("x-edc")
        if not isinstance(x, dict):
            r.err(n, "x-edc がありません")
            continue
        # R14 説明
        if not t.get("title") or not t.get("description"):
            r.err(n, "title と description は必須です")
        # R02 必須属性
        kind = x.get("kind")
        if kind not in KINDS:
            r.err(n, f"kind は {sorted(KINDS)} のいずれか")
            continue
        if x.get("scope") not in scopes:
            r.err(n, f"scope '{x.get('scope')}' は scopes にありません")
        study_scoped = x.get("study_scoped", True)
        if x.get("permission") is None:
            if study_scoped:
                r.err(n, "試験単位のツールには permission が必要です")
        elif x["permission"] not in perms:
            r.err(n, f"permission '{x['permission']}' は permissions にありません")
        ev = x.get("envs") or {}
        if set(ev) != set(envs):
            r.err(n, f"envs にはすべての環境 {envs} の効果を書いてください")
        for e, eff in ev.items():
            if eff not in EFFECTS:
                r.err(n, f"envs.{e} の値 '{eff}' が不正です")
        # R03 環境ごとの効果
        for e, eff in ev.items():
            if kind == "read" and eff not in ("read", "none"):
                r.err(n, f"読み取りツールの envs.{e} は read か none")
            if kind != "read" and eff == "read":
                r.err(n, f"plan / apply ツールの envs.{e} に read は使えません")
        if ev.get("production") == "direct":
            r.err(n, "本番で即時反映（direct）するツールは作れません。本番は request（承認待ちの申請）か draft（URS-MCP-004）")
        if all(v == "none" for v in ev.values()):
            r.warn(n, "どの環境にも公開されません")

        # $ref の展開とスキーマの妥当性（R16）
        try:
            refs_in(t.get("inputSchema"), used_defs)
            refs_in(t.get("outputSchema"), used_defs)
            ins = resolve(copy.deepcopy(t["inputSchema"]), defs)
            outs = resolve(copy.deepcopy(t["outputSchema"]), defs)
        except (KeyError, ValueError) as e:
            r.err(n, f"スキーマを展開できません: {e}")
            continue
        for label, s in (("inputSchema", ins), ("outputSchema", outs)):
            try:
                Draft202012Validator.check_schema(s)
            except Exception as e:  # noqa: BLE001
                r.err(n, f"{label} が JSON Schema として不正: {getattr(e, 'message', e)}")

        props_in = ins.get("properties", {})
        req_in = set(ins.get("required", []))
        props_out = outs.get("properties", {})
        # R08 入力は閉じたオブジェクト
        if ins.get("type") != "object" or ins.get("additionalProperties") is not False:
            r.err(n, "inputSchema は type: object かつ additionalProperties: false にしてください")
        # R07 試験の指定
        if study_scoped and "study" not in req_in:
            r.err(n, "試験単位のツールは study を必須にしてください")
        # R09 request_id
        if "request_id" not in outs.get("required", []):
            r.err(n, "outputSchema の required に request_id がありません（監査証跡との照合用）")
        # R05 apply の入出力
        if kind == "apply":
            if req_in != {"study", "plan_id", "plan_digest"} or set(props_in) != req_in:
                r.err(n, "apply の入力は study・plan_id・plan_digest だけにしてください（$defs/ApplyInput）")
            if "effect" not in outs.get("required", []):
                r.err(n, "apply の出力に effect（direct / request / draft）が必要です（$defs/ApplyResult）")
        # R06 plan の出力
        if kind == "plan":
            ph = props_out.get("plan", {})
            if not {"plan_id", "plan_digest", "applicable", "validation"} <= set(ph.get("required", [])):
                r.err(n, "plan の出力に plan（$defs/PlanHeader: plan_id・plan_digest・applicable・validation）が必要です")
        # R10 ページング
        data_like = x.get("permission") in ("data.read_ai", "query.read", "query.draft")
        if x.get("paged"):
            if not PAGING <= set(props_in):
                r.err(n, "paged のツールは cursor と page_size を入力に持ってください")
            else:
                mx = props_in["page_size"].get("maximum")
                lim = limits["data_page_max"] if data_like else limits["list_page_max"]
                if mx is None or mx > lim:
                    r.err(n, f"page_size の maximum は {lim} 以下にしてください（URS-MCP-006）")
            if not {"items", "next_cursor"} <= set(props_out):
                r.err(n, "paged のツールは出力に items と next_cursor を持ってください")
        elif kind == "read" and any(p.get("type") == "array" and k == "items" for k, p in props_out.items()):
            r.warn(n, "一覧を返すようですが paged ではありません")
        # R11 絞り込み条件の必須化
        if x.get("permission") == "data.read_ai":
            if not x.get("paged"):
                r.err(n, "臨床データを返すツールは paged: true にしてください（URS-MCP-006）")
            if not x.get("filter_required"):
                r.err(n, "臨床データを返すツールは filter_required: true にしてください（URS-MCP-006）")
        if x.get("filter_required"):
            extra_req = req_in - {"study"} - PAGING
            if not extra_req and not ins.get("anyOf"):
                r.err(n, "filter_required なのに、study 以外の必須の絞り込み条件（required か anyOf）がありません")
            for alt in ins.get("anyOf", []):
                for k in alt.get("required", []):
                    if k not in props_in:
                        r.err(n, f"anyOf の required '{k}' が properties にありません")
        # R12 出力に割付群・シード等がないこと
        for path, pname, _ in walk_props(outs):
            if DENY_NAMES.match(pname):
                r.err(n, f"出力に '{pname}'（{path}）があります。割付群・割付表・シード・キット番号は MCP で返せません（URS-RND-008/010）")
        # R13 臨床データ・クエリ系は実日付を返さない
        if x.get("scope") in ("edc.data", "edc.query"):
            for p in formats_in(outs):
                r.err(n, f"出力 {p} が実日付（format: date / date-time）です。AI には相対日か経過日数で返してください（URS-MCP-007）")
        # R18 件数上限と limits の整合
        for key, lim_key in (("drafts", "query_drafts_max"), ("rows", "bulk_rows_max")):
            if key in props_in and props_in[key].get("maxItems", 10**9) > limits[lim_key]:
                r.err(n, f"{key} の maxItems が limits.{lim_key}（{limits[lim_key]}）を超えています")
        if n == "uat_testdata_plan" and props_in.get("subjects", {}).get("maxItems", 10**9) > limits["testdata_subjects_max"]:
            r.err(n, "subjects の maxItems が limits.testdata_subjects_max を超えています")
        if "spec_yaml" in props_in and props_in["spec_yaml"].get("maxLength", 10**12) > limits["spec_yaml_max_bytes"]:
            r.err(n, "spec_yaml の maxLength が limits.spec_yaml_max_bytes を超えています")

        bundled.append({"name": n, "title": t["title"], "description": t["description"].strip(),
                        "inputSchema": ins, "outputSchema": outs, "annotations": annotations(t), "x": x})

    # R04 plan と apply の対応
    plans = {t["name"] for t in tools if t.get("x-edc", {}).get("kind") == "plan"}
    paired = set()
    for t in tools:
        x = t.get("x-edc", {})
        if x.get("kind") != "apply":
            continue
        p = x.get("plan")
        if p not in plans:
            r.err(t["name"], f"x-edc.plan '{p}' は plan ツールではありません")
            continue
        paired.add(p)
        px = by_name[p]["x-edc"]
        if p.removesuffix("_plan") != t["name"].removesuffix("_apply"):
            r.err(t["name"], f"名前の対応が崩れています（{p} ↔ {t['name']}）")
        for k in ("scope", "permission", "envs"):
            if px.get(k) != x.get(k):
                r.err(t["name"], f"{k} が {p} と一致しません")
    for p in sorted(plans - paired):
        r.err(p, "対応する apply ツールがありません")

    # R15 使われていない $defs
    for d in sorted(set(defs) - used_defs - nested_defs(defs, used_defs)):
        r.warn(f"$defs/{d}", "どこからも参照されていません")
    return r, bundled


def nested_defs(defs, used):
    acc: set = set()
    frontier = set(used)
    while frontier:
        nxt = set()
        for d in frontier:
            for ref in refs_in(defs.get(d), set()):
                if ref not in acc and ref not in used:
                    acc.add(ref)
                    nxt.add(ref)
        frontier = nxt
    return acc


# ------------------------------------------------------------ 出力
def write(doc, bundled):
    OUT.mkdir(parents=True, exist_ok=True)
    for env in doc["envs"]:
        tools = [{k: b[k] for k in ("name", "title", "description", "inputSchema", "outputSchema", "annotations")}
                 for b in bundled if b["x"]["envs"][env] != "none"]
        p = OUT / f"tools.{env}.json"
        p.write_text(json.dumps({"version": doc["version"], "env": env, "tools": tools},
                                ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"出力: {p.relative_to(ROOT.parent)}（{len(tools)} ツール）")
    policy = {b["name"]: {k: b["x"].get(k) for k in
                          ("group", "kind", "scope", "permission", "envs", "plan", "destructive",
                           "paged", "filter_required")} | {"study_scoped": b["x"].get("study_scoped", True)}
              for b in bundled}
    p = OUT / "policy.json"
    p.write_text(json.dumps({"version": doc["version"], "limits": doc["limits"], "tools": policy},
                            ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"出力: {p.relative_to(ROOT.parent)}")


def matrix(doc, bundled) -> str:
    rows = ["| ツール | 名称 | 種類 | スコープ | 権限 | UAT | 本番 |", "|---|---|---|---|---|---|---|"]
    for b in bundled:
        x = b["x"]
        rows.append(f"| `{b['name']}` | {b['title']} | {KIND_LABEL[x['kind']]} | {x['scope']} | "
                    f"{x.get('permission') or '—'} | {EFFECT_LABEL[x['envs']['uat']]} | {EFFECT_LABEL[x['envs']['production']]} |")
    return "\n".join(rows)


def main():
    ap = argparse.ArgumentParser(description="MCP ツール定義の検査と生成")
    ap.add_argument("src", nargs="?", default=str(SRC))
    ap.add_argument("--write", action="store_true", help="generated/ に tools.<env>.json と policy.json を出力")
    ap.add_argument("--matrix", action="store_true", help="ツール × 環境の表を Markdown で表示")
    a = ap.parse_args()
    try:
        doc = yaml.safe_load(Path(a.src).read_text(encoding="utf-8"))
    except yaml.YAMLError as e:
        print(f"[ERROR] YAML を読めません: {e}")
        sys.exit(1)
    r, bundled = check(doc)
    for m in r.errors + r.warnings:
        print(m)
    kinds = {k: sum(1 for b in bundled if b["x"]["kind"] == k) for k in ("read", "plan", "apply")}
    print(f"\nツール {len(doc['tools'])} 件（読取 {kinds['read']} / plan {kinds['plan']} / apply {kinds['apply']}）"
          f"  本番で公開 {sum(1 for b in bundled if b['x']['envs']['production'] != 'none')} 件")
    print(f"結果: エラー {len(r.errors)} 件、警告 {len(r.warnings)} 件")
    if a.matrix:
        print("\n" + matrix(doc, bundled))
    if r.errors:
        sys.exit(1)
    if a.write:
        write(doc, bundled)


if __name__ == "__main__":
    main()
