"""スペックファイルの読み込みと共通ユーティリティ"""
from __future__ import annotations

import yaml


class _SpecLoader(yaml.SafeLoader):
    """日付・時刻を文字列のまま読む（2026-11-01 を date 型にしない）"""


_SpecLoader.yaml_implicit_resolvers = {
    k: [(tag, rx) for tag, rx in v if tag != "tag:yaml.org,2002:timestamp"]
    for k, v in yaml.SafeLoader.yaml_implicit_resolvers.items()
}


def load_spec(path: str) -> dict:
    with open(path, encoding="utf-8") as f:
        return yaml.load(f, Loader=_SpecLoader)


def text(v, lang: str = "ja") -> str:
    """LocalizedText を指定言語の文字列にする（無ければ ja）"""
    if v is None:
        return ""
    if isinstance(v, str):
        return v
    return v.get(lang) or v.get("ja") or ""


def event_form_refs(e: dict) -> list:
    """イベントの forms[] を (フォーム OID, この Visit での使用終了 or None) の組の一覧にする。
    要素はフォーム OID の文字列か、この Visit だけで使用終了にしたフォーム {form, retired}（DS-03 6.2）"""
    return [(x["form"], x.get("retired")) if isinstance(x, dict) else (x, None) for x in e.get("forms", [])]


def event_form_oids(e: dict) -> list:
    """イベントで使う（使った）フォームの OID の一覧。Visit ごとの使用終了も含む"""
    return [oid for oid, _ in event_form_refs(e)]


def item_retired(ix, ref: str) -> bool:
    """項目（FORM.ITEM）が使用終了か。フォームが使用終了なら、その項目もすべて使用終了とみなす"""
    f, _, it = ix["items"][ref]
    return bool(it.get("retired") or f.get("retired"))


def retired_note(ret: dict | None, lang: str = "ja", reason: bool = True) -> str:
    """使用終了の注記（例: 使用終了（プロトコル v2.0 以降 / 後継: AEOUT2 / 理由））"""
    if not ret:
        return ""
    ja_ = lang == "ja"
    parts = []
    if ret.get("protocol_version"):
        v = ret["protocol_version"]
        parts.append(f"プロトコル v{v} 以降" if ja_ else f"from protocol v{v}")
    if "replaced_by" in ret:
        parts.append(f"後継: {ret['replaced_by']}" if ja_ else f"replaced by {ret['replaced_by']}")
    if reason:
        parts.append(text(ret["reason"], lang))
    head = "使用終了" if ja_ else "Retired"
    if not parts:
        return head
    return f"{head}（{' / '.join(parts)}）" if ja_ else f"{head} ({'; '.join(parts)})"


def index(spec: dict):
    """OID で引ける辞書群を返す"""
    forms = {f["oid"]: f for f in spec.get("forms", [])}
    items = {}
    for f in spec.get("forms", []):
        for g in f["item_groups"]:
            for it in g["items"]:
                items[f"{f['oid']}.{it['oid']}"] = (f, g, it)
    return {
        "forms": forms,
        "items": items,
        "events": {e["oid"]: e for e in spec.get("events", [])},
        "codelists": {c["oid"]: c for c in spec.get("codelists", [])},
    }
