# OQ-EXP-03 出力を SAS 9.4 で読む（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-EXP-03 データの出力を、読込プログラムで SAS 9.4 に読む |
| 内容（DS-14 4.4） | 架空の試験の出力を SAS 9.4 で読む（読込プログラム、UTF-8 と Shift_JIS のセッション。XPORT は 2026-12-14 にやめた）。件数・値・ラベル・フォーマットが一致し、文字コードの違うセッションでは最初に止まる |
| 合格基準 | 違いが 0（手順 1〜12 の期待結果をすべて満たす） |
| 要求 | URS-EXP-002 |
| 対象の版 | リリース候補のタグ〈 〉、環境 UAT、SAS の版〈9.4 TS1M〈 〉〉、PC の OS〈 〉 |
| 実施者・日時 | 氏名〈 〉、開始〈 〉、終了〈 〉 |

## 前提

- UAT に架空の試験〈試験 OID〉があり（例の spec `studies/EX-001/EX-001_spec.yaml` の試験 OID を書き換えたものなど）、架空の症例〈 〉例のデータが入っている。比べる 3 症例〈症例番号〉を決め、その値に次を入れてある: 日本語、カンマを含む文、改行を含む文（複数行を入れられる項目）、Shift_JIS にない字「𠮷」、数値（小数を含む）、日付と部分日付（例: `2026-05`）、選択肢（性別など）。
- 実施者は、その試験で「出力」の画面からデータを出せる（DM など）。
- SAS 9.4 を、UTF-8 のセッション〈設定ファイル（例: `…\SASFoundation\9.4\nls\u8\sasv9.cfg`）〉と日本語のセッション〈設定ファイル（例: `…\SASFoundation\9.4\nls\ja\sasv9.cfg`）〉で起動できる。
- その PC に 7-Zip〈版〉がある（出力の zip は AES-256 で暗号化してある。DS-12 7.7）。
- 比べる元: 入力画面の値（3 症例の値を、実施の前に下の「比べる値」の表に書く）と、出力の zip の中の `manifest.json`（ファイルごとの行数）と `csv/meta/COLUMNS.csv`（列の名前・型・長さ・ラベル・書式）。

### 比べる値（実施の前に入力画面から書く）

| 症例番号 | データセット | 変数 | 入力画面の値 | 書式を付けた表示 |
|---|---|---|---|---|
| 〈 〉 | 〈 〉 | 〈 〉 | 〈 〉 | 〈選択肢なら表示〉 |

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | 「出力」の画面で、種類「データ」、形式「CSV」と「SAS」、文字コード「UTF-8（BOM 付き）」、ラベルの言語「日本語」、施設「すべての施設」で依頼し、完了したら zip をダウンロードし、「パスワードを表示」のパスワードを入れて 7-Zip で展開する（「出力の記録」の PDF は zip の中。以下の zip も同じ） | 完了する。パスワードを入れないと開けない（違うパスワードでは断られる）。zip に「手順 1 の zip の中身」（表の下）のファイルがある | | | |
| 2 | 手順 1 と同じ条件で、文字コードだけ「Shift_JIS（cp932）」にして依頼し、ダウンロードする | 完了する。`manifest.json` の警告に、CSV で Shift_JIS にない字を `?` にした件数（`csv_unmappable`。「𠮷」の列）がある。読込プログラムのラベルに Shift_JIS にない字があれば `sas_unmappable` もある | | | |
| 3 | それぞれの zip の `manifest.json` の SHA-256 を計算し、出力の記録の PDF の「確かめ方」の値と比べる | 同じ | | | |
| 4 | UTF-8 の zip を〈フォルダ〉に展開し、`sas/read_〈試験 OID〉.sas` の `%let path =` を展開したフォルダにして、UTF-8 のセッションで実行する | ログに `ERROR`・`WARNING`・`Invalid data` がない。`sasdata` のフォルダに、`manifest.json` の CSV の数〈 〉と同じ数の `sas7bdat` と `formats.sas7bcat` ができる | | | |
| 5 | 下の「SAS（確かめ）」の 1 を実行する | データセットごとの件数（`nobs`）が、`manifest.json` のその CSV の行数と同じ | | | |
| 6 | 下の「SAS（確かめ）」の 2 を、〈3 つのデータセット（例: `SUBJECTS`・`AE`・`LB`）〉について実行する | 変数の名前・型・長さ・ラベル・書式が、`COLUMNS.csv` のそのデータセットの行（`NAME`・`SASTYPE`・`SASLEN`・`LABEL`・`SASFMT`）と同じ（ラベルは 256 バイトまで） | | | |
| 7 | 下の「SAS（確かめ）」の 3 を、3 症例について実行する | 値が「比べる値」の表の入力画面の値と同じ（カンマ・改行・「𠮷」・小数・部分日付はそのまま。日付は文字）。選択肢の変数に書式が付き、表示が表の「書式を付けた表示」と同じ | | | |
| 8 | Shift_JIS の zip を別のフォルダに展開し、日本語のセッションで手順 4〜7 を行う | 手順 4〜7 と同じ。ただし「𠮷」は `?`、文字の変数の長さは Shift_JIS のバイト数（`COLUMNS.csv` は Shift_JIS の zip のもの） | | | |
| 9 | UTF-8 の読込プログラムを、日本語のセッションで（新しく起動して）実行する | ログの最初に「ERROR: This export is UTF-8. Run this program in a SAS session with the utf-8 encoding (current: 〈セッションの文字コード〉).」と日本語の `ERROR` の行が出て止まる（日本語の行は文字化けしてよい）。`sasdata` のフォルダができない、又は空 | | | |
| 10 | Shift_JIS の読込プログラムを、UTF-8 のセッションで（新しく起動して）実行する | ログの最初に「ERROR: This export is Shift_JIS. Run this program in a SAS session with the shift-jis encoding (current: 〈セッションの文字コード〉).」と「ERROR: この出力の文字コードは Shift_JIS です。…」が出て止まる。`sasdata` のフォルダができない、又は空 | | | |
| 11 | 「出力」の画面で、種類「ダミーデータ」、形式「CSV」と「SAS」、文字コード「UTF-8（BOM 付き）」で依頼し、ダウンロードして（ダミーデータの zip にはパスワードがない）UTF-8 のセッションで読込プログラムを実行する | ログに `ERROR`・`WARNING`・`Invalid data` がない。件数が `manifest.json` と同じ。`SUBJECTS` にダミーの群の変数（`ARMCD`・`ARM`）がある | | | |
| 12 | 手順 4・8・11 のログを保存する | — | | | |

**手順 1 の zip の中身:** `manifest.json`・`csv/wide/*.csv`・`csv/meta/COLUMNS.csv`・`sas/read_〈試験 OID〉.sas`・`sas/formats.sas`

## SAS（確かめ）

```sas
/* 1. データセットごとの件数（手順 5） */
proc sql;
  select memname, nobs, memlabel
    from dictionary.tables
   where libname = 'EDCDATA'
   order by memname;
quit;

/* 2. 変数の名前・型・長さ・ラベル・書式（手順 6。データセットごとに） */
proc contents data=edcdata.〈データセット〉 varnum;
run;

/* 3. 3 症例の値（手順 7。データセットごとに） */
proc print data=edcdata.〈データセット〉 noobs label;
  where SUBJID in ('〈症例番号〉', '〈症例番号〉', '〈症例番号〉');
run;
```

- 読込プログラムを流した同じセッションで実行する（ライブラリ `edcdata` は読込プログラムの最後で外すため、`libname edcdata "〈展開したフォルダ〉/sasdata";` と `options fmtsearch=(edcdata.formats work library);` を先に流す）。

## 試行（開発の PC。OQ の記録ではない）

- 2026-12-14 に開発の PC の SAS 9.4（UTF-8 と日本語のセッション）で、使い捨てのテストが作ったデータ・ダミーデータ（30 例）・カットオフの出力の zip を読み、11 のデータセットと書式のカタログができること、ログにエラー・警告・読めない値がないこと、カンマ・改行・① を含む値・数値・書式・ラベル・長さ・英語のラベル・ダミーの群の列を確かめた。文字コードの違うセッションでは、英語と日本語の `ERROR` を出して止まることも確かめた（DS-12 20.6）。
- 2026-12-22 に、手順 9・10 の `ERROR` の文と、手順 4 のライブラリ名 `edcdata`・`sasdata` のフォルダ・`fmtsearch` を、読込プログラムを作るコード（`web/app/lib/exports/sas_program.rb`）から写した。SAS はこの記録書のために流していない。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| 1 | `OQ-EXP-03_01_utf8.zip`・`OQ-EXP-03_01_record.pdf` | | UTF-8 の出力と出力の記録 |
| 2 | `OQ-EXP-03_02_sjis.zip`・`OQ-EXP-03_02_record.pdf` | | Shift_JIS の出力と出力の記録 |
| 4 | `OQ-EXP-03_04_utf8.log` | | UTF-8 のセッションのログ（手順 4〜7） |
| 5 | `OQ-EXP-03_05_utf8.lst` | | 手順 5〜7 の出力 |
| 8 | `OQ-EXP-03_08_sjis.log`・`OQ-EXP-03_08_sjis.lst` | | 日本語のセッションのログと出力 |
| 9 | `OQ-EXP-03_09_stop.log` | | 文字コードの違うセッション（UTF-8 の出力） |
| 10 | `OQ-EXP-03_10_stop.log` | | 文字コードの違うセッション（Shift_JIS の出力） |
| 11 | `OQ-EXP-03_11_dummy.zip`・`OQ-EXP-03_11_dummy.log` | | ダミーデータの出力とログ |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
