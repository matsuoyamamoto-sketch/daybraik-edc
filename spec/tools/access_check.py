"""ロールの検査（spec_lint と ops_lint が使う。design/open_items.md OI-A11。教育訓練は EDC の外。2026-12-19）

- 権限の範囲と職務分離の組: ../schema/access_rules.yaml（DS-01 5.1・5.5 の写し）
- 標準のロール一式: ../schema/standard_roles.yaml（試験の作成時に EDC が入れる。spec に roles がなければこのまま使う）
"""
from __future__ import annotations

from collections import Counter
from pathlib import Path

import yaml

SCHEMA_DIR = Path(__file__).resolve().parents[1] / "schema"
ACCESS_RULES = SCHEMA_DIR / "access_rules.yaml"
STANDARD_ROLES = SCHEMA_DIR / "standard_roles.yaml"


def load_access_rules(path=ACCESS_RULES):
    """(権限 → 範囲 study / study_site / global, 職務分離の組の一覧)"""
    d = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
    return {k: v["scope"] for k, v in d["permissions"].items()}, d["sod"]


def load_site_role_exclusive(path=ACCESS_RULES) -> dict:
    """施設単位のロールと試験全体の付与を同じ人に併せて持たせない規則（DS-01 5.5。2026-12-16）。{observe_only, reason}"""
    return yaml.safe_load(Path(path).read_text(encoding="utf-8"))["site_role_exclusive"]


def load_standard_roles(path=STANDARD_ROLES) -> list:
    return yaml.safe_load(Path(path).read_text(encoding="utf-8"))["roles"]


def effective_roles(spec) -> tuple[list, bool]:
    """試験で使うロールの一覧と、spec に書いてあるか（なければ標準のロール）"""
    if spec is not None and "roles" in spec:
        return spec["roles"], True
    return load_standard_roles(), False


def sod_hits(perms: set, sod) -> list:
    """持っている権限の集合が反する職務分離の組（(左, 右, 理由) の一覧）"""
    hits = []
    for rule in sod:
        left = sorted(perms & set(rule["left"]))
        right = sorted(perms & set(rule["right"]))
        if left and right:
            hits.append((left, right, rule["reason"]))
    return hits


def check_roles(roles, scopes, sod, r, blinding=None, prefix="roles"):
    """ロールの一覧の検査（重複・権限・盲検の区分・1 つのロールの中の職務分離・施設単位のロールの権限の範囲）"""
    for k, n in Counter(x["code"] for x in roles).items():
        if n > 1:
            r.err(prefix, f"ロール {k} が {n} 回定義されています")
    for i, role in enumerate(roles):
        where = f"{prefix}/{i}（{role['code']}）"
        perms = set(role["permissions"])
        for p in role["permissions"]:
            if p not in scopes:
                r.err(where, f"権限 {p} は DS-01 5.1 の一覧にありません")
            elif scopes[p] == "global":
                r.err(where, f"権限 {p} は範囲が「全体」で、試験のロールには入れられません（管理者権限だけ。DS-01 5.1）")
        if "rand.unblinded_view" in perms and role.get("blinded", True):
            r.err(where, "rand.unblinded_view を持つロールは盲検ロールにできません。blinded: false を書いてください（DB の制約）")
        if not role.get("blinded", True) and "rand.unblinded_view" not in perms:
            r.warn(where, "blinded: false なのに rand.unblinded_view がありません（非盲検の区分だけが付きます）")
        if blinding == "open" and "rand.unblinded_view" in perms and "retired" not in role:
            r.info(where, "非盲検試験（blinding: open）で rand.unblinded_view を持つロールです")
        for left, right, why in sod_hits(perms, sod):
            r.err(where, f"職務分離に反する権限の組 {'・'.join(left)} と {'・'.join(right)} を 1 つのロールに入れています"
                         f"（{why}。DS-01 5.5）")
        if role.get("site_scoped"):
            study_only = sorted(p for p in perms if scopes.get(p) == "study")
            if study_only:
                r.err(where, f"施設単位のロール（site_scoped: true）に範囲が「試験」の権限 {'・'.join(study_only)} があります。"
                             "施設を限った付与では使えません（付与時にエラー。DS-01 5.1）")


def check_spec_access(spec, r):
    """spec の roles の検査（spec_lint から呼ぶ）"""
    scopes, sod = load_access_rules()
    roles, written = effective_roles(spec)
    blinding = spec.get("study", {}).get("blinding")
    if written:
        check_roles(roles, scopes, sod, r, blinding)
        missing = [x["code"] for x in load_standard_roles() if x["code"] not in {y["code"] for y in roles}]
        if missing:
            r.err("roles", f"標準のロール {'・'.join(missing)} がありません。試験の作成時に EDC に入るため、spec に roles を書くなら"
                           "すべて書きます（使わないものは retired。standard_roles.yaml）")
    else:
        r.info("roles", f"roles がないため、標準のロール {len(roles)} 個（standard_roles.yaml）をそのまま使います")
    n_active = sum(1 for x in roles if "retired" not in x)
    r.info("roles", f"ロール {n_active} 個（使用終了 {len(roles) - n_active} 個）")
