"""試験のアーカイブを、DB を使わずに検証する（DS-13 7.4 の独立した検証ツール。アーカイブの tools/verify_archive.py）。
製品版（1.1。web/lib/archive/verify_archive.py。2026-12-18 の 1.0 を、2026-12-23 に、ファイルを少しずつ読む形にした。大きな試験でもメモリを使わない）。試作（design/detailed/ddl/tests/verify_archive.py 0.4）と
検査の中身は同じで、行の区切りは LF だけ（製品のワーカーは LF で書く。行末の CR を除かない）。Python の標準ライブラリだけで動く。

    python verify_archive.py <アーカイブのフォルダ> [--report <結果の JSON の出力先>] [--manifest-sha256 <64 桁の 16 進>]
                             [--addendum-sha256 <64 桁の 16 進>]

確かめること:
  1. manifest.json の files の各ファイルがあり、バイト数・SHA-256（保存したバイト列そのまま）・行数（.jsonl・.tsv）が一致する。
     一覧にないファイルがフォルダにない（正確かつ完全なコピー。URS-REC-006）
  2. 表ごとの要約値（DS-13 7.3）をファイルから計算し直し、manifest と一致する
       要約値 = 10,000 行ずつの塊（各行 + LF を UTF-8 でつないだもの）の SHA-256 を順につないだバイト列の SHA-256。
                行がなければ空のバイト列の SHA-256
  3. 監査証跡の連鎖（audit/audit_chain.tsv。1 行 = hash の 16 進 TAB canonical）を 32 バイトの 0 から計算し直し、
     連番が 1 から抜けなく続き、件数が区切り（audit_through_seq）と、最後の hash が manifest と一致する
  4. 非盲検の部分（db_unblinded/manifest.json）があれば、1・2 を同じように
  5. 追補（addendum/manifest.json。DB から削除するときに書く）があれば、1・2 と、連鎖がアーカイブの最後の hash から続き、
     連番が区切りの次から続き、最後の連番・hash が追補の manifest と一致する
  6. 利用者の一覧（users。アーカイブは db/users.jsonl、追補は addendum/users.jsonl）が、同じ部分の監査証跡・アクセスログの
     操作者と付与の対象者をすべて含む（ログイン ID と氏名をアーカイブだけで結び付けられる。DS-13 決定 22）
  7. 1 文字の書き換えを検出できる（自己検査）
--manifest-sha256 を与えると、manifest.json のバイト列の SHA-256 を DB の記録と照合する。
--addendum-sha256 を与えると、addendum/manifest.json のバイト列の SHA-256 を、DB に渡す追補の記録と照合する（追補がなければ問題）。
結果には、確かめた manifest.json と addendum/manifest.json の SHA-256（なければ null）を入れる。DB は、結果がどのアーカイブ・
追補のものかをこの値で照合する（DS-13 7.4、9.5。決定 24）。
行の区切りは LF（CR は行の一部として扱う。DB の行の文字列は CR を含まないため、CRLF に変わったファイルは要約値で見つかる）。
結果は --report に JSON（DS-13 7.4 の検証の結果の形）で書く。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from collections.abc import Iterable, Iterator
from pathlib import Path

TOOL = "verify_archive.py"
VERSION = "1.1"
CHUNK = 10000
BLOCK = 1024 * 1024
ZERO = "00" * 32


def read_lines(path: Path) -> Iterator[bytes]:
    """行（LF を除く）を 1 行ずつ。ファイルを丸ごとメモリに置かない"""
    with path.open("rb") as f:  # バイト列で開くと、行の区切りは LF だけ
        for line in f:
            yield line[:-1] if line.endswith(b"\n") else line


def file_facts(path: Path) -> tuple[int, str, int]:
    """(バイト数, SHA-256, 行数)"""
    h = hashlib.sha256()
    size = rows = 0
    last = b"\n"
    with path.open("rb") as f:
        while block := f.read(BLOCK):
            h.update(block)
            size += len(block)
            rows += block.count(b"\n")
            last = block[-1:]
    return size, h.hexdigest(), rows + (last != b"\n")


def digest(lines: Iterable[bytes]) -> dict:
    parts = hashlib.sha256()
    chunk = hashlib.sha256()
    rows = 0
    for line in lines:
        chunk.update(line + b"\n")
        rows += 1
        if rows % CHUNK == 0:
            parts.update(chunk.digest())
            chunk = hashlib.sha256()
    if rows % CHUNK:
        parts.update(chunk.digest())
    return {"rows": rows, "sha256": parts.hexdigest()}


def tampered(lines: Iterator[bytes]) -> Iterator[bytes]:
    """最初の行の最後の 1 文字を変えた行（自己検査）"""
    for no, line in enumerate(lines):
        yield line if no else line[:-1] + (b"y" if line.endswith(b"x") else b"x")


def verify_chain(lines: Iterable[bytes], prev_hex: str, first_seq: int) -> tuple[str | None, str, int]:
    """連鎖を計算し直す。(問題, 最後の hash, 最後の連番) を返す"""
    prev = bytes.fromhex(prev_hex)
    expect = first_seq
    for no, line in enumerate(lines, 1):
        recorded, tab, canonical = line.partition(b"\t")
        if not tab:
            return f"{no} 行目の形式が不正（TAB がない）", prev.hex(), expect - 1
        hash_hex = recorded.decode("utf-8", "replace")
        calc = hashlib.sha256(prev + canonical).hexdigest()
        if calc != hash_hex:
            return f"{no} 行目のハッシュが一致しない（記録 {hash_hex[:12]}…、再計算 {calc[:12]}…）", prev.hex(), expect - 1
        seq = json.loads(canonical).get("seq")
        if seq != expect:
            return f"{no} 行目の連番が飛んでいる（期待 {expect}、実際 {seq}）", prev.hex(), expect - 1
        expect += 1
        prev = bytes.fromhex(hash_hex)
    return None, prev.hex(), expect - 1


class Checker:
    def __init__(self, base: Path):
        self.base = base
        self.problems: list[str] = []
        self.files_checked = 0
        self.tables_checked = 0
        self.listed: set[str] = set()

    def problem(self, text: str) -> None:
        self.problems.append(text)
        print(f"NG  {text}")

    def files(self, entries: list[dict], label: str) -> None:
        for e in entries:
            name = e["name"]
            self.listed.add(name)
            path = self.base / name
            if not path.is_file():
                self.problem(f"{label}: ファイル {name} がない")
                continue
            size, sha, rows = file_facts(path)
            if size != e["bytes"] or sha != e["sha256"]:
                self.problem(f"{label}: ファイル {name} のバイト数・SHA-256 が一覧と違う")
                continue
            if name.endswith((".jsonl", ".tsv")) and rows != e["rows"]:
                self.problem(f"{label}: ファイル {name} の行数が一覧と違う")
                continue
            self.files_checked += 1

    def tables(self, tables: dict, label: str) -> None:
        for t, d in sorted(tables.items()):
            path = self.base / d["file"]
            if not path.is_file():
                self.problem(f"{label}: 表 {t} のファイル {d['file']} がない")
                continue
            got = digest(read_lines(path))
            if got != {"rows": d["rows"], "sha256": d["sha256"]}:
                self.problem(f"{label}: 表 {t} の要約値が一致しない（manifest {d['rows']} 行、ファイル {got['rows']} 行）")
                continue
            self.tables_checked += 1

    def users(self, tables: dict, label: str) -> None:
        """利用者の一覧が、監査証跡・アクセスログの操作者と付与の対象者をすべて含む"""
        if "users" not in tables:
            self.problem(f"{label}: 利用者の一覧（users）がない")
            return
        path = self.base / tables["users"]["file"]
        if not path.is_file():
            return
        ids = {json.loads(ln)["id"] for ln in read_lines(path)}
        need: set = set()
        for t, key in (("audit_events", "actor_id"), ("access_logs", "actor_id"), ("role_assignments", "user_id")):
            if t in tables and (self.base / tables[t]["file"]).is_file():
                for ln in read_lines(self.base / tables[t]["file"]):
                    v = json.loads(ln).get(key)
                    if v is not None:
                        need.add(v)
        missing = sorted(need - ids)
        if missing:
            self.problem(f"{label}: 利用者の一覧にない操作者・付与の対象者がいる（ID {', '.join(map(str, missing[:5]))}）")
        else:
            print(f"OK  {label}: 監査証跡・アクセスログの操作者と付与の対象者 {len(need)} 人がすべて利用者の一覧（{len(ids)} 人）にある")

    def load(self, rel: str) -> dict | None:
        path = self.base / rel
        if not path.is_file():
            return None
        self.listed.add(rel)
        self.files_checked += 1
        return json.loads(path.read_bytes().decode("utf-8"))


def file_sha256(p: Path):
    """ファイルのバイト列の SHA-256（なければ None）"""
    return hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else None


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # -I では PYTHONIOENCODING が効かないため、記録のログが読めるよう UTF-8 に固定
    ap = argparse.ArgumentParser()
    ap.add_argument("folder")
    ap.add_argument("--report")
    ap.add_argument("--manifest-sha256")
    ap.add_argument("--addendum-sha256")
    a = ap.parse_args(argv)
    base = Path(a.folder)
    c = Checker(base)
    chain_ok = False

    m = c.load("manifest.json")
    if m is None:
        c.problem("manifest.json がない")
    else:
        if a.manifest_sha256 and hashlib.sha256((base / "manifest.json").read_bytes()).hexdigest() != a.manifest_sha256:
            c.problem("manifest.json の SHA-256 が DB の記録と違う")
        c.files(m["files"], "アーカイブ")
        c.tables(m["tables"], "アーカイブ")
        c.users(m["tables"], "アーカイブ")
        ch = m["audit_chain"]
        chain = lambda e: read_lines(base / e["file"]) if (base / e["file"]).is_file() else iter(())  # noqa: E731
        if digest(chain(ch)) != {"rows": ch["rows"], "sha256": ch["sha256"]}:
            c.problem("監査証跡の連鎖のファイルの要約値が一致しない")
        err, last_hash, last_seq = verify_chain(chain(ch), ZERO, 1)
        if err:
            c.problem(f"監査証跡の連鎖: {err}")
        elif last_seq != m["markers"]["audit_through_seq"] or last_hash != ch["last_hash"]:
            c.problem(f"監査証跡の連鎖の末尾（{last_seq}）が区切り（{m['markers']['audit_through_seq']}）・最後の hash と合わない")
        else:
            chain_ok = True
            c.tables_checked += 1
            print(f"OK  監査証跡の連鎖 {last_seq} 件を 0 から計算し直して一致（最後の hash {last_hash[:16]}…）")

        u = c.load("db_unblinded/manifest.json")
        if u is not None:
            c.files(u["files"], "非盲検の部分")
            c.tables(u["tables"], "非盲検の部分")

        ad = c.load("addendum/manifest.json")
        if ad is not None and chain_ok:
            c.files(ad["files"], "追補")
            c.tables(ad["tables"], "追補")
            c.users(ad["tables"], "追補")
            ach = ad["audit_chain"]
            adigest = digest(chain(ach))
            if adigest != {"rows": ach["rows"], "sha256": ach["sha256"]}:
                c.problem("追補の連鎖のファイルの要約値が一致しない")
            err, a_hash, a_seq = verify_chain(chain(ach), last_hash, last_seq + 1)
            if err:
                chain_ok = False
                c.problem(f"追補の連鎖（アーカイブの最後の hash から）: {err}")
            elif a_seq != ach["last_seq"] or a_hash != ach["last_hash"]:
                chain_ok = False
                c.problem(f"追補の連鎖の末尾（{a_seq}）が追補の manifest（{ach['last_seq']}）と合わない")
            else:
                c.tables_checked += 1
                print(f"OK  追補の連鎖 {adigest['rows']} 件がアーカイブの最後の hash から続き、DB に残る連鎖の起点（seq {a_seq}）まで一致")

    man_sha = file_sha256(base / "manifest.json")
    ad_sha = file_sha256(base / "addendum" / "manifest.json")
    if a.addendum_sha256:
        if ad_sha is None:
            c.problem("追補（addendum/manifest.json）がない")
        elif ad_sha != a.addendum_sha256:
            c.problem("addendum/manifest.json の SHA-256 が DB に渡す追補の記録と違う")

    extra = sorted(str(p.relative_to(base)).replace("\\", "/") for p in base.rglob("*") if p.is_file())
    extra = [x for x in extra if x not in c.listed]
    if extra:
        c.problem(f"一覧にないファイルがある: {', '.join(extra[:5])}")

    # 自己検査: 1 文字の書き換えを検出できること
    if m is not None:
        for t, d in sorted(m["tables"].items()):
            if d["rows"] > 0:
                if digest(tampered(read_lines(base / d["file"])))["sha256"] == d["sha256"]:
                    c.problem(f"自己検査: 表 {t} の 1 文字の書き換えを検出できなかった")
                else:
                    print(f"OK  自己検査: 表 {t} の 1 文字の書き換えを要約値で検出できた")
                break

    report = {"tool": TOOL, "tool_version": VERSION, "files_checked": c.files_checked, "tables_checked": c.tables_checked,
              "chain_ok": chain_ok, "problems": c.problems, "manifest_sha256": man_sha, "addendum_manifest_sha256": ad_sha}
    if a.report:
        Path(a.report).write_text(json.dumps(report, ensure_ascii=True), encoding="utf-8")
    if c.problems:
        print(f"NG  問題 {len(c.problems)} 件")
        return 1
    print(f"OK  アーカイブを DB なしで検証できた（ファイル {c.files_checked}、表と連鎖 {c.tables_checked}）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
