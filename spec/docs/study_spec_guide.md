# 試験スペック（spec YAML）解説書 v0.1

| 項目 | 内容 |
|---|---|
| 対象スキーマ | `schema/study_spec.schema.json`（spec_version 0.1、JSON Schema 2020-12） |
| 関連文書 | URS（EDC-URS-001）v0.10 |
| 作成日 | 2026-12-02 |

## 目次

- [1. 位置づけ](#1-位置づけ)
- [2. ファイル構成](#2-ファイル構成)
- [3. 全体構造](#3-全体構造)
- [4. 命名規則](#4-命名規則)
- [5. 各要素の書き方](#5-各要素の書き方)
  - [5.1 study](#51-study)
  - [5.2 events（Visit と SoA）](#52-eventsvisit-と-soa)
  - [5.3 forms / item_groups / items](#53-forms--item_groups--items)
  - [5.3.1 カットオフ（cutoff_date・cutoff_end。DS-12 決定 24）](#531-カットオフcutoff_datecutoff_endds-12-決定-24)
  - [5.4 使用終了（retired）: 公開後に要素をやめるとき](#54-使用終了retired-公開後に要素をやめるとき)
- [6. AI に渡すデータの扱い（ai_exposure）](#6-ai-に渡すデータの扱いai_exposure)
- [7. aCRF の注釈（sdtm）](#7-acrf-の注釈sdtm)
- [8. EC-DSL（エディットチェック・表示条件・自動計算の式言語）](#8-ec-dslエディットチェック表示条件自動計算の式言語)
  - [8.1 文法（EBNF）](#81-文法ebnf)
  - [8.2 関数](#82-関数)
  - [8.2.1 Visit ウィンドウのチェック](#821-visit-ウィンドウのチェック)
  - [8.2.2 繰り返し項目と行をまたぐチェック](#822-繰り返し項目と行をまたぐチェック)
  - [8.3 評価の規則（三値論理）](#83-評価の規則三値論理)
  - [8.3.1 値の型（2026-12-04。Python 版と Ruby 版で同じ規則）](#831-値の型2026-12-04python-版と-ruby-版で同じ規則)
  - [8.4 テストケース](#84-テストケース)
- [9. 割付（randomization）](#9-割付randomization)
  - [9.1 群ごとの割付（randomizations。2026-12-17）](#91-群ごとの割付randomizations2026-12-17)
  - [9.2 同じ症例の再割付（2 段目から。2026-12-17）](#92-同じ症例の再割付2-段目から2026-12-17)
- [10. ツールの使い方](#10-ツールの使い方)
- [11. 今後の課題](#11-今後の課題)
- [12. 運用マスタ（施設・利用者）](#12-運用マスタ施設利用者)
  - [12.1 書く内容](#121-書く内容)
  - [12.2 書き方の規則](#122-書き方の規則)
  - [12.3 検査（ops_lint.py）](#123-検査ops_lintpy)
  - [12.4 MCP の入力への展開](#124-mcp-の入力への展開)
- [13. ロール（roles）](#13-ロールroles)
  - [13.1 標準のロール](#131-標準のロール)
  - [13.2 少人数の構成](#132-少人数の構成)
  - [13.3 書き方](#133-書き方)
  - [13.4 検査（spec_lint の 9）](#134-検査spec_lint-の-9)
  - [13.5 EDC への反映](#135-edc-への反映)
- [14. CDISC の統制用語（CT）の版](#14-cdisc-の統制用語ctの版)
  - [14.1 いつ確かめるか](#141-いつ確かめるか)
  - [14.2 手順](#142-手順)
  - [14.3 結果の見方と直し方](#143-結果の見方と直し方)

---

## 1. 位置づけ

- スペックファイルは、1 試験の**定義**（CRF、Visit、コードリスト、エディットチェック、割付設計、ロール）を宣言的に記述する YAML です。
- Claude Code（CRF 仕様書作成スキル）がプロトコルから生成し、人がレビューしたうえで、MCP の `spec.plan` → `spec.apply` で UAT に反映します。
- **正（Single Source of Truth）は EDC のデータベース**です。画面で行った微修正は `spec.export` で YAML に書き戻します。
- 施設・利用者の付与などの**運用マスタはこのスペックに含めません**（別のスキーマで管理します。12 章参照）。ロールはスペックに書きます（13 章。公開の承認の対象にするため）。教育訓練は EDC の外（組織の手順と教育記録）で扱い、スペックに書きません（2026-12-19）。
- 本スキーマで、次の成果物を同じ定義から作れることを確認しています。
  - 画面描画
  - CRF 見本（1 フォーム／全フォーム）
  - 注釈付き CRF（aCRF）
  - エディットチェックのテスト

## 2. ファイル構成

```text
spec/
├─ schema/study_spec.schema.json   スキーマ本体
├─ schema/standard_roles.yaml      標準のロール一式（13.1）
├─ schema/access_rules.yaml        権限の範囲と職務分離の組（DS-01 5.1・5.5 の写し）
├─ schema/ops_master.schema.json   運用マスタのスキーマ（12 章）
├─ examples/sample_study.yaml      サンプル試験（架空の第 II 相二重盲検試験）
├─ tools/
│   ├─ spec_lint.py                検証ツール（構造・参照・式・テスト実行）
│   ├─ crf_render.py               CRF 見本・aCRF 出力（HTML / PDF）
│   ├─ ecdsl.py                    EC-DSL の参照実装（構文解析・評価）
│   ├─ access_check.py             ロールの検査（spec_lint・ops_lint が使う）
│   ├─ ops_lint.py                 運用マスタの検査と MCP の入力の書き出し（12 章）
│   └─ specio.py                   読み込みの共通処理
├─ docs/study_spec_guide.md        本書
└─ output/                         出力物（CRF 見本・aCRF）
```

## 3. 全体構造

| キー | 必須 | 内容 | 関連 URS |
|---|---|---|---|
| `spec_version` | ○ | スキーマ版（現在 `"0.1"`） | — |
| `study` | ○ | 試験の基本情報、規制区分、盲検性、言語、保存年数、AI 設定 | REG-001, REC-002 |
| `codelists` | ○ | 選択肢（CDISC CT のコード、提出値） | CRF-006 |
| `events` | ○ | Visit とイベント。Visit ウィンドウと使用するフォーム（= SoA） | CRF-005 |
| `forms` | ○ | フォーム → 項目グループ → 項目 | CRF-001〜004 |
| `edit_checks` | | エディットチェックとテストケース | EC-001〜006 |
| `randomization` | | 割付の設計情報（割付表・シードは書けない） | RND-001〜010 |
| `randomizations` | | 症例の群（コホート・パート）ごとの割付（9.1）と同じ症例の再割付（9.2）。`randomization` とは一緒に書けない | RND-014〜016 |
| `roles` | | 試験のロール（権限・盲検の区分・施設単位・使用終了）。省くと標準のロール（13 章） | USR-002・003 |

## 4. 命名規則

| 対象 | 規則 | 例 |
|---|---|---|
| 項目 OID | 英大文字で始まる英大文字・数字の **32 文字以内**（SAS の変数名の上限）。フォーム内で一意。下の「項目 OID の付け方」 | `AESTDAT`、`SYSBP`、`VSWTDAT` |
| フォーム OID | 英大文字 2〜8 文字 | `AE`、`DSEOT` |
| イベント OID | 英大文字 1〜20 文字 | `SCR`、`W4`、`EOT` |
| コードリスト | `CL.` で始める | `CL.NY` |
| エディットチェック | `EC.<区分>.<3 桁>` | `EC.AE.001` |
| 項目参照 | `FORM.ITEM`。Visit を指定する場合は `FORM.ITEM@EVENT` | `VS.WEIGHT@SCR` |

**項目 OID の付け方**（2026-12-14 の決定。DS-03 決定 17。合わなければ spec_lint が**警告**します。エラーではありません）

1. **CDASHIG・CT の標準の名前**（CDASH の変数名、`VSTESTCD`・`LBTESTCD` などの検査コード、`ECOG1TC` の質問コードなど）があれば、その名前を項目の `cdash` に書き、OID を同じにします（`cdash` と OID が違えば警告）。例: 収縮期血圧 `oid: SYSBP` と `cdash: SYSBP`、ECOG PS `oid: ECOG101` と `cdash: ECOG101`。
2. **試験に固有の項目**（標準の名前がない）は、フォームの `domains` のどれか＋語幹にします（例: バイタルの体重の測定日 `VSWTDAT`、有害事象の治験薬との関連の固有の項目 `AEIRR`）。`domains` のないフォームは確かめません。
3. **日付**（`date`・`partial_date`・`datetime`）の項目は `DAT`、**時刻**（`time`）の項目は `TIM` で終えます。
4. 32 文字の上限は、データの出力の SAS の読込プログラム（sas7bdat。DS-12 15-5）の変数名の上限に合わせたものです（前の 8 文字（SAS XPORT v5）を 2026-12-14 に広げた。フォーム OID は出力のデータセット名になるため 8 文字のまま）。画面・CRF 見本・aCRF・Excel では、長い OID は折り返して出します。

> 既存の spec を直すときは、公開の後の改名は項目の削除と追加になり、既存のデータを移せません（6.2 の `not_allowed`）。公開の前に直してください。
>
> **出力の名前（DS-12 6 章）**: データの出力ではフォームごとにデータセットを作ります。繰り返さない項目グループはまとめてフォーム OID の名前、繰り返す項目グループは 1 つずつ「フォーム OID の先頭 6 文字 + `R` + 順番」（例: `AE` の繰り返す行は `AER1`。繰り返す項目グループだけが 1 つのフォームはフォーム OID のまま）になります。spec_lint は次をエラーにします。
> - 項目 OID が出力の固定の列名（`STUDYID`、`SITEID`、`SUBJID`、`EXCLFL`、`VISIT`、`VISITNUM`、`VISITREP`、`IGSEQ`、`NOTDONE`、カットオフの出力で足す `CUTONGO`、`CUTITEMS`、入力中のデータを含めた出力で足す `FORMSTAT`）と同じ
> - データセット名が 8 文字を超える（フォーム OID が 6 文字以上なら、繰り返す項目グループは 9 個まで）、症例のデータセット名 `SUBJECTS` と同じ、ほかのデータセット名と重なる（例: フォーム `AER1` と、フォーム `AE` の繰り返す行）
> - コードリストから作る SAS のフォーマット名（`CL` + `CL.` を除いた OID、数字で終われば `F`。文字のコードは先頭に `$`）が 32 文字を超える
> - コードリストの OID が `CL.ARM`（割付の群のコードリスト。EDC が `randomization.arms`（群ごとの割付は 1 段目のすべての割付の群と決まった群）から自動で作るため予約。2026-12-17）。再割付の段ごとの `CL.ARM2`〜`CL.ARM5` も予約（9.2）
>
> YAML 1.1 では `Yes`、`No`、`On`、`Off` が真偽値として読まれます。コードやラベルにこれらを使う場合は、必ず引用符で囲んでください（例: `en: "Yes"`）。

## 5. 各要素の書き方

### 5.1 study

```yaml
study:
  oid: EXAMPLE-001
  regulatory_category: gcp        # gcp / non_gcp（レジストリ等）
  blinding: double_blind          # open / single_blind / double_blind
  languages: [ja, en]             # ja は必須
  retention_years: 25             # 1〜25
  subjects:
    registration: after_consent   # after_consent（同意取得後に登録）/ after_eligibility（適格性の確認後に登録）
    withdrawal_data: retain       # 同意撤回前のデータ: retain（使う）/ exclude（解析・AI 提供から除外の印）
    consent_date: IC.DSSTDAT      # 同意取得日の項目（症例の詳細に出すだけ）
    treatment_end: DSEOT.DSSTDAT  # 治療終了日の項目（入力完了で「治療終了（観察中）」）
    observation_end:              # 観察終了のフォーム（入力完了で「完了」か「中止」）
      date: DSEOS.DSSTDAT         # 観察終了日
      reason: DSEOS.DSDECOD       # 終了理由
      completed: [COMPLETED]      # 完了とする終了理由のコード（ほかは中止）
      withdrawal_date: DSEOS.DSWDDAT  # 同意撤回日（任意。中止のときだけ）
  visit_schedule:
    entry_grace_days: 14          # 入力の猶予日数（許容範囲の終わりから入力期限まで。既定 14、0〜90）
  ai:
    enabled: true                 # false にすると、この試験の臨床データを AI（MCP）に渡さない
    reference_date: SYS.RANDDT    # AI に渡す日付を相対日（Day 表記）に変換する起点（Day 1）
    reference_fallback: IC.DSSTDAT  # 起点が未確定の症例（割付前など）で代わりに使う起点
  signatures:                     # 責任医師の電子署名（省略時: gcp は症例単位で使う、non_gcp は使わない）
    level: subject                # subject（症例ごと）/ form（forms のフォームごと）
  sdv:                            # SDV（省略時: gcp は使う、non_gcp は使わない）
    full_first_subjects: 3        # 各施設の最初の 3 例は全項目が対象（既定 0）
```

`protocol`（必須。DS-03 9 章）: `number`（試験番号）・`version`（プロトコルの版。EDC に登録した原本の版）・`title`・`date` と、任意の `sha256`。
- `sha256`: spec を作った**本文の原本の SHA-256**（64 桁の 16 進の小文字）。Claude Code は MCP の `protocol_get` で登録済みの原本を落として CRF を作り、返された `version` と本文の `sha256` をここに書きます（2026-12-14。DS-03 決定 16）。書けば、EDC はその版の使用可の原本に同じ SHA-256 があることを確かめます（取り込みの警告・公開の申請の前提条件）。原本を登録し直したときは、新しい原本で確かめて書き直します。

`subjects`（省略可。DS-05 3 章、4 章、7 章）:
- `registration`: EDC に症例を登録する時点。`after_consent`（既定）は同意取得後すぐに登録し、スクリーニング中の状態でデータを入れ、適格性の確認で組み入れます（スクリーニング脱落も EDC に残る）。`after_eligibility` は適格と判定した症例だけを登録し、登録した時点で組み入れになります。どちらも登録した日が `SYS.ENRLDT` です。
- `withdrawal_data`: 同意撤回した症例の、撤回前のデータの扱い。`retain`（既定）は使い、`exclude` は解析用の出力と AI への提供から除外する印を付けます（データは消さない）。
- **症例の日付（2026-12-14。DS-05 4.2）:** 同意取得日・治療終了日・観察終了日・同意撤回日は CRF のフォームが原本で、EDC に二重に入れません。どれも date 型（終了理由は single_choice）の、繰り返さない項目グループの項目で、そのフォームは繰り返さない 1 つの Visit（`log`・`unscheduled` 以外）だけで使います（lint が確かめる）。値は**入力完了のフォームのもの**だけを使います。
  - `consent_date`: 同意取得日の項目。症例の詳細の「症例の情報」に読み取り専用で出します（状態は変えない）。
  - `treatment_end`: 治療終了日の項目。このフォームを入力完了にすると状態が「治療終了（観察中）」になり、入力完了を取り消すと元の状態（割付済み・組み入れ）に戻ります。値を直すと治療終了日も変わります。割付のある試験では、割付の後に反映します。
  - `observation_end`: 観察終了のフォーム。入力完了にすると、終了理由（`reason`）が `completed` のコードなら「完了」、ほかは「中止」になり、観察終了日（`date`）が入ります。中止で `withdrawal_date`（同意撤回日）に値があれば同意撤回を記録します（`withdrawal_data` の扱いが写る）。これを書いた試験では、画面から完了・中止にはできません（スクリーニング脱落は今のとおり画面で選ぶ）。書かない試験は、完了・中止と観察終了日を画面で入れます。
  - 日付は登録日より前・未来にできず、治療終了日は割付日より前、観察終了日は治療終了日より前にできません。合わないときはフォームの入力完了・修正が断られます。

`ai.enabled`（省略時 `true`）: `false` の試験では、臨床データを AI に返す MCP のツール（`subject_list`・`form_data_get`・`data_listing`・`deviation_list` など、権限 `data.read_ai` のもの）を使えません（`PERMISSION_DENIED`）。試験定義・施設・UAT のツールは使えます。値は今の版（UAT は最新の UAT 版、本番は最新の公開版）で決まります（DS-08 16 章 No.4、2026-12-08）。

`reference_date` と `reference_fallback` には、システム値（`SYS.RANDDT` 割付日 / `SYS.RANDDT2`… n 段目の割付日（9.2） / `SYS.ENRLDT` 登録日）か date 型の項目を書きます。
- **省略時の既定:** `randomization`（又は `randomizations`）がある試験は `SYS.RANDDT`、ない試験（レジストリ等）は `SYS.ENRLDT`。
- 割付のある試験で割付日以外を起点にすると、Visit ウィンドウの Day とずれるため lint が警告します。
- 起点が割付日の場合、割付前の症例（スクリーニング脱落など）には割付日がありません。`reference_fallback`（同意取得日の項目など）を書いてください。書かないと lint が警告し、その症例の日付は AI に渡りません。
- MCP は症例ごとに、どちらの起点を使ったか（`day_basis`）を返します。

`visit_schedule`（省略可。DS-05 7.2。2026-12-15）:
- `entry_grace_days`: 入力の猶予日数（0〜90、省略時 14）。Visit の許容範囲の終わり + この日数が入力期限で、過ぎてもその回のフォームがすべて入力完了でなければ「期限切れ」の印になり、週 1 回のまとめメール（施設のデータ入力の人と責任医師へ件数だけ）で知らせます。許容範囲の終わりから入力期限までは「入力待ち」です。公開後に変えても、予定の印とメールが変わるだけです（分類 `relabel`）。

`signatures`・`sdv`（省略可。DS-10 3 章、5 章）:
- `signatures.enabled`・`sdv.enabled`: 省略時は `regulatory_category` で決まります（`gcp` は使う、`non_gcp` は使わない）。GCP の試験で `false` と書くと lint が警告します。
- `signatures.level`: `subject`（既定）は症例の全フォームが入力完了になった後に症例ごとに 1 回、`form` は `forms` に挙げたフォーム（例: `[AE, DSEOT]`）ごとに署名します。`form` のときは `forms` が必須で、`subject` のときは書きません。署名の後に値が変わると署名は自動で無効になり、再署名が必要になります。
- SDV の対象は、フォームの `sdv: true`（全項目）、項目の `sdv: true`、各施設で登録順に最初の `full_first_subjects` 例（テスト症例を除く）の全項目です。SDV を使う設定なのに対象がないと lint が警告します。値が修正されると、その項目だけ SDV 未了に戻ります。

### 5.2 events（Visit と SoA）

- `type`: `scheduled`（規定 Visit）、`unscheduled`、`log`（AE・CM など Visit に属さない記録）、`follow_up`
- `window`: 起点の日付（`anchor`）からの目標日（`target_day`）と許容幅（`minus` / `plus`）
  - `anchor`（2026-12-15。DS-05 7.2）: 起点の日付（Day 1）。`SYS.RANDDT`（割付日。`randomization` のある試験だけ）・`SYS.RANDDT2`…（n 段目の割付日。その段の割付のある試験だけ。9.2）・`SYS.ENRLDT`（登録日）か、date 型の項目（`FORM.ITEM`。例: 治療終了日 `DSEOT.DSSTDAT` を起点にした追跡調査）。Visit ごとに選べる。項目は、繰り返さない 1 つの Visit（`log`・`unscheduled` を除く）のフォームの、繰り返さない項目グループの date 型の項目にする（違えば lint エラー。その Visit 自身のフォームの項目は警告）。項目の値は一時保存の値でも使う。**前の書き方 `anchor: RAND`（割付の Visit の OID）は `anchor: SYS.RANDDT` に直す**（Visit の OID は lint エラー）
  - `target_day` は試験日（Day 1 が起点で **Day 0 はない**）。4 週目なら Day 29、スクリーニング（Day -28〜-1）なら `target_day: -14, minus: 14, plus: 13`
  - 繰り返しイベントは `interval_days` で間隔を書く。n 回目の予定日 = `target_day + (n − 1) × interval_days`（例: 8 週ごとの腫瘍評価は `target_day: 57, interval_days: 56`）
  - Day 1 当日に行う Visit は `{anchor: SYS.RANDDT, target_day: 1}`（許容幅 0）と書く
  - EDC は `window` から、症例ごとに Visit の予定日・許容範囲・入力期限（許容範囲の終わり + `study.visit_schedule.entry_grace_days`）を出し、症例一覧と症例の詳細に「もうすぐ」（許容範囲の 7 日前から）・「実施できる」・「入力待ち」・「期限切れ」・「予定日未定」（起点の日がまだない）の印を出す（DS-05 7.2）。`scheduled` の Visit は、治療終了日の後に許容範囲が始まる回を出さない（追跡調査は `follow_up` にする）
  - ウィンドウを書かないイベント（治療終了時、log）は、Visit ウィンドウのチェックと予定の対象外になる
- `forms`: その Visit で使うフォーム。**全イベントの forms を並べたものがそのまま SoA になる**（CRF 見本の「Visit × フォーム表」）
  - 並びは、症例の画面のその Visit のフォームの順（入力する順に書く）。EDC の画面編集（版の詳細の概要のタブの Visit の「編集」）でも並べ替えられます（足す・消す・使用終了は YAML か Claude Code。2026-12-18。DS-03 決定 22）。並べ替えは表示の変更（`relabel`）で、データの移行はありません。
  - 省けない。空（`forms: []`）にできるのは**割付の Visit（`randomization.trigger_event`。群ごとの割付は各割付の `trigger_event`）だけ**（2026-12-15。DS-03 決定 19）。割付のときに入力するフォームがなく、割付だけを行う Visit に使う。ほかの Visit や割付のない試験で空にすると lint エラー（フォームの書き忘れを捕まえるため）。症例一覧のバッジは割付の前は「割付待ち」、割付の後は「完了」になる。割付の因子と適格性のフォームは、割付の Visit にフォームがなければその症例の最も新しい記録を使う（9 章）
- `repeating` と `max_repeats`: 追跡調査など、同じ Visit を繰り返す場合に使う
- **`log` の Visit のフォーム（2026-12-15。DS-05 決定 12）:** 行（1 事象。有害事象なら 1 事象分）ごとに一時保存・入力完了にするため、**繰り返しの項目グループ（`repeating: true`）1 つだけ**で作ります（ほかの項目グループを置くと lint エラー）。事象ごとに決める項目（重篤の判定基準など）はその行の項目にし、`show_if` で行の中の値に合わせて出します。「有害事象の有無」のような繰り返さない項目は置かず、行がないことを「なし」とみなします。フォームの入力完了は、すべての行が入力完了のとき（EDC が行から決める）です
- `allow_after_end`: 症例の終了（完了・中止・スクリーニング脱落）の後に新しく開けるイベントか。省略時は `follow_up`・`log` が true、それ以外は false。**治療終了時・中止時の Visit には `true` を書く**。終了後に false のイベントを開くには、施設が「終了日以前に実施した Visit」であることを確認する。同意撤回の症例では `follow_up` を開けない（DS-05 7 章）

### 5.3 forms / item_groups / items

| 項目の属性 | 説明 |
|---|---|
| `data_type` | `text`（`length` 必須）、`integer`、`float`、`date`、`partial_date`、`datetime`、`time`、`single_choice` / `multi_choice`（`codelist` 必須） |
| `allow_unknown` | `partial_date` の項目で許す不明の範囲。`day`（日だけ不明。`2027-03-UN`）か `month_day`（月と日も不明。`2027-UN-UN`）。**省略時は `day`**。開始の年だけ分かる既往歴・前からの併用薬などに `month_day` を書く。`partial_date` 以外に書くと lint エラー。EDC の入力画面は文字の欄とカレンダー（カレンダーの下の「日は不明」「月日は不明」）で入力する |
| `range` | **ハードレンジ**（範囲外は保存できない）。想定範囲の確認（ソフトレンジ）は `edit_checks` で書く |
| `required` | 必須項目。CRF 見本では赤い `*` で表示 |
| `show_if` | 条件付き表示（EC-DSL）。CRF 見本に条件を併記 |
| `derivation` | 自動計算（EC-DSL）。入力欄の代わりに「自動計算」と表示 |
| `control` | `auto` / `text` / `textarea` / `radio` / `dropdown` / `checkbox`（single_choice で checkbox を指定すると、1 番目の選択肢を「チェック = その値」とする） |
| `identifiable` | 個人を特定しうる項目。true の場合、`ai_exposure` を `pass` にはできない |
| `ai_exposure` | MCP で AI に渡すときの扱い（6 章） |
| `source` | プロトコル上の出典（版・章節）。URS-PRT-003 のトレーサビリティ |
| `origin` | `ai` / `human`。`ai` の要素は、レビューを記録するまで適用できない。項目に書かない場合はフォームの値を継承する |
| `sdv` | `true` なら SDV の対象（5.1 の `sdv`）。フォームに書くとそのフォームの全項目が対象 |
| `cutoff_date` | データの出力の**カットオフの基準の日付**（5.3.1）。日付の項目（`date`・`partial_date`・`datetime`）だけ。`true` はデータセットの基準の日付（データセットに 1 つまで）、`{items: [HEIGHT]}` は自分と並べた項目に対応する日付 |
| `cutoff_end` | カットオフの**終了の日付**（5.3.1）。日付の項目だけ。`true` か `{set: {AEONGO: "Y"}}`（置き換える同じデータセットの項目と値） |

項目グループの属性:
- `repeating: true`: ログ形式（AE・CM など）。`log` の Visit のフォームは、この項目グループ 1 つだけ（5.2）
- `layout`: `vertical`（縦型）又は `table`（表型）。CRF 見本・aCRF の描画形式になる（EDC の入力画面・プレビューは、どちらでも項目を縦に並べる）
- `sample_rows`: 表型の場合に、見本で描画する空行の数
- `summary_items`: 繰り返す項目グループで、EDC の入力画面の行をたたんだときに 1 行の要約に出す項目の OID（1〜5 個。例 `[AETERM, AESTDAT, AETOXGR]`）。書かなければ使用終了でない初めの 3 項目。その項目グループにない OID は lint エラー、繰り返さない項目グループに書くと lint の警告。変えても入力済みのデータには影響しない（表示だけの変更）

### 5.3.1 カットオフ（`cutoff_date`・`cutoff_end`。DS-12 決定 24）

EDC のデータの出力でカットオフ日を指定すると、**臨床の日付**で行・値を選びます（DB の値は変えません）。どの日付で切るかを項目の属性で書きます。

```yaml
- oid: AESTDAT
  data_type: partial_date
  cutoff_date: true          # データセットの基準の日付（発現日がカットオフより後の行は出さない）
- oid: AEENDAT
  data_type: partial_date
  cutoff_end:                # 転帰日がカットオフより後なら、出力で空にして継続中の印（CUTONGO）を付け、
    set: {AEONGO: "Y"}       # 継続中 = はい に置き換える
- oid: HTDAT                 # 同じデータセットに日付が 2 つ以上あるときは、対応する項目を並べる
  data_type: date
  cutoff_date: {items: [HEIGHT]}
```

- データセット（6.1。フォームの繰り返さない部分か、繰り返す項目グループ）ごとに、項目に対応する日付で切ります。`cutoff_date: {items: [...]}` の日付は自分と並べた項目に、`cutoff_date: true` の日付はそれ以外の項目に対応します。日付がカットオフより後の値は空にし、行の値がすべて後なら行ごと外します。
- 基準の日付のないデータセット（患者背景・適格性など）は、同じ Visit（回）の繰り返さないデータセットの基準の日付のうち**いちばん早い日**で切ります。日付がなければ含めて、件数を manifest の警告に残します。部分日付は最も早い日で比べます。
- `cutoff_end` の日付がカットオフより後なら、空にして `CUTONGO = Y` を付け、`set` の項目を置き換えます（値は選択肢ならコード）。
- lint の検査: 日付の項目だけ、`cutoff_date: true` はデータセットに 1 つまで、`items`・`set` の項目は同じデータセットの中、`items` に別の基準の日付・自分は書けない、1 つの項目が 2 つの `items` に入らない、`set` に自動計算・日付・時刻の項目は書けない、`set` の値は選択肢のコード・整数・数・桁数に合う。
- EDC の画面編集（版の詳細のフォームのタブ）では日付の項目に「カットオフの基準の日付」のチェックだけを付け外しできます（`true`）。`items`・`cutoff_end` は Claude Code（MCP の spec_plan / spec_apply）か YAML の取り込みで書きます。変えても入力済みのデータには影響しません（差分の分類は relabel）。

### 5.4 使用終了（retired）: 公開後に要素をやめるとき

公開した版を更新するとき（プロトコル改訂など）は、入力済みのデータがありうるため、**項目・選択肢・フォーム・Visit を削除せず、`retired` を付けて使用終了にします**（基本設計書 2.4）。データ型の変更、繰り返しの有無の変更、項目の別フォームへの移動も同じで、新しい OID の要素を作り、古い要素を使用終了にします。

```yaml
- oid: AEIRR
  label: {ja: インフュージョンリアクション, en: Infusion Related Reaction}
  data_type: single_choice
  codelist: CL.NY
  sdtm: [{domain: SUPPAE, variable: QVAL, qnam: AEIRR}]
  retired:
    protocol_version: "2.0"          # 根拠となったプロトコルの版（任意）
    reason: {ja: 有害事象名で収集するため廃止, en: Collected as an AE term}   # 理由（必須）
    replaced_by: AEIRR2              # 後継（任意）
```

| 付ける場所 | `replaced_by` に書くもの |
|---|---|
| 項目（`items[]`） | 同じフォームの項目 OID。別のフォームなら `FORM.ITEM` |
| 選択肢（`codelists[].items[]`） | 同じコードリストのコード |
| フォーム（`forms[]`） | フォーム OID。フォームを使用終了にすると、中の項目もすべて使用終了とみなす |
| Visit（`events[]`） | イベント OID |
| Visit の使うフォーム（`events[].forms[]` の要素） | フォーム OID。要素を `{form: <フォーム OID>, retired: {…}}` と書くと、**その Visit だけ**で使用終了になる（下の例） |

項目グループには付けません（中の項目をすべて使用終了にすれば、CRF 見本ではグループごと省かれます）。

プロトコル改訂で、ある Visit の評価だけをやめるとき（他の Visit では続ける）は、その Visit の `forms[]` の要素を書き換えます（DS-03 6.2。分類は `retire`）。

```yaml
- oid: W4
  forms:
    - VS
    - form: ECOG                      # W4 の ECOG だけやめる（SCR・EOT では続ける）
      retired:
        protocol_version: "2.0"
        reason: {ja: W4 の PS 評価を廃止, en: PS assessment at Week 4 removed}
```

EDC はその Visit で新しく ECOG を作れなくなり（入力済みのフォームは残る）、KRI の未入力の数にも数えません。CRF 見本ではその Visit から省き、aCRF では「使用 Visit」に「W4（使用終了）」と出します。CRF 仕様書の SoA は「●（使用終了）」です。

**EDC と出力での扱い:**
- **EDC:** 新規入力の画面では表示しません。入力済みの値は表示・エクスポート・監査証跡に残ります。
- **CRF 見本:** 省きます（施設が今入力するものだけを載せる）。項目番号は詰めて振り直します。1 フォームだけの見本で使用終了のフォームを指定すると、エラーになります。
- **aCRF:** 提出データに値が含まれるため残します。灰色で表示し、「使用終了（プロトコル v2.0 以降 / 後継: AEIRR2 / 理由）」と注記します。SDTM 注釈は通常の色のままです。aCRF は使用終了の項目を含めて番号を振るため、CRF 見本と項目番号がずれることがあります。
- **CRF 仕様書（Excel）:** イベント・フォーム一覧・項目定義・コードリストの各シートの「使用終了」列に注記が出ます。

**lint の検査:**

| 区分 | 内容 |
|---|---|
| エラー | `reason` がない。`replaced_by` が自分自身・存在しない。使用中の項目のコードリストで、すべての選択肢が使用終了。割付因子・適格性フォーム・割付イベントが使用終了。適格性フォームが割付イベントで（Visit ごとに）使用終了。同じフォームが Visit の `forms[]` に 2 回ある |
| 警告 | 後継も使用終了。使用終了の項目に `required: true`。使用中のフォーム・Visit の中身がすべて使用終了（フォーム・Visit ごと使用終了にする。Visit ごとの使用終了も数える）。フォームごと使用終了なのに Visit でも使用終了（要らない）。有効なエディットチェックの `target` や式、使用中の項目の `show_if`・`derivation`、AI の起点（`study.ai`）が使用終了の項目を参照。ウィンドウの起点が使用終了の Visit |

使用終了にしたあと、元に戻す（`retired` を外す）ことはできます。ただし、使用終了だった期間に入力されなかった値は、空欄のままになります。

## 6. AI に渡すデータの扱い（ai_exposure）

| 値 | 扱い | 省略時の既定 |
|---|---|---|
| `relative_date` | `study.ai.reference_date` を起点とした相対日（Day 表記）に変換 | date / partial_date / datetime |
| `redact` | 自由記載を秘匿化（「[記載あり]」のみ返す） | text |
| `mask` | 値を返さない | `identifiable: true` の項目（推奨） |
| `pass` | そのまま返す。自由記載は日付・電話・6 桁以上の番号・メールを伏せ字にして返す | 上記以外（数値・選択肢） |

- 医学用語・コードの自由記載（有害事象名、薬剤名、使用理由、疾患名、部位の詳細、病変 ID など）は `pass` にしてください。AI がクエリの下書きで内容の整合を見られるようにするためです。
- 中止理由の詳細やコメントなど、患者の事情や氏名が書かれうる文章は既定（`redact`）のままにします。伏せ字は氏名を検出できません。
- 日付項目（date / partial_date / datetime）は `pass` にできません（lint エラー）。

盲検試験では、割付群はこの設定にかかわらず常に除外します（URS-RND-008）。

## 7. aCRF の注釈（sdtm）

EDC が画面から出す aCRF は、項目に CDASH の変数名（`cdash`、なければ項目の OID）を、フォームに出力のデータセット名を注釈するもので、`sdtm` は使いません（URS v0.5 の URS-CRF-011。SDTM の周りは EDC の外にした。2026-12-13）。この章の `sdtm` の注釈は、SDTM の側（EDC の外）で使う SDTM の aCRF（`spec/tools/crf_render.py --mode acrf`）と CRF 仕様書（`spec_to_xlsx.py`）のためのものです。

| パターン | 書き方 | aCRF での表示 |
|---|---|---|
| 単純な対応 | `{domain: AE, variable: AESTDTC}` | `AESTDTC` |
| 縦持ち（when） | `{domain: VS, variable: VSORRES, when: "VSTESTCD = SYSBP"}` | `VSORRES when VSTESTCD = SYSBP` |
| 複数ドメイン | 配列に並べる | `DSSTDTC when ...`、`DM.RFICDTC` |
| 固定値（印字された単位など） | `{domain: LB, variable: LBORRES, when: "LBTESTCD = HGB", fixed: {LBORRESU: "g/dL"}}` | `LBORRES when LBTESTCD = HGB` と `LBORRESU = g/dL` の 2 つの箱 |
| SUPP-- | `{domain: SUPPAE, variable: QVAL, qnam: AEIRR}` | `AEIRR in SUPPAE` |
| 提出しない | `not_submitted: true`（`sdtm` と同時には書けない） | `[NOT SUBMITTED]` |

- フォームの `domains` に書いた順に、CDISC MSG 推奨の背景色（水色 → 黄 → 緑 → 橙）で色分けします。
- フォーム上部には「VS = Vital Signs」のようなドメインの箱を表示します。
- `fixed` には、CRF で入力せず値が決まっている変数を「変数名: 提出値」で書きます。主に印字された単位（`--ORRESU`、`EXDOSU`）に使います。値は CDISC CT の提出値（例: `10^3/uL`）とし、CRF に表示する単位（`unit`、例: `×10³/μL`）とは別に書きます。`when` には単位を書きません。
- spec_lint は、単位（`unit`）を持つ `--ORRES` 項目に `--ORRESU` の `fixed` がない場合と、`when` に単位が書かれている場合に警告します。
- 選択肢には、コードリストの提出値（`submission_value`、省略時は `code`）を箱で併記します。

## 8. EC-DSL（エディットチェック・表示条件・自動計算の式言語）

### 8.1 文法（EBNF）

```ebnf
expr     = or_expr ;
or_expr  = and_expr { "or" and_expr } ;
and_expr = not_expr { "and" not_expr } ;
not_expr = "not" not_expr | cmp ;
cmp      = add [ ( "==" | "!=" | "<" | "<=" | ">" | ">=" | "in" ) add ] ;
add      = mul { ( "+" | "-" ) mul } ;
mul      = unary { ( "*" | "/" ) unary } ;
unary    = "-" unary | primary ;
primary  = NUMBER | STRING | "null" | "true" | "false"
         | REF | FUNC "(" [ arg { "," arg } ] ")" | "(" arg ")" | "[" [ expr { "," expr } ] "]" ;
arg      = expr [ "where" expr ] ;                (* where の左側は繰り返し項目の REF に限る *)
REF      = FORM "." ITEM [ "@" EVENT ] ;          (* 例: VS.WEIGHT@SCR *)
STRING   = "'" ... "'" ;                          (* 例: 'Y' *)
```

### 8.2 関数

| 関数 | 説明 |
|---|---|
| `is_blank(x)` / `is_present(x)` | 空欄かどうか（結果は常に真か偽） |
| `count(x)` | 繰り返し項目の件数（行数）。`count(x where 条件)` で条件に合う行だけ数える |
| `sum(x)` | 繰り返し項目の合計（例: RECIST の長径和 `sum(TR.LDIAM)`）。1 件でも未入力があれば不明 |
| `max_freq(x)` | 同じ値が何行あるかの最大（空欄は除く）。例: 1 臓器あたりの標的病変数 `max_freq(TU.TULOC where TU.TUCLASS == 'TARGET')` |
| `is_unique(x)` | 値の重複がないか（空欄は除く）。例: 病変 ID の重複 `is_unique(TU.TULNKID)` |
| `this(x)` | **評価中の行**の x の値。`where` の条件の中でだけ使え、同じグループの「他の行」と比べるときに使う（8.2.2） |
| `abs(x)`、`round(x, n)`、`pow(x, y)` | 数値計算 |
| `days_between(a, b)` | b − a の日数（どちらかが部分日付なら不明） |
| `age(birth, ref)` | 満年齢。生年月日が部分日付でも年齢が確定すれば値を返す |
| `study_day(date, day1)` | 試験日（SDTM の --DY と同じ。Day 1 が起点で Day 0 はない）。例: `study_day(VS.VSDAT, SYS.RANDDT)` |
| `in_window(date)` | **評価中の Visit** のウィンドウ（`events[].window`）内か。Day 1 = その Visit の起点（`window.anchor`。割付日・登録日・日付の項目）。ウィンドウのない Visit、起点の日がまだない（割付前など）、日付が空欄なら不明 |

`today()` のように実行のたびに結果が変わる関数は、再現性を確保するため用意していません。

**システム値:** CRF の項目ではなく EDC が保持する読み取り専用の値を、`SYS.<名前>` で参照できます。

| システム値 | 内容 |
|---|---|
| `SYS.RANDDT` | 割付日（割付モジュールが記録。Day 1）。`randomization`（又は `randomizations`）がない試験では使えない。日付だけで、割付群は含まない。群ごとの割付では割付のない群の症例は空 |
| `SYS.RANDDT2`〜`SYS.RANDDT5` | n 段目の割付日（同じ症例の再割付。9.2）。その段の割付のある試験だけで使える。その段を割り付けていない症例は空 |
| `SYS.ENRLDT` | 登録日（症例登録時に EDC が記録）。すべての試験で使える |

### 8.2.1 Visit ウィンドウのチェック

フォームの評価日ごとに 1 本書きます。ウィンドウの値（Day 29±3 など）は `events[].window` から取るため、チェックには数字を書きません。

```yaml
- oid: EC.VW.002
  category: visit_window
  target: VS.VSDAT
  assert: "in_window(VS.VSDAT)"
  message: {ja: 測定日が Visit ウィンドウ外です。日付をご確認ください。正しい場合はそのままクエリを閉じてください（逸脱として記録します）。}
  deviation: true          # データを変更せずにクエリを閉じたら、逸脱一覧に載せる
  tests:
    - {event: W4, data: {SYS.RANDDT: "2027-01-10", VS.VSDAT: "2027-02-07"}, expect: pass}   # Day 29
    - {event: W4, data: {SYS.RANDDT: "2027-01-10", VS.VSDAT: "2027-02-14"}, expect: fail}   # Day 36
    - {event: TA, repeat: 2, data: {SYS.RANDDT: "2027-01-10", TR.TRDAT: "2027-05-02"}, expect: pass}   # 繰り返しの 2 回目
```

- 割付前に入力されたスクリーニングのデータは、入力時は判定不能（skip）です。割付後のバッチ実行で判定されます。
- 起点が日付の項目の Visit（例: 治療終了日を起点にした追跡調査）では、テストの `data` に起点の項目の値を書きます（例: `{event: FU, data: {DSEOT.DSSTDAT: "2027-06-01", SURV.SSDAT: "2027-08-24"}, expect: pass}`）。EDC は起点の項目を直すと、そのチェックを評価し直します。
- 評価エンジン（Rails）は、フォームを評価するときに「どの Visit の何回目か」を評価コンテキストとして渡します。参照実装では、テストケースの `event` / `repeat` がこれに当たります。

### 8.2.2 繰り返し項目と行をまたぐチェック

繰り返しグループ（`repeating: true`）の項目は、書く場所によって意味が変わります。

| 書く場所 | 意味 | 例 |
|---|---|---|
| チェックの `target` と同じグループの項目を、関数の外で使う | **評価中の行の値**（チェックは行ごとに評価される） | `EX.EXENDAT >= EX.EXSTDAT` |
| 集計関数（`count`、`sum`、`max_freq`、`is_unique`）の引数、`in` の右側 | **全行の値のリスト** | `count(AE.AETERM) >= 1` |
| `x where 条件` | **条件が真の行だけ**の値のリスト。条件の中で `x` と同じグループの項目は**その行の値**、それ以外は評価中の文脈の値 | `count(AE.AETERM where AE.AETOXGR >= 3 and AE.AESTDAT <= EX.EXSTDAT)` |

- `where` は関数の引数か括弧の中だけで使えます。左側は繰り返し項目の参照に限ります。
- 条件の中の同じグループの項目は、左側のイベント指定（`@SCR` など）を引き継ぎます。条件側に別のイベントを書くとエラーです。
  - 例: `TR.TRLNKID in (TU.TULNKID@SCR where TU.TUCLASS == 'TARGET')` … TU.TUCLASS も SCR の値
- 同じフォームの**別の繰り返しグループ**の項目は、行を対応づけられないため条件に書けません（spec_lint がエラーにします）。
- どれかの行で条件が判定不能（空欄、部分日付）なら、絞り込みの結果全体が不明になり、クエリは出ません。
- グループ全体についてのチェック（個数・重複など）は、`target` を**同じフォームの繰り返しでない項目**（評価日など）にします。行ごとに同じクエリが並ぶのを避けるためです。
- テストケースでは、同じグループの項目を**同じ長さのリスト**で与えます。i 番目の要素どうしが同じ行です。

**同じグループの行どうしの比較（`this()`）**

`where` の条件の中では、左側と同じグループの項目は「絞り込み中の行の値」になります。評価中の行（クエリを付ける行）の値は `this(x)` で参照します。

```yaml
- oid: EC.AE.006            # 同じ AE 名で期間が重なる「他の」記録がない
  target: AE.AETERM
  assert: "count(AE.AETERM where AE.AETERM == this(AE.AETERM) and (this(AE.AEONGO) == 'Y' or AE.AESTDAT <= this(AE.AEENDAT)) and (AE.AEONGO == 'Y' or AE.AEENDAT >= this(AE.AESTDAT))) == 0"
  tests:
    - {row: 2, data: {AE.AETERM: ["悪心", "悪心"], AE.AESTDAT: ["2027-01-05", "2027-01-08"], AE.AEENDAT: ["2027-01-10", "2027-01-12"], AE.AEONGO: ["N", "N"]}, expect: fail}
```

- `this()` を含む `where` が target と同じグループを絞り込むときは、**評価中の行自身を自動的に除きます**（「他の行」との比較になる）。
- `this(x)` の x は、target と同じ繰り返しグループの項目に限ります。target は繰り返し項目にします。
- テストケースには、評価する行を `row`（1 始まり）で指定し、データは全行のリストで与えます。`row` を指定した場合、関数の外の参照（`EX.EXENDAT >= EX.EXSTDAT` など）もその行の値になります。
- クエリは、条件に当たった行それぞれに付きます（重複なら 2 行とも）。

**別のフォームの参照（EDC での評価）:** `@` のない参照は、評価中の Visit にそのフォームがあればその値を使います。なければ、そのフォームを使うイベントが 1 つだけで繰り返しでないとき（同意・背景・有害事象のログなど）その値を使い、それ以外は不明（skip）になります。値が決まらない参照は `spec_lint.py` が警告するので、`VS.WEIGHT@SCR` のようにイベントを書いてください（詳細設計 DS-06 4.2）。

### 8.3 評価の規則（三値論理）

- 参照先が空欄のときは「不明（null）」になり、比較・計算の結果も不明になります。`and` / `or` はクリーネの三値論理に従います（`false and 不明 = false`）。
- `condition` が真のときだけ `assert` を評価し、`assert` が**偽のときにクエリを発行**します。どちらかが不明ならクエリは出しません（テストでは `skip`）。
- 部分日付（`2026`、`2026-11`、`2026-UN-UN`）同士は、**共通する精度で**比較します。
  - 例: `2026-10` < `2026-11-20` → 判定できる（月の時点で前）
  - 例: `2026-12` と `2026-12-05` → 判定できない（不明）

### 8.3.1 値の型（2026-12-04。Python 版と Ruby 版で同じ規則）

| 対象 | 規則 |
|---|---|
| 計算（`+ - * /`・符号）と `abs`・`round`・`pow`・`sum` | **数値だけ**。文字列・真偽値・リストは誤り（spec_lint のテストでエラー。EDC では評価の誤りとして記録）。整数どうしの `+ - *` は正確な整数、`/` は常に小数（`4 / 2` は `2.0`） |
| 値が決まらない計算 | 不明（クエリは出ない）。0 での割り算、`pow` の 0 の負の累乗・負の数の小数乗、**桁あふれ**（浮動小数点数の範囲を超える結果、小数にできない大きな整数と小数の計算） |
| `round(x, n)` | 2 進の値をそのまま偶数への丸めで n 桁にする（`round(2.675, 2)` は `2.67`、`round(0.125, 2)` は `0.12`）。n は小数点以下を切り捨てた整数。整数を n ≥ 0 で丸めると整数のまま |
| `sum(x)` | 整数だけなら正確な整数の和、小数を含めば**正確に丸めた和**（足す順番で結果が変わらない。`0.1 + 0.2 + 0.3` は `0.6`） |
| 比較（`== != < <= > >=`） | 数値どうしは大きさ（`1 == 1.0`。真偽値は 1・0 として比べる）、文字列どうしは文字の順、日付の形の文字列どうしは 8.3 の部分日付の規則。**数値と文字列**は数値を文字列にして比べる（`DM.AGE == '45'` は 45 なら真。小数は `60.0`、`1e+16`、`1e-05` の表記）。リストとは比べられない（不明） |
| `in` | 右側は**リストだけ**（`[...]`、繰り返し項目、`where`）。文字列・数値は誤り。等しさは比較の `==` と違い、文字列と数値を区別する（`'1' in [1]` は偽） |
| 条件の真偽 | `condition` は真（`true`）のときだけ `assert` を評価する（`1` は真に数えない）。`assert` の偽は `false`・`0`・空の文字列・空のリスト |
| `max_freq`・`is_unique` | `1`・`1.0`・`true` は同じ値。リストの値は誤り |
| 日付 | 暦にない日付（`2027-02-30`）を `days_between`・`age` 以外の日付の関数に渡すと誤り（`days_between` も誤り）。グレゴリオ暦で数える（1582 年以前も） |
| 字句 | 空白・数字は半角だけ（全角の空白・数字は「不正な文字」） |

これらの規則の確認には、共通のテストケース（`spec/tests/ecdsl_cases.yaml`）と、ランダムな差分テストを使います（10 章）。

### 8.4 テストケース

```yaml
tests:
  - {name: 成人, data: {DM.AGE: 45}, expect: pass}
  - {name: 未成年, data: {DM.AGE: 17}, expect: fail}
  - {data: {VS.WEIGHT: 50.0, VS.WEIGHT@SCR: 60.0}, expect: fail}   # Visit 指定
  - {data: {IE.IEYN: "N", IE.IETESTCD: []}, expect: fail}         # 繰り返し項目は配列
  - {event: TA, repeat: 2, data: {SYS.RANDDT: "2027-01-10", TR.TRDAT: "2027-05-02"}, expect: pass}  # 評価する Visit
```

`in_window()` を使うチェックのテストには、`event`（と繰り返しイベントでは `repeat`）が必須です。`this()` を使うチェックのテストには `row`（評価する行）が必須です。

各チェックには、**pass と fail の両方**のテストケースを含めます（URS-EC-005）。`spec_lint.py` が実行して期待値と照合します。

## 9. 割付（randomization）

| method | 必須 | 割付の決め方 |
|---|---|---|
| `permuted_block` | `block_sizes` | 試験全体で 1 つの層。ブロックごとに割付比どおりになる |
| `stratified_block` | `block_sizes`、`factors` | 因子の水準の組み合わせ（層）ごとにブロックが進む |
| `minimization` | `factors`、`minimization.p_best` | Pocock–Simon 法。`imbalance` は `range`（既定）/ `variance` / `marginal_sum` |
| `list` | （なし） | 非盲検統計担当者が画面から登録した割付表の順に割り付ける。`factors` があれば層ごとの表 |

- `arms[].name`: 群の名前（文字列、又は `{ja, en}`）。割付群の出力（割付（非盲検）の画面の「出力」タブ。`ARM` の列）には日本語の欄（`ja`。文字列だけならその文字列）をそのまま書きます。英数字だけの名前（`Placebo` など）でもかまいません。キーオープンの後のデータの出力の `ARM` は、出力のラベルの言語の欄を使います（2026-12-17）。
- 群のコードリスト: EDC が `arms` から割付の群のコードリスト `CL.ARM`（割付群。コード = `code`、表示 = `name`）を自動で作り、版の詳細のコードリストのタブ・CRF 仕様書（Excel）のコードリストのシートの最後と、群の列のあるデータ・ダミーの出力（`CODELISTS.csv`、SAS の書式 `$CLARM`）に出します。`codelists` に同じ OID `CL.ARM` は書けません（2026-12-17）。
- `block_sizes`: 各サイズは割付比の合計の倍数（`spec_lint.py` で検査）。複数書くと、新しいブロックごとに等確率で選びます（可変ブロック）。`minimization` と `list` には書きません。
- `factors[].item`: **繰り返さないグループ**の項目、又は `SYS.SITE`（症例の施設。施設コードが水準）。ほかのシステム値は使えません。値は割付の Visit（`trigger_event`）のフォームから取り、そのフォームが入力完了でないと割り付けません。
- `factors[].levels`: 連続値などを区分する水準。single_choice の項目は、省略するとコードリストの各値が水準になります。水準の `code` に `|` は使えません（層の名前の区切り）。
- `levels[].condition` は EC-DSL のうち次の形だけ使えます。割付はこの条件を DB の中で評価するため、計算・関数・`or`・ほかの項目は使えません（`spec_lint.py` と DB の両方で検査）。
  - その因子の項目と定数の比較を `and` でつなぐ: `DM.AGE >= 40 and DM.AGE < 65`
  - その因子の項目の `in [定数, ...]`: `ECOG.ECOG101 in [1, 2]`、`DM.SEX in ['F']`
  - 数の定数と比べるとき、数として読めない値はどの水準にも合いません。値がどの水準にも合わない、又は 2 つ以上の水準に合うと割り付けません（FACTOR_LEVEL_UNDETERMINED）。
- `factors[].weight`: 最小化法での因子の重み（正の数、既定 1）
- `minimization.p_best`: 不均衡が最小になる群を選ぶ確率（0.5 を超え 1 以下）。1 なら決定論的（同点のときだけ乱数）
- **割付表・乱数シードはスキーマ上書けません**（`additionalProperties: false`。URS-RND-010）。`list` の割付表は非盲検統計担当者が画面から登録します。
- 本番で最初の割付の後に `randomization` を変えると、割付は止まります（RANDOMIZATION_DESIGN_CHANGED）。UAT では新しい設計の割付だけを数え直します。

### 9.1 群ごとの割付（randomizations。2026-12-17）

症例の群（コホート・パート）ごとに別の割付を書くときは、`randomization` の代わりに `randomizations` を書きます（一緒には書けません）。割付が 1 つなら今までどおり `randomization` です。

```yaml
randomizations:
  cohort_item: DM.DMCOHORT        # 群の項目。値のコードが群
  fixed_arms:                      # 割付のない群の決まった群（任意）
    - {cohort: A, code: XA, name: {ja: XY-123 群（パート A）, en: XY-123 (Part A)}}
  list:
    - id: RB                       # 割付の id（英大文字で始まる 8 文字まで）
      cohorts: [B]                 # この割付で割り付ける群
      method: minimization         # ここから下は randomization と同じ書き方
      trigger_event: RAND
      eligibility_form: IE
      arms:
        - {code: BA, name: {ja: XY-123 群, en: XY-123}, ratio: 1}
        - {code: BP, name: {ja: プラセボ群, en: Placebo}, ratio: 1}
      factors: [...]
      minimization: {p_best: 0.8}
    - id: RC
      cohorts: [C]
      method: permuted_block
      trigger_event: RAND
      arms:
        - {code: CA, name: {ja: XY-123 高用量群, en: XY-123 high dose}, ratio: 2}
        - {code: CP, name: {ja: プラセボ群（パート C）, en: Placebo (Part C)}, ratio: 1}
      block_sizes: [3, 6]
```

- `cohort_item`: **繰り返さないグループの single_choice の項目**（システム値・使用終了の項目は不可）。症例の群は、この項目の値（入力完了の記録）で決まります。群が決まるまで割り付けません（COHORT_INCOMPLETE）。
- `list[].cohorts`: その割付で割り付ける群（`cohort_item` のコードリストのコード）。1 つの群を 2 つの割付に書けません。
- `list[].stage`: 段（省けば 1）。2 段目からは同じ症例の再割付（9.2）。
- `fixed_arms`: 割付のない群の決まった群。データの出力の `ARMCD`・`ARM` にキーオープンを待たずに入ります。割付にも `fixed_arms` にも書かない群の症例は「割付なし」で、群の列は空です。割付のない群の症例は割付をせずに治療終了に進みます。
- 群のコード（`arms[].code` と `fixed_arms[].code`）は割付をまたいで重ねられません（出力の `ARMCD` で見分けるため）。`fixed_arms` で同じコードを使うなら同じ名前にします。
- 割付の Visit（`trigger_event`）は割付ごとに書けます。フォームのない割付の Visit（`forms: []`）の「割付待ち」は、その症例の群の割付の Visit だけに出ます。
- 公開の後の改訂では、割付・割付の群・決まった群を**足すことだけ**できます。今の割付の設計・群の項目・決まった群は変えられません。
- 割付の後に群の項目を直しても、割付は変わりません（割付時の群との不一致を、層別因子の不一致の一覧に出します）。

### 9.2 同じ症例の再割付（2 段目から。2026-12-17）

割り付けた症例を、後の Visit で同じ症例のまま別の割付でもう一度割り付けるときは、`randomizations.list` に段（`stage`）が 2 からの割付を書きます（5 段まで）。群の項目（`cohort_item`）は省けます（省くと 1 段目の割付は 1 つで、すべての症例）。

```yaml
randomizations:
  list:
    - id: R1                       # 1 段目
      method: minimization
      trigger_event: RAND
      arms: [{code: A, ...}, {code: B, ...}]
      ...
    - id: R2                       # 2 段目: 1 段目が A で、奏効が CR・PR の症例
      stage: 2
      target:
        arms: [A]                  # 直前の段の群のコード
        condition: "RESP.RSORRES in ['CR', 'PR']"
      method: permuted_block
      trigger_event: RAND2         # 2 段目の割付の Visit
      arms:
        - {code: M, name: {ja: 維持療法群, en: Maintenance}, ratio: 1}
        - {code: O, name: {ja: 経過観察群, en: Observation}, ratio: 1}
      block_sizes: [2, 4]
    - id: R2S                      # 2 段目: 奏効が SD・PD の症例。1 段目の群で層別する
      stage: 2
      target: {condition: "RESP.RSORRES in ['SD', 'PD']"}
      method: stratified_block
      trigger_event: RAND2
      arms: [{code: S, ...}, {code: T, ...}]
      factors: [{item: SYS.ARMCD}] # 前の段の群（SYS.ARMCD は 1 段目、SYS.ARMCD2 は 2 段目）
      block_sizes: [2]
```

- `stage`: 2〜5。n 段目は n−1 段目の割付があるときだけ書けます。n 段目は n−1 段目に割り付けた症例だけが対象で、治療終了の後は割り付けません（治療終了は次の段を待ちません）。
- `target`: 2 段目からの割付の対象（1 段目には書けない。省けば前の段に割り付けたすべての症例）。`arms`（直前の段の群のコード）と `condition`（1 つの CRF の項目と定数の比較。書き方は因子の水準の条件と同じ: `and` でつなぐか `項目 in [...]`。システム値・繰り返すグループ・使用終了の項目は不可）の片方か両方（両方なら「かつ」）。`cohorts` は 2 段目からは書けません。
- 対象の項目は入力完了の値で決まり、入力完了になるまで割り付けません（TARGET_INCOMPLETE）。同じ段に割付を複数書け、症例に当たるのは 1 つです。どれにも当たらなければ割り付けず（NOT_RAND_TARGET）、2 つ以上に当たれば割り付けません（RAND_TARGET_AMBIGUOUS）。対象が重なりうると `spec_lint.py` が警告します。
- 盲検の試験では、症例の画面に次の段の対象かどうかだけを出し、対象でない理由と前の段の群は出しません。それでも、前の段の群（`target.arms`）で対象を決めると、対象かどうかで群が推測できるため `spec_lint.py` が警告します。
- `factors[].item` に前の段の群 `SYS.ARMCD`（1 段目）・`SYS.ARMCD2`…（n−1 段目まで）を使えます。盲検の試験では、割付の記録と監査証跡でその値と水準を `*` に伏せます（割付の計算は本当の値）。
- 同じ段の割付の群のコード（`arms[].code`）は重ねられません（出力の `ARMCD2` などで見分けるため）。段が違えば同じコードでもかまいません。
- 段ごとの割付日はシステム値 `SYS.RANDDT2`… で、Visit の起点（`window.anchor`）・エディットチェック・AI の起点に使えます。
- 出力: データの出力の `SUBJECTS` に `RANDDT2`…、キーオープンの後は `ARMCD2`・`ARM2`・`RANDNO2`…（群のコードリストは `CL.ARM2`…）。層の列 `STRAT` の番号は段をまたいで続けます。割付群の出力は 1 行 = 症例 × 割付です。
- 緊急キーオープンは、その症例のすべての段の群を 1 回で開きます。キーオープンは試験で 1 回です。
- 公開の後の改訂では、段の割付を足せます。今の割付の対象（`target`）は変えられません。割付の後に対象の項目を直しても割付は変わりません（不一致の一覧に出します）。

## 10. ツールの使い方

前提: Python 3.11 以上、`jsonschema`、`pyyaml`。PDF 出力には Edge か Chrome、しおりの付与には `pymupdf` が必要です。

スペックを検証する（エラーがあれば終了コード 1）:
```powershell
python spec\tools\spec_lint.py spec\examples\sample_study.yaml
```

CRF 見本（全フォーム。表紙・Visit × フォーム表・しおり付き）:
```powershell
python spec\tools\crf_render.py spec\examples\sample_study.yaml --mode blank --pdf --out spec\output
```

CRF 見本（1 フォームだけ）:
```powershell
python spec\tools\crf_render.py spec\examples\sample_study.yaml --mode blank --form AE --pdf --out spec\output
```

aCRF（日本語版／英語版）:
```powershell
python spec\tools\crf_render.py spec\examples\sample_study.yaml --mode acrf --pdf --out spec\output
```
```powershell
python spec\tools\crf_render.py spec\examples\sample_study.yaml --mode acrf --lang en --pdf --out spec\output
```

PDF のしおりは「Visit × フォーム表」「フォーム別」「Visit 別（Visit → フォーム）」の 3 系統です。aCRF のしおりでは、使用終了のフォーム・Visit に「[使用終了]」が付きます。

使用終了（5.4）の検査と描画のテスト:
```powershell
python spec\tests\test_retired.py
```

チェックの参照の解決（8.2 の「別のフォームの参照」）の警告のテスト:
```powershell
python spec\tests\test_ec_refs.py
```

出力の名前（4 章の注記）の検査のテスト:
```powershell
python spec\tests\test_export_names.py
```

EC-DSL の共通のテストケース（8.3.1 の規則など。Python 版と Ruby 版で同じケース）:
```powershell
python spec\tests\test_ecdsl_cases.py
ruby spec\ruby\test_ecdsl.rb
```
`test_ecdsl.rb` は、サンプル試験と `studies\*\*_spec.yaml` の `edit_checks[].tests` も Ruby 版で実行します（gem は使いません）。

Python 版と Ruby 版の差分テスト（式とデータをランダムに作り、結果を突き合わせる。spec の YAML の読み込みも突き合わせる）:
```powershell
python spec\tests\test_ecdsl_diff.py --n 10000 --seed 1
```
Ruby は `--ruby` か環境変数 `EDC_RUBY`、なければ PATH から探します。不一致は `ecdsl_cases.yaml` に足せる形で表示されるので、原因を直してから回帰テストとして足します。

YAML の値の検査（下の注意）のテスト:
```powershell
python spec\tests\test_yaml_scalars.py
```

ロール（13 章）の検査のテスト（spec_lint の検査、標準のロール、`access_rules.yaml` と DS-01 の一致）:
```powershell
python spec\tests\test_roles.py
```

運用マスタ（12 章）の検査と、MCP の入力の書き出し（ロールを読むため `--spec` が必須）:
```powershell
python spec\tools\ops_lint.py spec\examples\sample_ops.yaml --spec spec\examples\sample_study.yaml --emit-mcp spec\output\ops
python spec\tests\test_ops_lint.py
```

**YAML の値の注意:** Python（PyYAML）と Rails（Psych）は、引用符のない `12:30`（60 進数として、Python は 750、Rails は 45000）・`1,000`（Python は文字列、Rails は 1000）・`yEs` のような大文字と小文字の混じった真偽値を違う値に読みます。spec_lint はこれらをエラーにします。時刻・桁区切りの値は `'12:30'` のように引用符で囲んでください。

## 11. 今後の課題

1. **スペックの分割**: 項目数が多い試験に備え、`forms/*.yaml` などへの分割と結合ルールを定める。
2. **運用マスタのスキーマ**: 施設・ユーザー・ロールの一括登録用（MCP の `site.bulk_upsert` 等の入力）を別に定義する。
   → **2026-12-04 に 12 章で定義した**（スキーマ・検査・MCP の `site_plan`・`user_plan` への展開）。ロールは spec に書くことにした（13 章。`design/open_items.md` OI-A11）。
3. **Rails 側の実装**: JSON Schema の検証は `json_schemer` gem で行う。EC-DSL の評価器は Ruby で実装し、本 Python 実装との**ダブルプログラミング**（同じテストケースで結果が一致すること）でバリデーションする。
   → **2026-12-04 に評価器の Ruby 版の試作（`spec/ruby/lib/ecdsl.rb`）と差分テストを作り、一致を確かめた**（10 章、8.3.1）。残りは、`json_schemer` での検証と lint の Ruby 版（Rails の実装のとき）。
   → **2026-12-05 に Rails の実装で作った**（`web/lib/edc_spec/lint.rb` の `EdcSpec::Lint`。`spec/tests/test_speclint_diff.py` で `spec_lint.py` と結果が一致することを確かめる。DS-03 16 章、`design/open_items.md` OI-B15）。
4. **spec の版移行**: `spec_version` を上げる際の移行手順を定める。
5. **CDISC CT の版管理**: コードリストの CT 版を一括で更新し、影響を確認する手順を定める。
   → **2026-12-22 に 14 章で定めた**（比べる道具 `tools/ct_check.py`。`design/open_items.md` OI-C13）。
6. **aCRF の提出要件**: PMDA に提出する aCRF の体裁（しおり、フォントの埋め込み、PDF/A など）を、提出前チェックリストとして整備する。
   → PMDA に出すのは SDTM の注釈の aCRF で、SDTM の周りは EDC の外にした（2026-12-13。EDC が出す aCRF は CDASH の注釈だけ）。点検表は SDTM の側の手順で作る（`design/open_items.md` OI-C14）。

## 12. 運用マスタ（施設・利用者）

運用マスタは、1 つの試験の施設と利用者の付与を書く YAML ファイルです（2026-12-04。`design/open_items.md` OI-B14）。ロールは運用マスタではなく spec に書きます（13 章。OI-A11）。

- スキーマ: `spec/schema/ops_master.schema.json`
- 見本: `spec/examples/sample_ops.yaml`（架空の試験 EXAMPLE-001。spec は `sample_study.yaml`）
- 検査: `spec/tools/ops_lint.py`（10 章）。付与のロールを spec から読むため、試験の spec（`--spec`）が必須です
- 置き場所（実際の試験）: `studies/<試験>/<試験>_ops.yaml`

spec とは別のファイルにします。spec は版を公開して固定しますが、施設と利用者は試験の途中で何度も変わり、MCP の一括登録（`site_plan`・`user_plan`）で反映するためです。

**運用マスタには利用者の氏名とメールが入ります。** リポジトリに置く場合は、spec より読める人を限ってください。

### 12.1 書く内容

| キー | 内容 | EDC での反映先 |
|---|---|---|
| `study` | 試験 OID（spec の `study.oid` と同じ） | — |
| `change_reason` | 変更理由（5〜1,000 文字）。付与の取り消しの理由にも使う | `site_plan`・`user_plan` の `change_reason` |
| `sites[]` | `site`、`institution_code`（試験の中で一意。ない施設は省くと S＋6 桁が付く。2026-12-16 に施設マスタの内部コード `master` をなくした）、`name`、`status`、`irb_approved`・`head_approved`・`contract_signed`…（全文は表の下） | MCP の `site_plan` の `rows`（DS-04 6.2 と同じ項目） |
| `users[]` | `email`、`name`、`grant[]`・`revoke[]`（各 `{role, site}`。`role` は spec の `roles` のコード（なければ標準のロール。13.1）。`site` を省くと全施設） | MCP の `user_plan` の `rows`（`action`・`email`・`name`・`role`・`site`）に展開 |

**表の続き:**

- **`sites[]`**（内容の全文）: `site`、`institution_code`（試験の中で一意。ない施設は省くと S＋6 桁が付く。2026-12-16 に施設マスタの内部コード `master` をなくした）、`name`、`status`、`irb_approved`・`head_approved`・`contract_signed`（審査委員会の承認・実施医療機関の長の許可・契約を書類で確かめたかの `true`・`false`。2026-12-16 に日付から変えた。日付の原本は TMF・ISF）、`timezone`。

### 12.2 書き方の規則

- **試験の施設・利用者をすべて書きます。** 検査（12.3）は、ファイルに書いたものだけで行うためです。
- EDC は、一覧にない施設・利用者を変えません（DS-04 6.2 と同じ）。付与を外すときは、一覧から消すのではなく `revoke` に書きます。
- 省いた項目は「変えない」です。値を消す操作は一括ではできません（画面の個別編集）。
- 施設番号・医療機関コードは引用符で囲みます（`"001"`。囲まないと数の 1 になる）。確認の印は引用符で囲まない `true`・`false` で書きます。
- 施設単位のロール（spec の `site_scoped: true`。標準のロールでは `PI`・`SUBI`・`CRC`）は、施設を指定して付与します（DB も全施設の付与を拒否する。DS-01 5.2）。範囲が「試験」の権限を持つロール（`MONITOR`・`DM` など）は、施設を限って付与できません（DS-01 5.1）。
- 使用終了（spec の `retired`）のロールは付与できません。取り消し（`revoke`）はできます。

### 12.3 検査（`ops_lint.py`）

| 対象 | エラー | 警告 |
|---|---|---|
| YAML の値 | 引用符のない `12:30`・`1,000` など（10 章の注意） | — |
| 構造 | JSON Schema（項目の名前と形、grant と revoke のどちらもない利用者。`roles` を書くと spec へ案内する） | — |
| 試験 | 試験 OID が spec と違う | — |
| 施設 | 施設番号・医療機関コードの重複、IANA でない時刻帯 | — |
| 利用者 | メールの重複（大文字と小文字は区別しない）、試験のロール（spec の `roles`、なければ標準のロール）にないロール・使用終了のロールの付与、知らない施設、`site_scoped` のロールの施設なしの付与、範囲「試験」の権限を持つロールの施設を限った付与、同じ付与の重複・付与と取り消しの両方、**利用者ごとの職務分離**（付与するロールの権限を合わせて判定。DS-01 5.5） | 同じロールを全施設と特定の施設の両方で付与 |
| 登録中の条件（DS-04 4.2） | 準備中・中止（2026-12-16 から。`cancelled`）の施設は問わない。登録中・登録終了・終了の施設で審査委員会の承認・実施医療機関の長の許可の確認が `true` でない（GCP は契約の確認も）、登録中の施設に責任医師（その施設に限って `form.sign` を持つロールの付与）がいない（2026-12-16 から GCP 非適用も） | 登録終了の施設に責任医師がいない |
| MCP | 展開した入力が `mcp/schema/generated/tools.uat.json` の `inputSchema` に合わない（スキーマの食い違い） | — |

ロールそのものの検査（権限・盲検の区分・1 つのロールの中の職務分離・標準のロール）は spec_lint が行います（13.4）。職務分離の組は `spec/schema/access_rules.yaml`（DS-01 5.1・5.5 の写し）から読みます。

### 12.4 MCP の入力への展開

`--emit-mcp <フォルダ>` で、次の順の MCP の呼び出しを JSON に書き出します。各呼び出しは plan → 利用者の確認 → apply です（本番は承認待ちの申請になる）。

| 順 | ファイル | ツール | 内容 |
|---|---|---|---|
| 1 | `01_site_plan.json` | `site_plan` | 施設の追加・属性の更新。**状態は除く**（新しい施設は準備中で入る） |
| 2 | `02_user_plan.json` | `user_plan` | 付与と取り消し。同じ人の取り消しを付与より先に並べる（職務分離の判定で、外す権限が残らないように） |
| 3 | `03_site_status.json` | `site_plan` | 状態を書いた施設の状態の変更。責任医師が 2 で付与された後に行う（GCP 非適用も。DS-04 6.3） |

- 行が 500 を超えると、`02_user_plan_1.json`・`02_user_plan_2.json` のように分けます（MCP の `maxItems`）。
- ロールは展開しません。spec に書き、公開（UAT 展開・本番の承認）で反映します（13.5）。
- 教育訓練は EDC の外（組織の手順と教育記録）で扱います。付与する人が、付与の前に必要な教育訓練の完了を確かめます（URS-USR-005。2026-12-19）。

## 13. ロール（`roles`）

試験のロールは spec に書きます（2026-12-04 決定。`design/open_items.md` OI-A11）。教育訓練の要件は 2026-12-19 に spec から外しました（教育訓練は EDC の外。URS-USR-005）。

- **公開の承認を経る:** ロールの権限は、誰が何をできるかを決める試験の設定です。CRF と同じく、UAT で動かして確かめ（URS-QMS-008）、本番では申請者と別の承認者の電子署名（DS-11 7.1）を経て反映します。画面・MCP からロールを直接変える機能は作りません。
- **少人数で回せる:** ロールのための別の申請・承認の流れを作らず、公開の流れ 1 つで済みます。多くの試験は標準のロール（13.1）のままで、`roles` を書かずに済みます。
- **試験の途中で変えるとき:** spec を直して公開します（副番号の版。DS-11 10 章）。ロールだけの変更でも公開の手順を踏みます。

### 13.1 標準のロール

試験を作ると、EDC は次のロールをその試験に入れます（`spec/schema/standard_roles.yaml`。Rails の `config/access/standard_roles.yml` の元）。試験を作った人が、最初の担当者（`DM` と `LEAD_DM`）に付与します。最初の公開の前から、公開の申請者と承認者が要るためです。

| コード | 名前 | 施設単位 | 主な権限 |
|---|---|---|---|
| `PI` | 責任医師 | ○ | 試験の定義の閲覧・入力・クエリの回答・電子署名・割付・緊急開鍵・自分の施設の担当者（施設単位のロール）の招待と付与 |
| `SUBI` | 分担医師 | ○ | 試験の定義の閲覧・入力・クエリの回答・割付 |
| `CRC` | 臨床研究コーディネーター | ○ | 試験の定義の閲覧・入力・クエリの回答 |
| `MONITOR` | モニター | | 閲覧・クエリの発行・SDV・KRI |
| `DM` | データマネージャー | | 定義の作成・UAT（テスト用の役への切り替えを含む）・公開の申請・クエリ（AI の下書きの作成と承認を含む）・ロック・キーオープンの申請・施設と利用者の管理・試験の終了の申請 |
| `LEAD_DM` | データマネジメント責任者 | | 臨床データの閲覧・定義のレビュー・公開の承認・ロック解除の承認・キーオープンの承認・試験の終了の承認・利用者の管理・UAT のテスト用の役への切り替え（どちらも 2026-12-16 から） |
| `STUDY_OFFICE` | 研究事務局 | | 試験の定義・クエリ・KRI の閲覧だけ（進み具合を見る。入力値・監査証跡は見ず、承認・入力・データの出力はしない。クエリの履歴・逸脱の一覧・版の履歴（2026-12-16）と KRI（2026-12-17）は出力の画面から出せる） |
| `STAT` | 統計担当者（盲検） | | 盲検のデータの出力・KRI |
| `RAND_MGR` | 割付責任者（非盲検） | | 割付群の閲覧・割付表の登録（`blinded: false`） |

> 2026-12-14 に、DM の作業の承認を受け持つロールを `STUDY_LEAD`「研究事務局（承認）」から `LEAD_DM`「データマネジメント責任者」に改め、研究事務局は判断をしない、試験を観察する立場の `STUDY_OFFICE` にしました。研究事務局は試験の作成では付与せず、必要な試験で DM が利用者の管理で付与します。

標準のロールの変更は、試験ごとの承認ではなく、システムの変更管理で行います（`standard_roles.yaml` と Rails の設定を同時に直す）。変えても、作成済みの試験のロールは変わりません。

### 13.2 少人数の構成

中央の 2 人（A と B）と各施設の責任医師で回せます。

| 人 | ロール | 行うこと |
|---|---|---|
| A | `DM`（必要なら `MONITOR`） | spec の作成と UAT、公開の申請、施設・利用者の登録（本番の MCP では申請）、クエリ、ロック、キーオープンの申請（電子署名） |
| B | `LEAD_DM`（盲検の試験で割付表を扱うなら `RAND_MGR` も） | 定義のレビュー、公開の承認（電子署名）、ロック解除の承認、キーオープンの承認（電子署名。取り消せない）、利用者の招待と付与（A と同じく、どのロールでも） |
| 施設 | `PI`（必要なら `SUBI`・`CRC`） | 入力、クエリの回答、電子署名、施設のスタッフ（`SUBI`・`CRC`）の招待と付与（`PI`） |

- A と B は別の人にします。1 人が `DM` と `LEAD_DM` を持つと、職務分離（DS-01 5.5）に反するため、spec・運用マスタの検査と EDC が拒否します。
- `RAND_MGR` は、データの入力・確認の権限（`DM`・`MONITOR`・`PI`・`SUBI`・`CRC`）と同時に持てません（URS-RND-008）。B が兼ねられるのは、`LEAD_DM` にクエリの発行・入力の権限がないためです（臨床データの閲覧は職務分離に当たらない）。
- 公開の承認者は、申請者と、前の公開版からの定義の作成者のどちらでもない人です（DS-11 決定 2）。A が作って申請し、B が承認します。
- 研究事務局に進み具合を見せるなら、その人に `STUDY_OFFICE` を付与します（判断の権限がないため、どのロールとも兼ねられます）。
- `PI` は利用者の管理（`user.manage`）を施設を限って持ち、その施設の施設単位のロール（`PI`・`SUBI`・`CRC`）だけを招待・付与・取り消しできます（2026-12-16。DS-01 5.6）。責任医師の交代も、新しい責任医師を付与してから前の人を取り消せます。
- 施設単位のロール（`PI`・`SUBI`・`CRC`）と試験全体のロール（`DM`・`LEAD_DM`・`MONITOR`・`STAT` など）は、同じ人に併せて付与できません（2026-12-16。DS-01 5.5）。たとえば施設の責任医師に `LEAD_DM` を兼ねさせられません。見るだけの `STUDY_OFFICE` は兼ねられます（研究代表医師が自施設の `PI` と研究事務局を兼ねる、など）。spec で施設を限って付与するロール（施設のモニターなど）を作れば、施設単位のロールと兼ねられます。運用マスタの検査（`ops_lint.py`）と EDC の付与が拒否します。

### 13.3 書き方

| キー | 内容 |
|---|---|
| `roles[].code` | ロールのコード（英大文字・数字・`_`、2〜30 文字） |
| `roles[].name` | 名前（文字列か `{ja, en}`） |
| `roles[].permissions` | 権限（DS-01 5.1 のうち、範囲が「試験」か「試験・施設」のもの） |
| `roles[].blinded` | 盲検ロールか（既定 true）。`rand.unblinded_view` を持つなら false |
| `roles[].site_scoped` | 施設を指定して付与するロールか（既定 false）。true なら権限はすべて範囲「試験・施設」 |
| `roles[].retired` | 使用終了（5.4 と同じ形。`reason` は必須）。付与は残るが効かず、新しく付与できない |

- **`roles` を書くなら、標準のロールもすべて書きます**（使わないものは `retired`）。標準のロールは試験の作成時に EDC に入っており、EDC にあって spec にないロールは公開のエラーになるためです（ロールは消さない）。
- 試験に固有のロールは、標準のロールに足して書きます（例: `sample_study.yaml` の `PHARMACIST`）。
- 見本: `spec/examples/sample_study.yaml`（`roles` を書いた形）、`studies/EX-001/EX-001_spec.yaml`（`roles` を省いた形）。

### 13.4 検査（spec_lint の 9）

| 対象 | エラー | 警告 |
|---|---|---|
| ロール | 重複、DS-01 5.1 にない権限、範囲が「全体」の権限、`rand.unblinded_view` を持つ盲検ロール、1 つのロールの中の職務分離の組（DS-01 5.5）、`site_scoped` のロールの範囲「試験」の権限、標準のロールがない | `blinded: false` なのに `rand.unblinded_view` がない |

権限の範囲と職務分離の組は `spec/schema/access_rules.yaml`（DS-01 5.1・5.5 の写し）から読みます。写しが DS-01 と食い違わないことは `spec/tests/test_roles.py` で確かめます。

### 13.5 EDC への反映

| 時点 | 内容 |
|---|---|
| UAT 展開（DS-11 4 章） | UAT のロールを spec に合わせる |
| 本番の取り込み（DS-11 6 章） | 書かずに確かめ、変わるロール（有効な付与の数）を影響に入れる。承認者はこれを見て署名する |
| 本番の承認（DS-11 7.1） | 本番のロールを spec に合わせる（監査証跡は承認者の操作） |

- ないロールは作り、違うロールは直し、`retired` のロールは無効にします（付与は残るが効かない）。`retired` を外せば有効に戻ります。
- **公開のエラー:** EDC にあって spec にないロールがある（`RELEASE_ACCESS_INVALID`）。全施設の付与があるロールを `site_scoped: true` にする（`RELEASE_ACCESS_CONFLICT`。先に付与を取り消すか施設を指定し直す）。
- `roles` を書かない spec では、ロールを変えません。
- DS-03 6.2 の分類: ロールの追加は `add`、ロールの名前・権限・盲検の区分・施設単位の変更は `relabel`（警告）、`retired` を付ける・外すのは `retire`、削除は不可（`retired` にする）。

## 14. CDISC の統制用語（CT）の版

コードリストの `cdisc_ct.version` に、確かめた CT の版を書きます。版を上げるときは、`tools/ct_check.py` で影響を出し、人が判断して直します。道具は spec を書き換えません。

### 14.1 いつ確かめるか

- 新しい試験の spec を作ったとき（CRF 仕様書のスキルの Step 6）。
- 途中の試験は、**プロトコル改訂などで spec を直すとき**か、申請に使う CT の版を決めたとき。CT は年 4 回出ますが、そのたびに上げる必要はありません。

### 14.2 手順

1. NCI EVS（`https://evs.nci.nih.gov/ftp1/CDISC/SDTM/`）を開き、`SDTM Terminology.txt`（テキスト版。約 14 MB）をダウンロードする。版の日付は**ファイルの中にない**ので、画面で見て、ファイル名に付けて保管する（例: `SDTM Terminology 2026-09-25.txt`）。
2. 前の版のファイルもあれば用意する。URL を直接開くと、ファイルでなく画面の HTML が保存されることがある。道具が「CT のテキストのファイルではありません」と断ったら、画面の一覧から取り直す。
3. 比べる。

```powershell
python spec\tools\ct_check.py studies\<OID>\<OID>_spec.yaml --ct "<新しい版>.txt" --version 2026-09-25 --old "<前の版>.txt" --report studies\<OID>\review\CT_2026-09-25.md
```

4. 結果の「判断・対応」の欄を、DM と統計・SDTM の担当が埋める。
5. spec を直し、`cdisc_ct.version` を新しい版にする。spec_lint と `ct_check.py` をもう一度流し、エラー 0 件・版 0 件を確かめる。
6. いつもの spec の改訂として出す（差分・UAT・本番の承認）。4 の結果を、改訂の資料に付ける。

### 14.3 結果の見方と直し方

| 種類 | 例 | 直し方 |
|---|---|---|
| エラー | 拡張できないコードリストに、CT にない値がある | 提出値を CT の値にする。CRF の選択肢が CT に対応しないなら、`cdisc_ct` を外し、変換は SDTM の側で行う |
| 確認 | 拡張できるコードリストに、CT にない値がある | 試験で足した値なら、そのまま。なくなった値なら、新しい提出値にする |
| 変わった（【使用中】） | 提出値・定義・C コードが変わった | 提出値は下のとおり直す。定義が変わったら、選択肢の意味が今も合うかを見る |
| 変わった（増えた） | 新しい用語 | 使うときだけ、選択肢を足す |
| 版 | spec の版が違う | 上を直した後に、版を書き換える |

- **本番に公開した後は、`code` を変えません。** 集めたデータと結び付いているためです。提出値だけが変わったときは、`submission_value` に新しい値を書きます（差分の分類は `relabel`）。
- 出力（CSV・SAS）の値は `code` です。提出値への変換は SDTM の側で行うので、`submission_value` を変えたら SDTM の担当に知らせます。
- 比べるのは `cdisc_ct` のあるコードリストだけです。`cdisc_ct` のないコードリストは名前を出すので、CT に当たるものがないかを見ます。検査コードの項目 OID・`cdash`・`fixed` の単位は比べません。
