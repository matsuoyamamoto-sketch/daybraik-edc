"""医療機関の辞書（施設の追加の画面の施設名の補完。DS-04 21 章）の CSV を作る。

元は 2 つの公開データ（どちらも公共データ利用規約（第1.0版）PDL1.0。使うときは出典と加工したことを示す）:
  1. 地方厚生局 8 局の「コード内容別医療機関一覧表」（医科）の Excel … 医療機関コード・名称・所在地・病院か診療所か・現存か休止か。
     医療機関コードは 10 桁（都道府県 2 桁＋点数表 1 桁（医科は 1）＋医療機関番号 7 桁）にする。休止の医療機関は入れない。
     歯科を主とする医療機関の医科（「併設」の一覧）は入れない。
  2. 厚生労働省「医療情報ネット」オープンデータの病院・診療所の施設票（CSV）… 英語表記（ローマ字表記）とフリガナ。
     医療機関コードの列がないので、都道府県の中で名称（空白・全角半角を除く）が 1 件だけ当たるもの、名称が 2 件以上なら所在地も
     同じもの、名称が当たらなければ所在地が同じで名称の片方がもう片方を含むものだけを当てる（当たらなければ英語名は空）。

使い方（Python 3.11 以上と openpyxl）:
  python tools/institutions/make_institutions.py download --out <空のフォルダ>
      8 局のページと医療情報ネットのページから、今の一覧表（医科）と施設票のファイルをダウンロードする（取ったファイルの URL・
      SHA-256 は <フォルダ>/sources.json）。ページの形が変わってファイルが見つからないときは、その局を表示して止まる（手で
      <フォルダ>/kouseikyoku/<局>/ に置けば build は読む）
  python tools/institutions/make_institutions.py build --source <フォルダ> --out institutions.csv
      ダウンロードしたファイルから辞書の CSV を作る。47 都道府県がそろい、一覧表の基準日がすべて同じでなければ止まる

出力の CSV（UTF-8・BOM 付き・1 行目は列名）。EDC の「医療機関の辞書」の画面（管理者権限 institution.manage）で取り込む:
  institution_code  医療機関コード（10 桁）
  name_ja           施設名（一覧表の名称）
  name_en           英語名（医療情報ネットの英語表記（ローマ字表記）。当たらなければ空）
  name_kana         フリガナ（医療情報ネット。当たらなければ空）
  kind              hospital（病院）か clinic（診療所）
  prefecture_code   都道府県コード（01〜47）
  postal_code       郵便番号（7 桁。なければ空）
  address           所在地（一覧表のまま。都道府県名はないことが多い）
  code_as_of        一覧表の基準日（YYYY-MM-DD。すべての行で同じ）
  name_en_as_of     医療情報ネットの基準日（YYYY-MM-DD。使わなければ空。すべての行で同じ）
"""
from __future__ import annotations

import argparse
import collections
import csv
import datetime as dt
import hashlib
import html.parser
import io
import json
import pathlib
import re
import sys
import unicodedata
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass, field

COLUMNS = ["institution_code", "name_ja", "name_en", "name_kana", "kind", "prefecture_code", "postal_code", "address", "code_as_of",
           "name_en_as_of"]
USER_AGENT = "edc-institution-directory/1.0"
PREFECTURES = ["北海道", "青森", "岩手", "宮城", "秋田", "山形", "福島", "茨城", "栃木", "群馬", "埼玉", "千葉", "東京", "神奈川", "新潟", "富山",
               "石川", "福井", "山梨", "長野", "岐阜", "静岡", "愛知", "三重", "滋賀", "京都", "大阪", "兵庫", "奈良", "和歌山", "鳥取", "島根",
               "岡山", "広島", "山口", "徳島", "香川", "愛媛", "高知", "福岡", "佐賀", "長崎", "熊本", "大分", "宮崎", "鹿児島", "沖縄"]
ROMAJI = {"hokkaido": 1, "aomori": 2, "iwate": 3, "miyagi": 4, "akita": 5, "yamagata": 6, "fukushima": 7, "ibaraki": 8, "tochigi": 9,
          "gunma": 10, "saitama": 11, "chiba": 12, "tokyo": 13, "kanagawa": 14, "niigata": 15, "toyama": 16, "ishikawa": 17, "fukui": 18,
          "yamanashi": 19, "nagano": 20, "gifu": 21, "shizuoka": 22, "aichi": 23, "mie": 24, "shiga": 25, "kyoto": 26, "osaka": 27,
          "hyogo": 28, "nara": 29, "wakayama": 30, "tottori": 31, "shimane": 32, "okayama": 33, "hiroshima": 34, "yamaguchi": 35,
          "tokushima": 36, "kagawa": 37, "ehime": 38, "kochi": 39, "fukuoka": 40, "saga": 41, "nagasaki": 42, "kumamoto": 43, "ooita": 44,
          "oita": 44, "miyazaki": 45, "kagoshima": 46, "okinawa": 47}
ERAS = {"令和": 2018, "平成": 1988}
NAVII_PAGE = "https://www.mhlw.go.jp/stf/seisakunitsuite/bunya/kenkou_iryou/iryou/newpage_43373.html"
NAVII_FILE = re.compile(r"0([12])-1_(hospital|clinic)_facility_info_(\d{8})(?:\.csv)?\.zip$")


class BuildError(Exception):
    """辞書を作れない（ファイルの形・そろい方の誤り）。メッセージに理由を書く"""


# ---------------------------------------------------------------------------- 一覧表のページ（局ごとのリンクの選び方）

@dataclass
class Bureau:
    key: str
    name: str
    page: str
    rule: str          # row（最初の表の「医科」で始まる行のリンク）・text（リンクの文字が pattern に合う）・table（最初の表のすべてのリンク）
    pattern: str = ""
    default_pref: int | None = None


BUREAUS = [
    Bureau("hokkaido", "北海道厚生局", "https://kouseikyoku.mhlw.go.jp/hokkaido/gyomu/gyomu/hoken_kikan/code_ichiran.html", "row", default_pref=1),
    Bureau("tohoku", "東北厚生局", "https://kouseikyoku.mhlw.go.jp/tohoku/gyomu/gyomu/hoken_kikan/itiran.html", "text", r"^医科［"),
    Bureau("kantoshinetsu", "関東信越厚生局", "https://kouseikyoku.mhlw.go.jp/kantoshinetsu/chousa/shitei.html", "text", r"^医科（ZIP）"),
    Bureau("tokaihokuriku", "東海北陸厚生局", "https://kouseikyoku.mhlw.go.jp/tokaihokuriku/newpage_00287.html", "text", r"（医科）"),
    Bureau("kinki", "近畿厚生局", "https://kouseikyoku.mhlw.go.jp/kinki/tyousa/shinkishitei.html", "row"),
    Bureau("chugokushikoku", "中国四国厚生局", "https://kouseikyoku.mhlw.go.jp/chugokushikoku/chousaka/iryoukikanshitei.html", "text", r"^医科［"),
    Bureau("shikoku", "四国厚生支局", "https://kouseikyoku.mhlw.go.jp/shikoku/gyomu/gyomu/hoken_kikan/shitei/index.html", "row"),
    Bureau("kyushu", "九州厚生局", "https://kouseikyoku.mhlw.go.jp/kyushu/gyomu/gyomu/hoken_kikan/index_00006.html", "table"),
]


class _Links(html.parser.HTMLParser):
    """ページの Excel・ZIP のリンク: (表の番号（表の外は -1）, 行・項目の文字, リンクの文字, href)"""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.tables = -1
        self.open_tables: list[int] = []
        self.row: dict | None = None
        self.link: list | None = None
        self.found: list[tuple[int, str, str, str]] = []

    def handle_starttag(self, tag, attrs):
        if tag == "table":
            self.tables += 1
            self.open_tables.append(self.tables)
        elif tag in ("tr", "li"):
            self.row = {"text": "", "links": []}
        elif tag == "a":
            href = dict(attrs).get("href") or ""
            if re.search(r"\.(zip|xlsx?)$", href, re.I):
                self.link = [href, ""]

    def handle_data(self, data):
        if self.row is not None:
            self.row["text"] += data
        if self.link is not None:
            self.link[1] += data

    def handle_endtag(self, tag):
        if tag == "a" and self.link is not None:
            if self.row is not None:
                self.row["links"].append(self.link)
            else:
                self.found.append((self.open_tables[-1] if self.open_tables else -1, "", self.link[1].strip(), self.link[0]))
            self.link = None
        elif tag in ("tr", "li") and self.row is not None:
            table = self.open_tables[-1] if self.open_tables else -1
            text = re.sub(r"\s+", "", self.row["text"])
            self.found += [(table, text, t.strip(), h) for h, t in self.row["links"]]
            self.row = None
        elif tag == "table" and self.open_tables:
            self.open_tables.pop()


def pick_links(bureau: Bureau, html_text: str) -> list[str]:
    """局のページの HTML から、今の一覧表（医科）のファイルの URL（絶対）を選ぶ"""
    p = _Links()
    p.feed(html_text)
    links = p.found
    if bureau.rule == "text":
        picked = [h for _t, _row, text, h in links if re.search(bureau.pattern, re.sub(r"\s+", "", text))]
    else:
        tables = sorted({t for t, *_ in links if t >= 0})
        first = [x for x in links if tables and x[0] == tables[0]]
        if bureau.rule == "row":
            picked = [h for _t, row, _text, h in first if row.startswith("医科") and not row.startswith("医科併設")]
        else:
            picked = [h for *_, h in first]
    out = []
    for h in picked:
        url = urllib.parse.urljoin(bureau.page, h)
        if url not in out:
            out.append(url)
    return out


def pick_navii(html_text: str) -> list[str]:
    """医療情報ネットのページから、最新の基準日の病院・診療所の施設票の URL"""
    p = _Links()
    p.feed(html_text)
    best: dict[str, tuple[str, str]] = {}
    for *_, h in p.found:
        m = NAVII_FILE.search(h)
        if m and (m.group(2) not in best or m.group(3) > best[m.group(2)][0]):
            best[m.group(2)] = (m.group(3), urllib.parse.urljoin(NAVII_PAGE, h))
    return [best[k][1] for k in ("hospital", "clinic") if k in best]


def _get(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=120) as res:
        return res.read()


def download(out: pathlib.Path) -> None:
    if out.exists() and any(out.iterdir()):
        raise BuildError(f"{out} は空のフォルダにしてください（前のファイルと混ざらないように）")
    out.mkdir(parents=True, exist_ok=True)
    sources = {"fetched_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"), "files": []}
    missing = []
    for b in BUREAUS:
        urls = pick_links(b, _get(b.page).decode("utf-8", "replace"))
        if not urls:
            missing.append(f"{b.name}（{b.page}）")
            continue
        for url in urls:
            sources["files"].append(_save(out / "kouseikyoku" / b.key, url))
            print(f"{b.name}: {url}")
    navii = pick_navii(_get(NAVII_PAGE).decode("utf-8", "replace"))
    if len(navii) < 2:
        missing.append(f"医療情報ネットの病院・診療所の施設票（{NAVII_PAGE}）")
    for url in navii:
        sources["files"].append(_save(out / "navii", url))
        print(f"医療情報ネット: {url}")
    (out / "sources.json").write_text(json.dumps(sources, ensure_ascii=False, indent=2), encoding="utf-8")
    if missing:
        raise BuildError("ファイルが見つかりませんでした（ページの形が変わった可能性）: " + "、".join(missing))


def _save(folder: pathlib.Path, url: str) -> dict:
    data = _get(url)
    folder.mkdir(parents=True, exist_ok=True)
    name = pathlib.PurePosixPath(urllib.parse.urlparse(url).path).name
    (folder / name).write_bytes(data)
    return {"url": url, "path": str((folder / name).as_posix()), "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}


# ---------------------------------------------------------------------------- 一覧表（Excel）の読み取り

@dataclass
class Record:
    pref: int
    code7: str
    name: str
    postal: str
    address: str
    kind: str              # hospital・clinic
    status: str | None     # 現存・休止（見つからなければ None）
    source: str


@dataclass
class Sheet:
    source: str
    as_of: dt.date | None = None
    records: list[Record] = field(default_factory=list)


def norm(text: str | None) -> str:
    return re.sub(r"\s+", "", unicodedata.normalize("NFKC", text or ""))


def pref_of(text: str) -> int | None:
    for i, name in enumerate(PREFECTURES, 1):
        if name in text:
            return i
    low = text.lower()
    for key, code in ROMAJI.items():
        if re.search(rf"(^|[^a-z]){key}([^a-z]|$)", low):
            return code
    return None


def era_date(text: str) -> dt.date | None:
    m = re.search(r"(令和|平成)\s*(\d+|元)\s*年\s*(\d+)\s*月\s*(\d+)\s*日\s*現在", unicodedata.normalize("NFKC", text))
    if not m:
        return None
    year = 1 if m.group(2) == "元" else int(m.group(2))
    return dt.date(ERAS[m.group(1)] + year, int(m.group(3)), int(m.group(4)))


def skip_file(name: str) -> bool:
    """医科でないファイル（ZIP の中の歯科・薬局）と、歯科を主とする医療機関の医科（併設）"""
    low = name.lower()
    return bool(re.search(r"heisetu|heisetsu|併設|歯科|薬局", low) or re.search(r"(^|[^a-z])(shika|sika|yakkyoku)([^a-z]|$)", low))


def kind_of(text: str) -> str | None:
    t = norm(text)
    if "診療所" in t:
        return "clinic"
    if any(k in t for k in ("病院", "地域支援", "特定機能")):
        return "hospital"
    return None


def parse_workbook(data: bytes, source: str, default_pref: int | None) -> list[Sheet]:
    import openpyxl  # 遅延: download だけなら要らない

    wb = openpyxl.load_workbook(io.BytesIO(data), read_only=True, data_only=True)
    sheets = []
    for ws in wb.worksheets:
        pref = pref_of(ws.title) or pref_of(source) or default_pref
        sheet = Sheet(source=f"{source}［{ws.title}］")
        current: Record | None = None
        medical = False
        for n, row in enumerate(ws.iter_rows(values_only=True), 1):
            cells = [("" if c is None else str(c)) for c in row] + [""] * 10
            head = cells[0].strip()
            if sheet.as_of is None and "現在" in cells[0]:
                sheet.as_of = era_date(cells[0])
                medical = "医科" in cells[0]
            if head.isdigit():
                if pref is None:
                    raise BuildError(f"{sheet.source}: 都道府県が分かりません（ファイル名・シート名に都道府県名がない）")
                if not medical:
                    raise BuildError(f"{sheet.source}: 医科の一覧表ではありません（見出しに「医科」と基準日がない）")
                code7 = re.sub(r"\D", "", cells[1].split("\n")[0])
                if len(code7) != 7:
                    raise BuildError(f"{sheet.source} {n} 行目: 医療機関番号 {cells[1]!r} が 7 桁ではありません")
                kind = kind_of(cells[9])
                if kind is None:
                    raise BuildError(f"{sheet.source} {n} 行目: 病院か診療所か分かりません（{cells[9]!r}）")
                postal, address = split_address(cells[3])
                current = Record(pref, code7, re.sub(r"[\r\n]+", "", cells[2]).strip(), postal, address, kind, None, sheet.source)
                sheet.records.append(current)
            elif current is not None and current.status is None and cells[9].strip() in ("現存", "休止"):
                current.status = cells[9].strip()
        if sheet.records:
            sheets.append(sheet)
    return sheets


def split_address(text: str) -> tuple[str, str]:
    t = text.strip()
    m = re.match(r"^〒?\s*([0-9０-９]{3})\s*[-－ー‐−]?\s*([0-9０-９]{4})\s*(.*)$", t, re.S)
    if not m:
        return "", re.sub(r"\s+", "", t)
    return norm(m.group(1) + m.group(2)), re.sub(r"\s+", "", m.group(3))


def read_kouseikyoku(folder: pathlib.Path) -> list[Sheet]:
    sheets = []
    for b in BUREAUS:
        for path in sorted((folder / b.key).glob("*")) if (folder / b.key).is_dir() else []:
            if path.suffix.lower() == ".zip":
                with zipfile.ZipFile(path) as z:
                    for info in z.infolist():
                        name = info.filename if info.flag_bits & 0x800 else _cp932(info.filename)
                        base = pathlib.PurePosixPath(name).name
                        if info.is_dir() or not base.lower().endswith(".xlsx") or skip_file(base):
                            continue
                        sheets += parse_workbook(z.read(info), f"{b.name} {path.name}/{base}", b.default_pref)
            elif path.suffix.lower() == ".xlsx" and not skip_file(path.name):
                sheets += parse_workbook(path.read_bytes(), f"{b.name} {path.name}", b.default_pref)
    return sheets


def _cp932(name: str) -> str:
    try:
        return name.encode("cp437").decode("cp932")
    except (UnicodeEncodeError, UnicodeDecodeError):
        return name


# ---------------------------------------------------------------------------- 医療情報ネット（英語名・フリガナ）

def read_navii(folder: pathlib.Path) -> tuple[list[dict], dt.date | None]:
    rows: list[dict] = []
    dates = set()
    for path in sorted(folder.glob("*.zip")) if folder.is_dir() else []:
        m = NAVII_FILE.search(path.name)
        if not m:
            continue
        dates.add(dt.datetime.strptime(m.group(3), "%Y%m%d").date())
        with zipfile.ZipFile(path) as z:
            csv_name = next(n for n in z.namelist() if n.lower().endswith(".csv"))
            rows += list(csv.DictReader(io.StringIO(z.read(csv_name).decode("utf-8-sig"))))
    if len(dates) > 1:
        raise BuildError(f"医療情報ネットの基準日がそろっていません: {sorted(dates)}")
    return rows, (dates.pop() if dates else None)


KANJI_DIGITS = {"一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}


def kanji_number(text: str) -> str:
    """丁目の前の漢数字を数字に（「七」→ 7、「十二」→ 12、位取りの「一四」→ 14）。読めなければそのまま"""
    if "十" not in text:
        return "".join(str(KANJI_DIGITS[c]) for c in text)
    tens, _, ones = text.partition("十")
    if len(tens) > 1 or len(ones) > 1 or "十" in ones:
        return text
    return str((KANJI_DIGITS[tens] if tens else 1) * 10 + (KANJI_DIGITS[ones] if ones else 0))


def addr_key(pref: int, text: str) -> str:
    a = norm(text)
    a = re.sub(r"([一二三四五六七八九十]{1,3})(?=丁目)", lambda m: kanji_number(m.group(1)), a)
    name = PREFECTURES[pref - 1]
    for full in (name + "都", name + "府", name + "県", name):
        if a.startswith(full):
            a = a[len(full):]
            break
    a = re.sub(r"(?<=\d)[-‐ー−‑―]+(?=\d)", "-", a)
    a = re.sub(r"(?<=\d)(丁目|番地の|番地|番|号の|号|の)(?=\d)", "-", a)
    return re.sub(r"(?<=\d)(丁目|番地|番|号)$", "", a)


def last_part(name: str) -> str:
    parts = [p for p in re.split(r"\s+", unicodedata.normalize("NFKC", name).strip()) if p]
    return parts[-1] if parts else ""


NAVII_KIND = {"1": "hospital", "2": "clinic"}


# 名称を比べるときに同じに扱う字（異体字・ケとヶ・小さい仮名）と、比べる前に除く記号・どこにでもある語
VARIANTS = str.maketrans({"髙": "高", "﨑": "崎", "德": "徳", "濵": "浜", "邊": "辺", "邉": "辺", "齋": "斎", "齊": "斉", "ケ": "ヶ", "ヵ": "ヶ",
                          "ッ": "ツ", "ャ": "ヤ", "ュ": "ユ", "ョ": "ヨ", "ァ": "ア", "ィ": "イ", "ゥ": "ウ", "ェ": "エ", "ォ": "オ"})
GENERIC = re.compile("|".join(sorted([
    "医療法人社団", "医療法人財団", "社会医療法人", "医療法人", "一般社団法人", "一般財団法人", "公益社団法人", "公益財団法人", "社会福祉法人",
    "地方独立行政法人", "独立行政法人", "国立研究開発法人", "国立大学法人", "公立大学法人", "学校法人", "社団", "財団", "クリニツク", "クリニク",
    "医院", "病院", "診療所", "内科", "外科", "整形", "眼科", "皮膚科", "皮フ科", "小児科", "耳鼻咽喉科", "耳鼻科", "産婦人科", "婦人科", "精神科",
    "心療", "神経", "循環器", "消化器", "呼吸器", "胃腸", "泌尿器", "形成", "美容", "リハビリテーシヨン", "附属", "付属", "科"], key=len, reverse=True)))


def match_name(text: str | None) -> str:
    """名称を比べる形（空白・記号を除き、異体字などをそろえる）"""
    return re.sub(r"[・･,，、.．\-‐－()（）「」]", "", norm(text)).translate(VARIANTS)


def same_core(a: str, b: str) -> bool:
    """名称からどこにでもある語（法人の種類・クリニック・内科など）を除いた残り（2 文字以上）の片方がもう片方を含む"""
    a, b = GENERIC.sub("", match_name(a)), GENERIC.sub("", match_name(b))
    return len(a) >= 2 and len(b) >= 2 and (a in b or b in a)


def match_navii(records: list[Record], navii: list[dict]) -> dict[int, dict]:
    """一覧表の行（records の番号）→ 当たった医療情報ネットの行"""
    by_name: dict[tuple, list] = collections.defaultdict(list)
    by_addr: dict[tuple, list] = collections.defaultdict(list)
    for r in navii:
        try:
            pref = int(r.get("都道府県コード") or 0)
        except ValueError:
            continue
        if not 1 <= pref <= 47:
            continue
        by_name[(pref, match_name(r.get("正式名称")))].append(r)
        by_addr[(pref, addr_key(pref, r.get("所在地") or ""))].append(r)
    out = {}
    for i, rec in enumerate(records):
        full = match_name(rec.name)
        key = addr_key(rec.pref, rec.address)
        cands = by_name.get((rec.pref, full), [])
        if len(cands) > 1:
            cands = [c for c in cands if addr_key(rec.pref, c.get("所在地") or "") == key]
        if not cands:
            last = match_name(last_part(rec.name))
            at = by_addr.get((rec.pref, key), [])
            cands = [c for c in at if (last and last in match_name(c.get("正式名称"))) or (match_name(last_part(c.get("正式名称") or "")) or "\0") in full]
            if not cands:  # 所在地に病院か診療所かが同じものが 1 件だけで、どこにでもある語を除いた名称の片方がもう片方を含む
                same = [c for c in at if NAVII_KIND.get((c.get("機関区分") or "").strip()) == rec.kind]
                cands = same if len(same) == 1 and same_core(rec.name, same[0].get("正式名称") or "") else []
        if len(cands) == 1:
            out[i] = cands[0]
    return out


# ---------------------------------------------------------------------------- 辞書の CSV

@dataclass
class Result:
    rows: list[list[str]]
    summary: dict


def build(source: pathlib.Path, *, all_prefectures: bool = True) -> Result:
    sheets = read_kouseikyoku(source / "kouseikyoku")
    if not sheets:
        raise BuildError(f"{source / 'kouseikyoku'} に一覧表（医科）の Excel がありません")
    dates = collections.defaultdict(list)
    for s in sheets:
        dates[s.as_of].append(s.source)
    if None in dates:
        raise BuildError("基準日（〇年〇月〇日現在）が読めない一覧表があります: " + "、".join(dates[None]))
    if len(dates) > 1:
        detail = "、".join(f"{d.isoformat()}（{len(v)} 件。例 {v[0]}）" for d, v in sorted(dates.items()))
        raise BuildError(f"一覧表の基準日がそろっていません（古いファイルが混ざっている可能性）: {detail}")
    as_of = next(iter(dates))
    records = [r for s in sheets for r in s.records]
    prefs = {r.pref for r in records}
    lacking = [PREFECTURES[i - 1] for i in range(1, 48) if i not in prefs]
    if all_prefectures and lacking:
        raise BuildError("一覧表のない都道府県があります: " + "、".join(lacking))
    paused = sum(1 for r in records if r.status == "休止")
    unknown = sum(1 for r in records if r.status is None)
    live = [r for r in records if r.status != "休止"]
    seen: dict[str, str] = {}
    for r in live:
        code = f"{r.pref:02d}1{r.code7}"
        if code in seen:
            raise BuildError(f"医療機関コード {code} が 2 回あります（{seen[code]}・{r.source}）")
        seen[code] = r.source
    navii, navii_as_of = read_navii(source / "navii")
    matched = match_navii(live, navii) if navii else {}
    rows = []
    for i, r in enumerate(live):
        nav = matched.get(i) or {}
        name_en = re.sub(r"\s+", " ", (nav.get("英語表記（ローマ字表記）") or "").strip())[:200]
        kana = re.sub(r"\s+", "", unicodedata.normalize("NFKC", nav.get("正式名称（フリガナ）") or ""))[:200]
        rows.append([f"{r.pref:02d}1{r.code7}", r.name[:200], name_en, kana, r.kind, f"{r.pref:02d}", r.postal, r.address[:400],
                     as_of.isoformat(), navii_as_of.isoformat() if navii_as_of and navii else ""])
    rows.sort(key=lambda x: x[0])
    summary = {"code_as_of": as_of.isoformat(), "name_en_as_of": navii_as_of.isoformat() if navii_as_of and navii else None,
               "rows": len(rows), "hospitals": sum(1 for x in rows if x[4] == "hospital"), "paused_skipped": paused,
               "status_unknown": unknown, "navii_rows": len(navii), "matched": len(matched),
               "with_name_en": sum(1 for x in rows if x[2]), "prefectures": len(prefs)}
    return Result(rows, summary)


def write_csv(path: pathlib.Path, rows: list[list[str]]) -> None:
    with path.open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f, lineterminator="\r\n")
        w.writerow(COLUMNS)
        w.writerows(rows)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="医療機関の辞書（施設名の補完）の CSV を作る")
    sub = ap.add_subparsers(dest="command", required=True)
    d = sub.add_parser("download", help="一覧表（医科）と医療情報ネットの施設票をダウンロードする")
    d.add_argument("--out", required=True, type=pathlib.Path)
    b = sub.add_parser("build", help="ダウンロードしたファイルから辞書の CSV を作る")
    b.add_argument("--source", required=True, type=pathlib.Path)
    b.add_argument("--out", required=True, type=pathlib.Path)
    args = ap.parse_args(argv)
    try:
        if args.command == "download":
            download(args.out)
        else:
            result = build(args.source)
            write_csv(args.out, result.rows)
            for k, v in result.summary.items():
                print(f"{k}: {v}")
    except BuildError as e:
        print(f"エラー: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
