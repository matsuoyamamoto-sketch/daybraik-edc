"""医療機関の辞書の CSV を作るツール（tools/institutions/make_institutions.py。DS-04 21 章）のテスト

  python tools/institutions/tests/test_make_institutions.py

架空の一覧表（地方厚生局の Excel と同じ形: 印刷用の行・1 つの医療機関が 3 行・現存か休止は種別の列の 2 行目から）と、架空の
医療情報ネットの施設票（CSV の zip）を一時フォルダに作って確かめる。本物のデータ（開設者・管理者の氏名がある）は使わない。
1. 一覧表の読み取り: 医療機関番号の書き方の違い・郵便番号と所在地・病院か診療所・休止は除く・都道府県はシート名とファイル名から
2. ZIP の中は医科だけ（歯科・薬局・医科併設を読まない。都道府県名に shika を含む石川は読む）
3. 英語名の当て方: 都道府県の中で名称が 1 件、名称が 2 件なら所在地も、所在地と名称の片方がもう片方を含む・どこにでもある語を除いて含む。
   当たらない・2 件に当たるものは空
4. そろわないときは止める: 基準日のずれ・都道府県の欠け・同じ医療機関コード・医科でない一覧表
5. CSV の形（列・BOM・CRLF）と、ページのリンクの選び方（局ごと・医療情報ネットの最新）
"""
from __future__ import annotations

import csv
import io
import pathlib
import re
import sys
import tempfile
import zipfile

import openpyxl

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import make_institutions as m  # noqa: E402

fails = 0


def code(pref: int, raw: str) -> str:
    """一覧表の医療機関番号（書き方いろいろ）から 10 桁の医療機関コード（都道府県 2 桁＋医科 1＋7 桁）"""
    return f"{pref:02d}1" + re.sub(r"\D", "", raw)


def check(name: str, cond: bool, detail: str = "") -> None:
    global fails
    print(("OK  " if cond else "NG  ") + name + ("" if cond else f"  {detail}"))
    if not cond:
        fails += 1


def raises(name: str, fn, like: str) -> None:
    try:
        fn()
    except m.BuildError as e:
        check(name, like in str(e), str(e))
        return
    check(name, False, "エラーにならなかった")


# 1 つの医療機関（3 行）: 項番・医療機関番号（書き方いろいろ）・名称・〒と所在地・…・種別（病院・診療所）、次の行に現存・休止
def facility(no: int, code: str, name: str, address: str, kind: str = "病院", status: str = "現存") -> list[list]:
    return [
        [str(no), f"{code}\n", name, address, "000-000-0000", "架空法人", "架空 管理者", "令1. 4. 1", "一般 10", kind],
        ["", "（架空1）", "", "", "常 勤: 1", "", "", "新規", "", status],
        ["", "", "", "", "(医 1)", "", "", "令1. 4. 1", "内", ""],
    ]


def workbook(sheets: dict[str, list[list]], as_of: str = "令和 8年12月 1日現在", kind: str = "医科") -> bytes:
    wb = openpyxl.Workbook()
    wb.remove(wb.active)
    for title, rows in sheets.items():
        ws = wb.create_sheet(title)
        ws.append([None])
        ws.append(["コード内容別医療機関一覧表", f"[{title}]"])
        ws.append([None])
        ws.append([f"[{as_of}　{kind}　現存/休止]", "令和 8年12月 1日作成"])
        for _ in range(6):
            ws.append([None])
        for r in rows:
            ws.append(r)
    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def navii_zip(kind_no: int, kind: str, rows: list[dict], date: str = "20260601") -> tuple[str, bytes]:
    out = io.StringIO()
    w = csv.DictWriter(out, fieldnames=["ID", "正式名称", "正式名称（フリガナ）", "略称", "略称（フリガナ）", "英語表記（ローマ字表記）",
                                        "機関区分", "都道府県コード", "市区町村コード", "所在地"])
    w.writeheader()
    for r in rows:
        w.writerow(r)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(f"0{kind_no}-1_{kind}_facility_info_{date}.csv", "﻿" + out.getvalue())
    return f"0{kind_no}-1_{kind}_facility_info_{date}.csv.zip", buf.getvalue()


def nav(name: str, en: str, pref: int, address: str, kind: str = "1", kana: str = "カクウ") -> dict:
    return {"ID": "x", "正式名称": name, "正式名称（フリガナ）": kana, "略称": "", "略称（フリガナ）": "", "英語表記（ローマ字表記）": en,
            "機関区分": kind, "都道府県コード": str(pref), "市区町村コード": "", "所在地": address}


TOKYO = [
    *facility(1, "13,1001,2", "架空大学病院", "〒100－0001千代田区架空町一丁目１番１号"),
    *facility(2, "13-1002-0", "医療法人架空会　架空クリニック", "〒100-0002 千代田区架空町2-2", kind="診療所"),
    *facility(3, "131,003,8", "架空休止病院", "〒100－0003千代田区架空町3", status="休止"),
    *facility(4, "13・1004・6", "架空同名病院", "〒100－0004千代田区架空町4"),
    *facility(5, "13-1005-3", "架空同名病院", "〒100－0005千代田区架空町5"),
    *facility(6, "13-1006-1", "さくら内科医院", "〒100－0006千代田区架空町6-6", kind="診療所"),
    *facility(7, "13-1007-9", "架空はな眼科", "〒100－0007千代田区架空町7", kind="診療所"),
]


def make_source(root: pathlib.Path, prefectures=None, *, osaka_as_of="令和 8年12月 1日現在", tokyo=None, extra_zip=None) -> None:
    """全国 47 都道府県の一覧表（東京は TOKYO、大阪は ZIP の中、ほかは 1 施設ずつ）と医療情報ネットの施設票"""
    k = root / "kouseikyoku"
    (k / "kantoshinetsu").mkdir(parents=True)
    (k / "tohoku").mkdir()
    (k / "kinki").mkdir()
    (k / "hokkaido").mkdir()
    prefectures = prefectures if prefectures is not None else list(range(1, 48))
    others = {m.PREFECTURES[p - 1]: facility(1, f"{p:02d}-0001-1", f"架空{m.PREFECTURES[p - 1]}病院", "〒000－0001架空市1")
              for p in prefectures if p not in (1, 13, 27)}
    (k / "tohoku" / "shitei-touhoku-ika-r0812.xlsx").write_bytes(workbook({f"{n}県" if n not in ("京都",) else "京都府": rows
                                                                           for n, rows in others.items()}))
    if 1 in prefectures:  # 北海道はシート名・ファイル名に都道府県がない（局の既定）
        (k / "hokkaido" / "000509059.xlsx").write_bytes(workbook({"病院": facility(1, "01,0001,1", "架空北病院", "〒060－0001札幌市架空1")}))
    if 13 in prefectures:
        (k / "kantoshinetsu" / "081_tokyo_ika.xlsx").write_bytes(workbook({"Sheet1": tokyo or TOKYO}))
    if 27 in prefectures:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("2026.12_kikanzentai_osaka_ika.xlsx",  # 東京と同じ名称（都道府県の中で当てる）
                       workbook({"大阪府": facility(1, "27-0001-1", "架空大学病院", "〒530－0001大阪市架空1")}, as_of=osaka_as_of))
            z.writestr("2026.12_kikanzentai_osaka_ikaheisetu.xlsx",  # 歯科を主とする医療機関の医科は読まない
                       workbook({"大阪府": facility(1, "27-0002-9", "架空歯科医院", "〒530－0002大阪市架空2", kind="診療所")}))
            z.writestr("2026.12_kikanzentai_osaka_shika.xlsx", workbook({"大阪府": []}, kind="歯科"))
            z.writestr("yakkyoku_osaka.xlsx", workbook({"大阪府": []}, kind="薬局"))
            for name, data in (extra_zip or {}).items():
                z.writestr(name, data)
        (k / "kinki" / "2026.12_kikanzentai_ika.zip").write_bytes(buf.getvalue())
    navii = root / "navii"
    navii.mkdir()
    hospitals = [
        nav("架空大学病院", "Fictional University Hospital", 13, "東京都千代田区架空町1-1-1", kana="カクウダイガクビョウイン"),
        nav("架空同名病院", "Same Name A", 13, "東京都千代田区架空町4"),
        nav("架空同名病院", "Same Name B", 13, "東京都千代田区架空町5"),
        nav("架空大学病院", "Osaka Namesake", 27, "大阪府大阪市架空9"),  # 大阪の同じ名称（所在地は違う）
    ]
    clinics = [
        nav("架空クリニック", "Fictional Clinic", 13, "東京都千代田区架空町2-2", kind="2"),               # 所在地と名称の片方を含む
        nav("医療法人花会　さくら内科クリニック", "Sakura Clinic", 13, "東京都千代田区架空町6-6", kind="2"),  # どこにでもある語を除いて含む
        nav("架空ほし眼科", "Hoshi Eye Clinic", 13, "東京都千代田区架空町7", kind="2"),                  # 所在地は同じでも名称が違う
    ]
    for no, kind, rows in ((1, "hospital", hospitals), (2, "clinic", clinics)):
        name, data = navii_zip(no, kind, rows)
        (navii / name).write_bytes(data)


def read_csv(path: pathlib.Path) -> tuple[str, list[dict]]:
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig")
    return raw[:3].hex() + ("CRLF" if b"\r\n" in raw else "LF"), list(csv.DictReader(io.StringIO(text)))


def main() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp) / "ok"
        make_source(root)
        result = m.build(root)
        by_code = {r[0]: dict(zip(m.COLUMNS, r)) for r in result.rows}
        out = pathlib.Path(tmp) / "institutions.csv"
        m.write_csv(out, result.rows)
        head, rows = read_csv(out)

        # 1. 一覧表の読み取り
        t = {n: code(13, raw) for n, raw in enumerate(["13,1001,2", "13-1002-0", "131,003,8", "13・1004・6", "13-1005-3", "13-1006-1",
                                                        "13-1007-9"], 1)}
        check("1 医療機関番号の書き方（,・-・桁の区切りの違い・・）から 10 桁（都道府県＋1＋7 桁）",
              t[1] == "1311310012" and {t[1], t[2], t[4], t[5]} <= set(by_code), sorted(by_code)[:10])
        check("1 休止の医療機関は入れない", t[3] not in by_code and result.summary["paused_skipped"] == 1)
        tokyo = by_code[t[1]]
        check("1 郵便番号（全角のハイフン）と所在地", (tokyo["postal_code"], tokyo["address"]) == ("1000001", "千代田区架空町一丁目１番１号"),
              str(tokyo))
        check("1 病院か診療所", tokyo["kind"] == "hospital" and by_code[t[2]]["kind"] == "clinic")
        check("1 名称は一覧表のまま（全角の空白も）", by_code[t[2]]["name_ja"] == "医療法人架空会　架空クリニック")
        osaka = by_code.get(code(27, "27-0001-1"), {})
        check("1 都道府県はシート名・ファイル名から（北海道は局の既定）",
              by_code[code(1, "01,0001,1")]["prefecture_code"] == "01" and by_code[code(5, "05-0001-1")]["prefecture_code"] == "05"
              and osaka.get("prefecture_code") == "27", sorted(k for k in by_code if k[:2] in ("01", "05", "27")))
        check("1 基準日（令和の日付）", result.summary["code_as_of"] == "2026-12-01" and tokyo["code_as_of"] == "2026-12-01")

        # 2. ZIP の中は医科だけ
        check("2 歯科を主とする医療機関の医科（併設）・歯科・薬局は読まない", code(27, "27-0002-9") not in by_code)
        check("2 47 都道府県", result.summary["prefectures"] == 47 and len(by_code) == 47 + 5, str(result.summary))

        # 3. 英語名の当て方
        check("3 都道府県の中で名称が 1 件なら当てる（フリガナも）",
              (tokyo["name_en"], tokyo["name_kana"]) == ("Fictional University Hospital", "カクウダイガクビョウイン"), str(tokyo))
        check("3 同じ名称が 2 件なら所在地で選ぶ", by_code[t[4]]["name_en"] == "Same Name A" and by_code[t[5]]["name_en"] == "Same Name B")
        check("3 名称が当たらなければ所在地と名称の片方がもう片方を含むもの", by_code[t[2]]["name_en"] == "Fictional Clinic")
        check("3 どこにでもある語（法人の種類・内科・医院・クリニック）を除いて片方がもう片方を含むもの", by_code[t[6]]["name_en"] == "Sakura Clinic",
              str(by_code[t[6]]))
        check("3 所在地が同じでも名称が違えば当てない", by_code[t[7]]["name_en"] == "" and by_code[t[7]]["name_kana"] == "")
        check("3 同じ名称は都道府県の中で当てる（東京と大阪の架空大学病院）", osaka.get("name_en") == "Osaka Namesake")
        check("3 基準日（ファイル名の日付）と件数", result.summary["name_en_as_of"] == "2026-06-01" and result.summary["with_name_en"] == 6
              and tokyo["name_en_as_of"] == "2026-06-01", str(result.summary))

        # 5. CSV の形
        check("5 列・BOM・CRLF・コードの順", head == "efbbbfCRLF" and list(rows[0].keys()) == m.COLUMNS
              and [r["institution_code"] for r in rows] == sorted(r["institution_code"] for r in rows), head)

        # 4. そろわないときは止める
        bad = pathlib.Path(tmp) / "lack"
        make_source(bad, prefectures=[p for p in range(1, 48) if p != 47])
        raises("4 都道府県が欠ければ止める", lambda: m.build(bad), "沖縄")
        mixed = pathlib.Path(tmp) / "mixed"
        make_source(mixed, osaka_as_of="令和 8年11月 1日現在")
        raises("4 基準日がそろわなければ止める（古いファイルが混ざっている）", lambda: m.build(mixed), "基準日がそろっていません")
        dup = pathlib.Path(tmp) / "dup"
        make_source(dup, tokyo=TOKYO + facility(8, "13-1001-2", "架空重複病院", "〒100－0008千代田区架空町8"))
        raises("4 同じ医療機関コードが 2 回あれば止める", lambda: m.build(dup), f"{t[1]} が 2 回")
        dental = pathlib.Path(tmp) / "dental"
        make_source(dental, extra_zip={"osaka_ika_2.xlsx": workbook({"大阪府": facility(1, "27-0009-1", "架空", "〒530－0009大阪市")}, kind="歯科")})
        raises("4 医科でない一覧表が医科の名前で混ざれば止める", lambda: m.build(dental), "医科の一覧表ではありません")
        noen = pathlib.Path(tmp) / "noen"
        make_source(noen)
        for f in (noen / "navii").iterdir():
            f.unlink()
        r2 = m.build(noen)
        check("4 医療情報ネットがなくても作れる（英語名と基準日は空）", r2.summary["name_en_as_of"] is None and all(r[2] == "" and r[9] == "" for r in r2.rows))

    # 2. 都道府県名とファイル名の判定
    check("2 石川（ishikawa）は歯科（shika）と間違えない", not m.skip_file("150_ishikawa_ika.xlsx") and m.skip_file("shika_osaka.xlsx")
          and m.skip_file("2026.12_kikanzentai_osaka_ikaheisetu.xlsx") and m.skip_file("医科併設.xlsx"))
    check("2 都道府県はローマ字のファイル名からも", m.pref_of("081_tokyo_ika.xlsx") == 13 and m.pref_of("x_oita_y") == 44
          and m.pref_of("医科_35_山口_x.xlsx") == 35)
    check("3 所在地をそろえる（都道府県名・丁目・番地・号・漢数字の丁目）",
          m.addr_key(13, "東京都文京区本郷七丁目３番１号") == m.addr_key(13, "文京区本郷7-3-1")
          and m.addr_key(1, "札幌市架空一四丁目2") == m.addr_key(1, "札幌市架空14-2"))

    # 5. ページのリンクの選び方
    tohoku = next(b for b in m.BUREAUS if b.key == "tohoku")
    page = ('<table><tr><td>6県分</td><td><a href="/tohoku/shitei-touhoku-ika-r0812.xlsx">医科［1.7MB］</a>'
            '<a href="/tohoku/shitei-touhoku-shika-r0812.xlsx">歯科［963KB］</a>'
            '<a href="/tohoku/shitei-touhoku-ikaheisetsu-r0812.xlsx">医科併設［17KB］</a></td></tr>'
            '<tr><td><a href="/tohoku/shitei-touhoku-r0811.xlsx">Excel［30KB］</a></td></tr></table>')
    check("5 東北: リンクの文字が「医科［」のものだけ", m.pick_links(tohoku, page) == ["https://kouseikyoku.mhlw.go.jp/tohoku/shitei-touhoku-ika-r0812.xlsx"],
          str(m.pick_links(tohoku, page)))
    kinki = next(b for b in m.BUREAUS if b.key == "kinki")
    page = ('<table><tr><td>医科医科併設</td><td><a href="/kinki/2026.12_kikanzentai_ika.zip">（ZIP）</a></td></tr>'
            '<tr><td>歯科</td><td><a href="/kinki/2026.12_kikanzentai_sika.zip">（ZIP）</a></td></tr></table>'
            '<table><tr><td>医科</td><td><a href="/kinki/2026.12_sinkikikan.zip">（ZIP）</a></td></tr></table>')
    check("5 近畿: 最初の表の「医科」の行だけ（新規の表は読まない）", m.pick_links(kinki, page) == ["https://kouseikyoku.mhlw.go.jp/kinki/2026.12_kikanzentai_ika.zip"],
          str(m.pick_links(kinki, page)))
    kyushu = next(b for b in m.BUREAUS if b.key == "kyushu")
    page = ('<table><tr><td>福岡</td><td><a href="/kyushu/000510156.zip">a</a><a href="/kyushu/000510157.zip">b</a></td></tr></table>'
            '<table><tr><td>福岡</td><td><a href="/kyushu/000507012.zip">old</a></td></tr></table>')
    check("5 九州: 最初の表のすべて（前の月の表は読まない）", m.pick_links(kyushu, page) == ["https://kouseikyoku.mhlw.go.jp/kyushu/000510156.zip",
                                                                         "https://kouseikyoku.mhlw.go.jp/kyushu/000510157.zip"])
    page = ('<a href="/content/10800000/01-1_hospital_facility_info_20251201.zip">old</a>'
            '<a href="/content/10800000/01-1_hospital_facility_info_20260601.zip">new</a>'
            '<a href="/content/10800000/02-1_clinic_facility_info_20260601.zip">c</a>'
            '<a href="/content/10800000/01-2_hospital_speciality_hours_20260601.zip">x</a>')
    check("5 医療情報ネット: 病院・診療所の施設票の最新だけ", m.pick_navii(page) == [
        "https://www.mhlw.go.jp/content/10800000/01-1_hospital_facility_info_20260601.zip",
        "https://www.mhlw.go.jp/content/10800000/02-1_clinic_facility_info_20260601.zip"], str(m.pick_navii(page)))

    print(f"\n結果: {'すべて合格' if not fails else f'不合格 {fails} 件'}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
