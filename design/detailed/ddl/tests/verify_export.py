"""監査証跡の外部保管ファイルを、DB を使わずに検証する（DS-01 7.5、7.7 の独立した検証ツールの試作）。

    python verify_export.py <ファイル> [--prev-hash <64 桁の 16 進>] [--expect-rows N]

ファイルの 1 行 = <hash の 16 進> TAB <canonical 文字列>（PostgreSQL の jsonb の文字列表現）
  hash(n) = SHA-256( hash(n-1) ‖ UTF-8(canonical(n)) )、最初の行の hash(n-1) は --prev-hash（省略時は 32 バイトの 0）

確かめること:
  1. 各行のハッシュを再計算して一致する（行の文字列をそのまま使い、JSON を並べ替えない）
  2. 連番（seq）が 1 ずつ増える
  3. canonical が JSON として読め、必須のキーがある
本番では tools/audit_verify.py として、manifest（prev_hash・last_hash・object_sha256）の照合も加える。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys

REQUIRED = {"v", "study_id", "seq", "occurred_at", "tz", "actor_id", "actor_login", "channel", "origin",
            "action", "request_id"}


def verify(lines: list[str], prev_hex: str) -> tuple[bool, int, str]:
    prev = bytes.fromhex(prev_hex)
    expect_seq = None
    for no, line in enumerate(lines, 1):
        try:
            hash_hex, canonical = line.split("\t", 1)
        except ValueError:
            return False, no, "行の形式が不正（TAB がない）"
        calc = hashlib.sha256(prev + canonical.encode("utf-8")).hexdigest()
        if calc != hash_hex:
            return False, no, f"ハッシュが一致しない（記録 {hash_hex[:12]}…、再計算 {calc[:12]}…）"
        rec = json.loads(canonical)
        missing = REQUIRED - rec.keys()
        if missing:
            return False, no, f"必須のキーがない: {sorted(missing)}"
        if expect_seq is not None and rec["seq"] != expect_seq:
            return False, no, f"連番が飛んでいる（期待 {expect_seq}、実際 {rec['seq']}）"
        expect_seq = rec["seq"] + 1
        prev = bytes.fromhex(hash_hex)
    return True, len(lines), prev.hex()


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # -I では PYTHONIOENCODING が効かないため、記録のログが読めるよう UTF-8 に固定
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--prev-hash", default="00" * 32)
    ap.add_argument("--expect-rows", type=int)
    a = ap.parse_args(argv)
    with open(a.file, encoding="utf-8", newline="") as f:
        lines = [ln.rstrip("\r\n") for ln in f if ln.strip()]
    ok, n, info = verify(lines, a.prev_hash)
    if not ok:
        print(f"NG  {n} 行目: {info}")
        return 1
    if a.expect_rows is not None and n != a.expect_rows:
        print(f"NG  行数が違う（期待 {a.expect_rows}、実際 {n}）")
        return 1
    print(f"OK  外部保管の形式で {n} 行の連鎖を DB なしで検証できた（最後の hash {info[:16]}…）")
    # 改ざんを 1 文字入れると検出できること
    if lines:
        h, c = lines[-1].split("\t", 1)
        tampered = lines[:-1] + [h + "\t" + c.replace('"v": 1', '"v": 2', 1)]
        ok2, n2, _ = verify(tampered, a.prev_hash)
        if ok2:
            print("NG  書き換えた行を検出できなかった")
            return 1
        print(f"OK  1 文字の書き換えを {n2} 行目で検出できた")
    return 0


if __name__ == "__main__":
    sys.exit(main())
