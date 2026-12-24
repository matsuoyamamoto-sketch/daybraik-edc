"""割付のリプレイ検証（DS-09 10 章）の独立した再計算。分数で厳密に計算する（DB の実装とは別に書いた）。

    python -I verify_replay.py <再計算用の記録（JSON Lines）> [--expect-allocations N]

ファイルの 1 行 = 1 レコード（DDL のテストが unblinded.rand_replay・rand_replay_designs・rand_replay_lists から出力する）:
  {"type": "design", "study_id", "rand_id", "design_digest", "design"}              … spec の割付の設計
  {"type": "list", "study_id", "rand_id", "list_id", "retired", "stratum", "seq", "arm", "rand_no"}  … 割付表の行
  {"type": "allocation", "study_id", "rand_id", "seq", "allocation_no", "design_digest", "method", "stratum", "levels",
   "u", "v", "block_no", "block_size", "block_pos", "list_id", "list_seq", "arm", "counts", "imbalance", "best"}
rand_id は割付の id（群ごとの割付。DS-09 決定 22）。ない記録は R1（割付が 1 つの試験）として読む。

記録した u・v・水準と spec の設計だけから、DS-09 5 章の規則で割付を順に求め、記録と比べる:
  群・層・ブロック（番号・サイズ・位置）・割付前の割付数・不均衡スコア（小数第 10 位）・最小の群・使った割付表の行。
記録の counts・imbalance・best は比べるだけで、計算には使わない。数に入れるのは同じ試験・同じ割付・同じ設計の割付。
割付表も同じ割付の表だけを使う（試験・割付ごとに別に再計算する）。
R の実装（r-verify）は同じ形式・同じ規則で作り、OQ（DS-14）で同じ記録を通す。
"""
from __future__ import annotations

import argparse
import copy
import json
import sys
from collections import defaultdict
from decimal import Decimal
from fractions import Fraction
from math import floor

TWO48 = 2 ** 48


def pick(u: int, lo: Fraction, span: Fraction, weights: list[Fraction]) -> int:
    """(u − lo) × W < 累積ᵢ × span を満たす最初の i（0 から）。"""
    w = sum(weights)
    c = Fraction(0)
    for i, x in enumerate(weights):
        c += x
        if (u - lo) * w < c * span:
            return i
    raise ValueError("乱数が区間の外です")


def fmt10(g: Fraction) -> str:
    """小数第 10 位で四捨五入した文字列（g ≥ 0）。"""
    n = floor(g * 10 ** 10 + Fraction(1, 2))
    return f"{n // 10 ** 10}.{n % 10 ** 10:010d}"


def imbalance(kind: str, x: list[Fraction]) -> Fraction:
    """定義どおりの因子ごとの不均衡（DS-09 5.4）。"""
    if kind == "range":
        return max(x) - min(x)
    if kind == "variance":
        m = sum(x) / len(x)
        return sum((a - m) ** 2 for a in x) / (len(x) - 1)
    if kind == "marginal_sum":
        return sum(abs(x[a] - x[b]) for a in range(len(x)) for b in range(a + 1, len(x)))
    raise ValueError(f"不均衡の指標 {kind} は知りません")


def stratum_of(design: dict, levels: list[str]) -> str:
    factors = design.get("factors") or []
    if not factors or design["method"] == "permuted_block":
        return "*"
    return "|".join(f"{f['item']}={lv}" for f, lv in zip(factors, levels))


def replay_study(allocs: list[dict], designs: dict, entries: list[dict]) -> list[str]:
    """1 つの試験の 1 つの割付の割付を順に再計算し、違いを返す。"""
    problems: list[str] = []
    hist: dict[str, list[dict]] = defaultdict(list)          # 設計ごとの既存の割付
    used: set[tuple[int, str, int]] = set()                   # 使った割付表の行（list_id, 層, 層の中の順番）
    active = sorted((e for e in entries if not e["retired"]), key=lambda e: (e["list_id"], e["stratum"], e["seq"]))

    for a in sorted(allocs, key=lambda r: r["seq"]):
        rid = a.get("rand_id") or "R1"
        where = f"試験 {a['study_id']}{'' if rid == 'R1' else f' 割付 {rid}'} 割付順 {a['seq']}（{a['allocation_no']}）"
        d = designs.get(a["design_digest"])
        if d is None:
            problems.append(f"{where}: 設計 {a['design_digest'][:12]}… がありません")
            continue
        arms = [x["code"] for x in d["arms"]]
        ratios = [Fraction(x["ratio"]) for x in d["arms"]]
        k = len(arms)
        method = d["method"]
        levels = a["levels"]
        stratum = stratum_of(d, levels)
        h = hist[a["design_digest"]]
        exp: dict = {"method": method, "stratum": stratum}

        if method in ("permuted_block", "stratified_block"):
            same = [x for x in h if x["stratum"] == stratum]
            bno = same[-1]["block_no"] if same else None
            bsize = same[-1]["block_size"] if same else None
            nused = sum(1 for x in same if x["block_no"] == bno) if same else 0
            if not same or nused >= bsize:
                if a["v"] is None:
                    problems.append(f"{where}: 新しいブロックのはずが v がありません")
                    continue
                sizes = d["block_sizes"]
                bsize = sizes[a["v"] * len(sizes) // TWO48]
                bno = (bno or 0) + 1
                nused = 0
            elif a["v"] is not None:
                problems.append(f"{where}: ブロックの途中なのに v があります")
            cnt = [sum(1 for x in same if x["block_no"] == bno and x["arm"] == arm) for arm in arms]
            total = sum(ratios)
            w = [bsize * ratios[j] / total - cnt[j] for j in range(k)]
            idx = pick(a["u"], Fraction(0), Fraction(TWO48), w)
            exp.update(arm=arms[idx], block_no=bno, block_size=bsize, block_pos=nused + 1,
                       counts={arms[j]: cnt[j] for j in range(k)})

        elif method == "minimization":
            mz = d["minimization"]
            p = Fraction(mz["p_best"])
            kind = mz.get("imbalance", "range")
            factors = d["factors"]
            n = [[sum(1 for x in h if x["levels"][i] == levels[i] and x["arm"] == arm) for arm in arms]
                 for i in range(len(factors))]
            g = []
            for q in range(k):                                   # 群 q に割り付けたと仮定
                total_g = Fraction(0)
                for i, f in enumerate(factors):
                    xs = [Fraction(n[i][j] + (1 if j == q else 0)) / ratios[j] for j in range(k)]
                    total_g += Fraction(f.get("weight", 1)) * imbalance(kind, xs)
                g.append(total_g)
            gmin = min(g)
            best = [j for j in range(k) if g[j] == gmin]
            u = a["u"]
            if len(best) == k:
                idx = pick(u, Fraction(0), Fraction(TWO48), ratios)
            elif u < p * TWO48:
                idx = pick(u, Fraction(0), p * TWO48, [ratios[j] if j in best else Fraction(0) for j in range(k)])
            else:
                idx = pick(u, p * TWO48, (1 - p) * TWO48, [Fraction(0) if j in best else ratios[j] for j in range(k)])
            exp.update(arm=arms[idx], counts=[{arms[j]: n[i][j] for j in range(k)} for i in range(len(factors))],
                       imbalance={arms[j]: fmt10(g[j]) for j in range(k)}, best=[arms[j] for j in best])

        elif method == "list":
            nxt = next((e for e in active if e["stratum"] == stratum and (e["list_id"], e["stratum"], e["seq"]) not in used), None)
            if nxt is None:
                problems.append(f"{where}: 層 {stratum} の割付表の行が尽きているはずです")
                continue
            used.add((nxt["list_id"], nxt["stratum"], nxt["seq"]))
            same = [x for x in h if x["stratum"] == stratum]
            exp.update(arm=nxt["arm"], list_id=nxt["list_id"], list_seq=nxt["seq"],
                       counts={arm: sum(1 for x in same if x["arm"] == arm) for arm in arms})
            if nxt.get("rand_no") and a["allocation_no"] != nxt["rand_no"]:
                problems.append(f"{where}: 割付番号が割付表（{nxt['rand_no']}）と違います")
            if a["u"] is not None:
                problems.append(f"{where}: 割付表方式なのに u があります")
        else:
            problems.append(f"{where}: 方式 {method} は知りません")
            continue

        for key, want in exp.items():
            if a.get(key) != want:
                problems.append(f"{where}: {key} が違います（記録 {a.get(key)!r}、再計算 {want!r}）")
        # 次の割付の計算には、記録の群ではなく再計算した群を使う
        hist[a["design_digest"]].append({"stratum": stratum, "levels": levels, "arm": exp["arm"],
                                         "block_no": exp.get("block_no"), "block_size": exp.get("block_size")})
    return problems


def verify(records: list[dict]) -> tuple[int, list[str]]:
    # 試験・割付（rand_id）ごとに分けて再計算する
    designs: dict[tuple, dict] = defaultdict(dict)
    entries: dict[tuple, list] = defaultdict(list)
    allocs: dict[tuple, list] = defaultdict(list)
    for r in records:
        t = r.get("type")
        k = (r["study_id"], r.get("rand_id") or "R1")
        if t == "design":
            designs[k][r["design_digest"]] = r["design"]
        elif t == "list":
            entries[k].append(r)
        elif t == "allocation":
            allocs[k].append(r)
        else:
            raise ValueError(f"知らないレコードの種類: {t}")
    problems: list[str] = []
    for k in sorted(allocs):
        problems += replay_study(allocs[k], designs[k], entries[k])
    return sum(len(v) for v in allocs.values()), problems


def main(argv=None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # -I では PYTHONIOENCODING が効かないため、記録のログが読めるよう UTF-8 に固定
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--expect-allocations", type=int)
    a = ap.parse_args(argv)
    with open(a.file, encoding="utf-8") as f:
        # 小数（p_best・重み）は Decimal で読み、分数に直す（2 進の浮動小数点を通さない）
        records = [json.loads(ln, parse_float=Decimal) for ln in f if ln.strip()]
    n, problems = verify(records)
    if problems:
        for p in problems[:20]:
            print(f"NG  {p}")
        print(f"NG  {len(problems)} 件の違い（割付 {n} 件）")
        return 1
    if a.expect_allocations is not None and n != a.expect_allocations:
        print(f"NG  割付の件数が違う（期待 {a.expect_allocations}、実際 {n}）")
        return 1
    methods = sorted({r["method"] for r in records if r["type"] == "allocation"})
    print(f"OK  割付 {n} 件を記録の u・v・水準と設計から再計算し、すべて一致した（方式: {', '.join(methods)}）")

    # 記録を 1 か所書き換えると検出できること（群・乱数値・不均衡スコア）
    targets = [r for r in records if r["type"] == "allocation"]
    for label, mutate in (
        ("群", lambda r: r.update(arm=next(x for x in ("A", "B", "C") if x != r["arm"]))),
        ("乱数値（u）", lambda r: r.update(u=(r["u"] + TWO48 // 2) % TWO48) if r["u"] is not None else None),
        ("不均衡スコア", lambda r: r.update(imbalance={**r["imbalance"], "A": "9.9999999999"}) if r["imbalance"] else None),
    ):
        detected = False
        applicable = False
        for i, r in enumerate(targets):
            if (label == "乱数値（u）" and r["u"] is None) or (label == "不均衡スコア" and not r["imbalance"]):
                continue
            applicable = True
            tampered = copy.deepcopy(records)
            tr = [x for x in tampered if x["type"] == "allocation"][i]
            mutate(tr)
            if verify(tampered)[1]:
                detected = True
                break
            # 乱数値を変えても同じ群になる割付がある（ブロックの最後の 1 枠など）。次の割付で試す
        if not applicable:
            print(f"--  {label}の書き換え: 対象の割付がない（その値を記録する方式の割付がない）")
            continue
        if not detected:
            print(f"NG  {label}の書き換えを検出できなかった")
            return 1
        print(f"OK  {label}の書き換えを検出できた")
    return 0


if __name__ == "__main__":
    sys.exit(main())
