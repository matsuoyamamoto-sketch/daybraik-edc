"""監査証跡の外部保管を、DB を使わずに検証する（DS-01 7.7 の独立した検証ツール。製品版 1.1。2026-12-18、段階 16 の 16-4。
1.1 は 2026-12-22、OI-B28）。

    python audit_verify.py <フォルダ（audit/<試験 OID> か audit/_global）> [--report <結果の JSON>]

Python の標準ライブラリだけで動く。フォルダの下の <YYYY>/<MM>/<DD>_<開始 seq>-<終了 seq>.jsonl.gz と、同じ名前の .manifest.json
（{study_oid, study_id, from_seq, to_seq, prev_hash, last_hash, rows, object_sha256, exported_at, request_id}）を開始の連番の順に読み、

  1. オブジェクト（.jsonl.gz のバイト列）の SHA-256 が manifest の object_sha256 と一致する
  2. 1 行 = <hash の 16 進> TAB <canonical 文字列>。hash(n) = SHA-256(hash(n-1) ‖ UTF-8(canonical(n)))。最初の行の hash(n-1) は manifest の
     prev_hash。行の文字列をそのまま使い、JSON を並べ替えない（DS-01 7.5。試作 ddl/tests/verify_export.py と同じ計算）
  3. 連番（canonical の seq）が from_seq から 1 ずつ増えて to_seq で終わり、行数が rows、最後の hash が last_hash と一致する
  4. 前のオブジェクトから続く（開始の連番が前の終了の次で、prev_hash が前の last_hash）。続かないところは「切れ目」として結果に残す
     （DB から削除した試験の、アーカイブと追補に入った範囲。DS-13 9 章。アーカイブの検証ツールで確かめる）
  5. 一覧にないファイル（manifest のない .jsonl.gz・オブジェクトのない manifest）がない
  6. DB を前の時刻に戻したことで外れたオブジェクト（_restore/<時刻>.json に登録したもの。DS-01 7.7）は、本線（1〜4）から分けて、1〜3 と同じ
     ことと、登録の SHA-256・ほかのオブジェクトから続くこと・分かれた連番の行がほかのオブジェクトと同じことを確かめ、branches に残す。
     登録は人が書いたものなので、登録の内容（理由と二人の名前）を、復元の記録と合わせて人が確かめる

結果 {tool, tool_version, objects_checked, rows_checked, first_seq, last_seq, last_hash, gaps, branches, problems}（件数と範囲は本線だけ）。
問題がなければ終了コード 0。
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import sys
from pathlib import Path

TOOL = "audit_verify.py"
VERSION = "1.1"
REQUIRED = {"v", "study_id", "seq", "occurred_at", "tz", "actor_id", "actor_login", "channel", "origin", "action", "request_id"}


def verify_lines(lines: list[str], prev_hex: str, from_seq: int) -> tuple[str | None, str, int]:
    """=> (問題, 最後の hash, 最後の連番)"""
    prev = bytes.fromhex(prev_hex)
    expect = from_seq
    for no, line in enumerate(lines, 1):
        parts = line.split("\t", 1)
        if len(parts) != 2:
            return f"{no} 行目: 形式が不正（TAB がない）", prev.hex(), expect - 1
        hash_hex, canonical = parts
        if hashlib.sha256(prev + canonical.encode("utf-8")).hexdigest() != hash_hex:
            return f"{no} 行目: ハッシュが一致しない", prev.hex(), expect - 1
        rec = json.loads(canonical)
        missing = REQUIRED - rec.keys()
        if missing:
            return f"{no} 行目: 必須のキーがない（{sorted(missing)}）", prev.hex(), expect - 1
        if rec["seq"] != expect:
            return f"{no} 行目: 連番が続かない（期待 {expect}、実際 {rec['seq']}）", prev.hex(), expect - 1
        expect += 1
        prev = bytes.fromhex(hash_hex)
    return None, prev.hex(), expect - 1


def read_object(base: Path, path: Path, m: dict, problems: list[str]) -> tuple[str, list[str] | None]:
    """=> (オブジェクトの名前, 行)。中身が manifest と合わなければ problems に足し、行は None"""
    obj = path.with_name(path.name[: -len(".manifest.json")] + ".jsonl.gz")
    name = obj.relative_to(base).as_posix()
    if not obj.is_file():
        problems.append(f"{name}: オブジェクトがない")
        return name, None
    data = obj.read_bytes()
    if hashlib.sha256(data).hexdigest() != m["object_sha256"]:
        problems.append(f"{name}: SHA-256 が manifest と違う")
        return name, None
    lines = [ln for ln in gzip.decompress(data).decode("utf-8").split("\n") if ln != ""]
    err, h, seq = verify_lines(lines, m["prev_hash"], m["from_seq"])
    if err:
        problems.append(f"{name}: {err}")
        return name, None
    if len(lines) != m["rows"] or seq != m["to_seq"] or h != m["last_hash"]:
        problems.append(f"{name}: 行数・最後の連番・最後の hash が manifest と違う")
        return name, None
    return name, lines


def read_branches(base: Path, problems: list[str]) -> tuple[list[tuple[str, dict]], dict[str, str]]:
    """=> (登録の一覧（登録の順）, 今も外れているオブジェクト {名前: SHA-256})"""
    regs: list[tuple[str, dict]] = []
    lost: dict[str, str] = {}
    for path in sorted((base / "_restore").glob("*.json")):
        name = path.relative_to(base).as_posix()
        try:
            r = json.loads(path.read_text(encoding="utf-8"))
            for o in r["objects"]:
                lost[o["object"]] = o["object_sha256"]
            for o in r["reinstated"]:
                lost.pop(o, None)
            regs.append((name, {k: r[k] for k in ("branch_seq", "branch_hash", "objects", "reason", "performed_by", "confirmed_by", "registered_at")}))
        except (OSError, ValueError, KeyError, TypeError) as e:
            problems.append(f"{name}: 外れたオブジェクトの登録を読めない（{e!r}）")
    return regs, lost


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # -I では PYTHONIOENCODING が効かないため、記録のログが読めるよう UTF-8 に固定
    ap = argparse.ArgumentParser()
    ap.add_argument("folder")
    ap.add_argument("--report")
    a = ap.parse_args(argv)
    base = Path(a.folder)
    problems: list[str] = []
    gaps: list[dict] = []
    manifests = []
    for path in sorted(base.rglob("*.manifest.json")):
        try:
            manifests.append((path, json.loads(path.read_text(encoding="utf-8"))))
        except (OSError, ValueError) as e:
            problems.append(f"{path.relative_to(base)}: manifest を読めない（{e}）")
    manifests.sort(key=lambda m: m[1].get("from_seq", 0))
    regs, lost = read_branches(base, problems)
    listed = {p.relative_to(base).as_posix() for p, _ in manifests} | {p.relative_to(base).as_posix() for p in (base / "_restore").glob("*.json")}
    wanted = {r["branch_seq"] for _, r in regs}
    at: dict[int, dict[str, str]] = {s: {} for s in wanted if s}  # 分かれた連番 → {オブジェクトの名前: その行の hash}
    ends = {(0, "0" * 64)}  # オブジェクトの始まりと終わり（連番, hash）。外れたものがどこから続くかを見る

    def note(name: str, m: dict, lines: list[str]) -> None:
        ends.add((m["to_seq"], m["last_hash"]))
        for s in at:
            if m["from_seq"] <= s <= m["to_seq"]:
                at[s][name] = lines[s - m["from_seq"]].split("\t", 1)[0]
            elif s == m["from_seq"] - 1:
                at[s][name] = m["prev_hash"]

    objects = rows = 0
    first_seq = last_seq = None
    last_hash = None
    branched = []
    for path, m in manifests:
        name, lines = read_object(base, path, m, problems)
        listed.add(name)
        if name in lost:
            branched.append((name, m, lines))
            continue
        if lines is None:
            continue
        seq, h = m["to_seq"], m["last_hash"]
        if last_seq is not None and (m["from_seq"] != last_seq + 1 or m["prev_hash"] != last_hash):
            if m["from_seq"] <= last_seq:
                problems.append(f"{name}: 前のオブジェクトと連番が重なる（前の終了 {last_seq}）")
                continue
            gaps.append({"after_seq": last_seq, "from_seq": m["from_seq"], "prev_hash": m["prev_hash"]})
        objects += 1
        rows += len(lines)
        first_seq = m["from_seq"] if first_seq is None else first_seq
        last_seq, last_hash = seq, h
        ends.add((m["from_seq"] - 1, m["prev_hash"]))
        note(name, m, lines)
        print(f"OK  {name}: {len(lines)} 行（連番 {m['from_seq']}〜{seq}）")

    for name, m, lines in branched:
        if lines is None:
            continue
        if m["object_sha256"] != lost[name]:
            problems.append(f"{name}: SHA-256 が外れたオブジェクトの登録と違う")
        elif (m["from_seq"] - 1, m["prev_hash"]) not in ends:
            problems.append(f"{name}: 外れたオブジェクトが、ほかのオブジェクトから続かない（連番 {m['from_seq'] - 1}）")
        else:
            print(f"外れ {name}: {len(lines)} 行（連番 {m['from_seq']}〜{m['to_seq']}）")
        note(name, m, lines)
    for name in sorted(set(lost) - {n for n, _, _ in branched}):
        problems.append(f"{name}: 登録にある外れたオブジェクトがない")
    branches = []
    for file, r in regs:
        own = {o["object"] for o in r["objects"]}
        others = {h for n, h in at.get(r["branch_seq"], {}).items() if n not in own}
        if others and r["branch_hash"] not in others:
            problems.append(f"{file}: 分かれた時点（連番 {r['branch_seq']}）の行が、ほかのオブジェクトと違う")
        branches.append({"file": file, "branch_seq": r["branch_seq"], "objects": sorted(own & set(lost)), "reason": r["reason"],
                         "performed_by": r["performed_by"], "confirmed_by": r["confirmed_by"], "registered_at": r["registered_at"]})
        print(f"登録 {file}: 連番 {r['branch_seq']} で分かれた {len(own)} 個（{r['performed_by']}・{r['confirmed_by']}「{r['reason']}」）")

    extra = sorted(p.relative_to(base).as_posix() for p in base.rglob("*") if p.is_file())
    extra = [x for x in extra if x not in listed]
    if extra:
        problems.append(f"一覧にないファイルがある: {', '.join(extra[:5])}")

    report = {"tool": TOOL, "tool_version": VERSION, "objects_checked": objects, "rows_checked": rows, "first_seq": first_seq,
              "last_seq": last_seq, "last_hash": last_hash, "gaps": gaps, "branches": branches, "problems": problems}
    if a.report:
        Path(a.report).write_text(json.dumps(report, ensure_ascii=True), encoding="utf-8")
    for p in problems:
        print(f"NG  {p}")
    print(f"{'合格' if not problems else '問題あり'}: オブジェクト {objects} 個・{rows} 行・切れ目 {len(gaps)} か所" + (f"・復元で外れた {len(lost)} 個" if lost else ""))
    return 0 if not problems else 1


if __name__ == "__main__":
    sys.exit(main())
