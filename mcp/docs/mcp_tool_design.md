# MCP ツール設計書（DaybrAIk v0.2 ドラフト）

| 項目 | 内容 |
|---|---|
| 版 | 1.10 |
| 作成日 | 2026-12-02 |
| 対応する要求 | URS（EDC-URS-001）v0.10（主に URS-MCP-001〜009、URS-AI-001〜007、URS-QRY-002〜005・007・008、URS-RND-008・010、URS-PRT-005・007、URS-SITE-003、URS-USR-004） |
| 正本 | `mcp/schema/tools.yaml`（ツールの入出力定義）、`mcp/tools/ai_view.py`（AI に返す値の変換） |

この文書は、Claude Code から EDC を操作するための MCP ツールの一覧、入出力、認可、AI に返すデータの変換規則を定めます。各ツールの入出力の詳細は `tools.yaml` を正とし、この文書では方針と規則を説明します。

## 目次

- [1. 設計方針](#1-設計方針)
- [2. 全体構成](#2-全体構成)
- [3. 認可](#3-認可)
- [4. ツール一覧](#4-ツール一覧)
- [5. 共通の入出力](#5-共通の入出力)
- [6. AI に返すデータの変換規則（URS-MCP-007、URS-AI-002）](#6-ai-に返すデータの変換規則urs-mcp-007urs-ai-002)
- [7. plan と apply](#7-plan-と-apply)
- [8. 監査証跡とアクセスログ（URS-MCP-003、008、URS-AUD-002、007）](#8-監査証跡とアクセスログurs-mcp-003008urs-aud-002007)
- [9. 定義の検査規則（mcp_tools_check.py）](#9-定義の検査規則mcp_tools_checkpy)
- [10. Claude Code 側の設定（運用リポジトリの .claude/）](#10-claude-code-側の設定運用リポジトリの-claude)
- [11. 典型的な流れ](#11-典型的な流れ)
- [12. 確認事項と決定（2026-12-02）](#12-確認事項と決定2026-12-02)
- [13. 成果物と使い方](#13-成果物と使い方)

---

## 1. 設計方針

1. **試験定義は spec YAML 一括で登録する。** フォームや項目を 1 つずつ足すツールは作らない。crf-spec スキルで作った spec YAML をそのまま送り、サーバが検証・差分を返す（`spec_plan`）→ 人が確認 → 適用（`spec_apply`）。検証は 1 か所（サーバの検証エンジン）に集まる。
2. **変更は必ず plan と apply の 2 段階にする（URS-MCP-005、009）。** plan は差分・件数・検証結果を返すだけで、業務データを変えない。apply は plan の ID とハッシュだけを受け取り、plan の内容をそのまま実行する。apply で内容を差し替えることはできない。
3. **本番では、MCP の操作は「申請」か「下書き」まで（URS-MCP-004、URS-AI-003）。** 本番で即時に効く MCP 操作はない。施設・ユーザーの一括操作は承認待ちの申請を作り、クエリは DM の承認待ちの下書きを作る。試験定義の変更・UAT 系・リリースのツールは、本番では一覧にも出さない。
4. **臨床データは仮名化・相対日にして返し、必ず絞り込みとページングを付ける（URS-MCP-006、007、URS-AI-002、006）。** 全症例を一度に読むツールはない。大規模試験の全例チェックは、UAT で検証したエディットチェックで行う。
5. **割付群・割付表・シードは、どのツールも返さない（URS-RND-008、010、URS-AI-005）。** 盲検性にかかわらず、MCP の出力から除く。割付の設計情報（方法・因子・比）だけを spec に含める。
6. **画面と同じ業務ロジックを通す（URS-MCP-002）。** MCP サーバは Rails 内のサービス層を呼ぶだけで、独自の検証・保存の処理を持たない。
7. **規則は検査で担保する。** 上の 3〜5 は `mcp_tools_check.py` が定義ファイルを検査して、違反があれば生成を止める（9 章）。

### 1.1 MCP で提供しない操作

次の操作は画面でだけ行います。MCP にはツールを作りません。

| 操作 | 理由 |
|---|---|
| 臨床データの入力・修正（UAT のテストデータを除く） | URS-DAT-006 |
| クエリの発行・回答・クローズ | URS-QRY-003（AI は下書きまで） |
| 電子署名、SDV、ロック・ロック解除 | 人の責任で行う操作（Part 11 §11.50、§11.200） |
| エクスポート、アーカイブ出力 | データを AI の経路で外に出さない |
| 割付の実行、割付表の登録・参照、緊急キーオープン | URS-RND-003、009、010 |
| 監査証跡の閲覧 | 実日付・変更前の値を含むため（QA は画面で閲覧） |
| エディットチェックの有効・無効の切り替え、アカウントの停止 | 画面での微修正（URS「運用モデル」） |
| 本番への公開の承認 | 申請者と別の承認者が画面で電子署名する（二者承認） |

---

## 2. 全体構成

```text
 Claude Code（DM・試験構築者の PC）
   │  .mcp.json（運用リポジトリの .claude/ と同じ場所で版管理）
   │  OAuth 2.1（利用者本人としてログイン。トークンにスコープ）
   ▼
 ┌─ UAT 環境 ─────────────────┐    ┌─ 本番環境 ─────────────────┐
 │ /mcp（33 ツール）            │    │ /mcp（22 ツール）            │
 │  ├ 認可（スコープ∩権限∩環境）│    │  ├ 認可                      │
 │  ├ サービス層（画面と共通）  │    │  ├ サービス層（画面と共通）  │
 │  ├ AI ビュー変換（6 章）     │    │  ├ AI ビュー変換（6 章）     │
 │  └ 監査証跡・アクセスログ    │    │  └ 監査証跡・アクセスログ    │
 └────────────────────────────┘    └────────────────────────────┘
```

- MCP サーバは環境ごとに別の URL（Streamable HTTP）。**ツールの引数で環境を切り替えない。** 接続先を間違えないよう、作業の最初に `whoami` で環境を確認する。
- 各環境の `tools/list` は、`generated/tools.uat.json` / `tools.production.json` の内容（その環境で公開するツール）から、さらに利用者の権限で絞ったものを返す。
- Claude は EDC の外で、利用者ごとの Claude のアカウントの Claude Code から使う（URS v0.5 の URS-AI-001、DS-08 決定 11。2026-12-14 に Amazon Bedrock（東京）経由をやめた）。MCP の応答は Claude Code を通じて Claude に送られるため、応答に含めてよいのは 6 章の変換後のデータだけ。

---

## 3. 認可

ツールを実行できるのは、次の 3 つをすべて満たす場合だけです。

| 層 | 内容 | 定義の場所 |
|---|---|---|
| トークンのスコープ | OAuth で同意したスコープ（`edc.read` / `edc.build` / `edc.admin` / `edc.data` / `edc.query`） | `tools.yaml` の `scopes` |
| 試験ロールの権限 | 利用者がその試験で持つロールの権限（`spec.define`、`data.read_ai` など） | `tools.yaml` の `permissions`、ロール定義は画面 |
| 環境の効果 | そのツールが環境で公開されているか、apply が即時反映・申請・下書きのどれになるか | `tools.yaml` の `x-edc.envs` |

Rails は `generated/policy.json` を読み込んで認可します。ツールごとの権限を Rails のコードに直接書かないでください（定義と実装がずれるのを防ぐため）。

### 3.1 ロールと権限の初期案

| ロール | MCP の権限 |
|---|---|
| 試験構築者 | study.read、spec.define、uat.test、release.request、site.manage |
| データマネージャー（DM） | study.read、data.read_ai、query.read、query.draft、kri.read、uat.test |
| アカウント管理者 | study.read、user.manage |
| モニター | study.read、query.read、kri.read |
| QA | study.read |
| 施設ユーザー（入力者・責任医師）、非盲検統計担当者、緊急キーオープン権限者 | なし（画面のみ） |

ロールは試験ごとに調整できます（URS「利用者とロール」）。`spec.define` と本番公開の承認は別の人に割り当てます。

---

## 4. ツール一覧

種類: 読取 = 何も変えない / plan = 差分と検証結果を返す（業務データは変えない）/ apply = plan を実行する。
UAT・本番の列は、apply したときの効果（plan の行は対応する apply と同じ）。— はその環境で公開しない。

| ツール | 名称 | 種類 | スコープ | 権限 | UAT | 本番 |
|---|---|---|---|---|---|---|
| `whoami` | 接続確認 | 読取 | edc.read | — | 読取 | 読取 |
| `study_list` | 試験一覧 | 読取 | edc.read | study.read | 読取 | 読取 |
| `study_get` | 試験の基本情報 | 読取 | edc.read | study.read | 読取 | 読取 |
| `spec_get` | 試験定義の取得 | 読取 | edc.read | study.read | 読取 | 読取 |
| `spec_validate` | 試験定義の検証 | 読取 | edc.build | spec.define | 読取 | — |
| `spec_plan` | 試験定義の変更計画 | plan | edc.build | spec.define | 即時反映 | — |
| `spec_apply` | 試験定義の変更を適用 | apply | edc.build | spec.define | 即時反映 | — |
| `spec_review_list` | 試験定義のレビューの状況 | 読取 | edc.build | spec.define | 読取 | — |
| `library_list` | CRF ライブラリの一覧 | 読取 | edc.build | spec.define | 読取 | — |
| `library_get` | CRF ライブラリの取得 | 読取 | edc.build | spec.define | 読取 | — |
| `protocol_get` | プロトコル原本の取得 | 読取 | edc.read | study.read | 読取 | 読取 |
| `uat_testdata_plan` | UAT テストデータの投入計画 | plan | edc.build | uat.test | 即時反映 | — |
| `uat_testdata_apply` | UAT テストデータを投入 | apply | edc.build | uat.test | 即時反映 | — |
| `uat_check_run` | UAT でチェックを試行 | 読取 | edc.build | uat.test | 読取 | — |
| `release_status` | リリース状況 | 読取 | edc.read | study.read | 読取 | 読取 |
| `release_plan` | リリース計画 | plan | edc.build | release.request | 即時反映 | — |
| `release_apply` | リリースを実行・申請 | apply | edc.build | release.request | 即時反映 | — |
| `site_list` | 施設一覧 | 読取 | edc.read | study.read | 読取 | 読取 |
| `site_plan` | 施設の一括登録・更新の計画 | plan | edc.admin | site.manage | 即時反映 | 申請 |
| `site_apply` | 施設の一括登録・更新を適用 | apply | edc.admin | site.manage | 即時反映 | 申請 |
| `role_list` | ロールと権限 | 読取 | edc.read | study.read | 読取 | 読取 |
| `user_list` | ユーザーと権限の一覧 | 読取 | edc.read | user.manage | 読取 | 読取 |
| `user_plan` | ユーザーの一括招待・権限付与の計画 | plan | edc.admin | user.manage | 即時反映 | 申請 |
| `user_apply` | ユーザーの一括招待・権限付与を適用 | apply | edc.admin | user.manage | 即時反映 | 申請 |
| `subject_list` | 症例一覧 | 読取 | edc.data | data.read_ai | 読取 | 読取 |
| `form_data_get` | 症例のフォームデータ | 読取 | edc.data | data.read_ai | 読取 | 読取 |
| `data_listing` | 項目の横断リスト | 読取 | edc.data | data.read_ai | 読取 | 読取 |
| `deviation_list` | 逸脱一覧 | 読取 | edc.data | data.read_ai | 読取 | 読取 |
| `query_list` | クエリ一覧 | 読取 | edc.query | query.read | 読取 | 読取 |
| `query_stats` | クエリの集計 | 読取 | edc.query | query.read | 読取 | 読取 |
| `query_draft_plan` | クエリ下書きの作成計画 | plan | edc.query | query.draft | 下書き | 下書き |
| `query_draft_apply` | クエリ下書きを登録 | apply | edc.query | query.draft | 下書き | 下書き |
| `query_draft_list` | クエリ下書きの状況 | 読取 | edc.query | query.read | 読取 | 読取 |
| `kri_get` | 施設別 KRI | 読取 | edc.data | kri.read | 読取 | 読取 |

（この表は `python mcp/tools/mcp_tools_check.py --matrix` の出力です。ツールを変えたら貼り直してください。）

### 4.1 グループごとの要点

**A. 共通（whoami / study_list / study_get / protocol_get）**
`study_get` は相対日の起点（`study.ai.reference_date` / `reference_fallback`）も返す。AI はこれを見て、Day の意味を説明できる。
`protocol_get`（2026-12-14、DS-03 決定 16）は登録済みの使用可のプロトコル原本の版・種類・日付・ファイル名・大きさ・SHA-256 と、原本ごとの **5 分・1 回かぎり**の URL（`/protocol_files/<トークン>`。ログインなし）を返す。Claude Code は URL で原本を手元に落として読む（5 分は取り出し始めるまでの期限。落とし直すときはもう一度呼ぶ）。取り出しはアクセスログ（`protocol_download`）に残し、監査証跡には残さない。UAT では CRF のドラフトに、本番ではクエリの下書きでプロトコルを確かめるのに使う（本番の原本は公開パッケージで受け取ったもの。DS-11 6 章）。権限は画面の取り出しと同じ `study.read`。

**B. 試験定義（spec_get / spec_validate / spec_plan / spec_apply / spec_review_list / library_list / library_get）**
- CRF のドラフトは `protocol_get` で落とした原本から作り、spec の `study.protocol` に版と本文の `sha256` を書く。EDC は登録した原本と照らす（DS-03 7.2 の警告・公開の前提条件。2026-12-14）。
- `spec_validate` はサーバの検証エンジン（バリデーション済み）で lint と EC テストを実行する。手元の `spec_lint.py` は参照実装で、結果が違えばサーバが正。
- `spec_plan` の入力: spec YAML 全体、`base_revision`（取得した下書きの改訂番号。最初は null）、`change_reason`（監査証跡に残す）、根拠文書。
- `spec_plan` の出力: 種類ごとの追加・変更・削除の件数、変更の一覧（最大 500 件）、**既存 UAT データに影響する変更**（`breaking`: 型の変更、項目・コードの削除など。影響件数付き）、レビュー記録のない AI 生成要素の数。
- 下書き版は何度でも更新できる。公開版に入るのは、レビュー記録が付き、UAT を経て、承認された版だけ（URS-PRT-005）。
- `spec_plan` の各変更には、公開版がある試験では移行の扱い（`migration`: relabel / constraint / recheck / add / retire / not_allowed）が付く。not_allowed を含む plan は適用できない（DS-03 6.2）。
- MCP で適用した変更は、spec の `origin` にかかわらず AI 支援としてレビューの対象になる（DS-03 8.1）。`spec_apply` は下書きの新しい改訂を作り、`approval_url` にレビューの画面（版の詳細の「AI の変更とレビュー」）を返す。利用者が要素ごとに「レビュー済みにする」か「差し戻す」を決める。未レビューの要素が残る改訂は UAT に展開できない（DS-03 決定 14）。
- 差し戻すと、EDC がその要素を前の内容に戻した改訂を作る（DS-03 決定 13）。`spec_review_list` で状態と差し戻しの理由（日付・番号は伏せる）・戻した改訂の番号を読み、利用者と確かめてから `spec_get` で最新の改訂を取り直して直す。
- `library_list` / `library_get`: 承認済みの CRF ライブラリ（URS-CRF-010）を取得し、Claude Code が spec に組み込む。組み込む先の試験で `spec.define` が必要（DS-03 10 章）。

**C. UAT 検証（uat_testdata_plan / uat_testdata_apply / uat_check_run）**
- テスト症例は `TEST-` で始まる ID に限る。`system_values` で割付日などのシステム値も与えられる（UAT のみ）。
- 症例ごとに `expect`（チェック OID → pass / fail / skip）を書くと、`uat_check_run` が実際の判定と照合し、不一致を返す。spec の EC テストを UAT の実エンジンで再現する用途を想定。
- `uat_check_run` はクエリを発行しない試行。最後の試行結果（不一致件数）は `release_status` に記録され、本番公開の前提条件になる。
- 1 症例にチェックの評価単位が複数あるときは、症例の判定（fail > pass > skip）で照合する。期待があるのに評価単位がないものは `summary.not_evaluated` で返す。続きのページは試行の記録から読む（DS-06 8 章、DS-08 19 章。2026-12-08、0.9）。

**D. リリース（release_status / release_plan / release_apply）**
- `target: uat`: 下書きの改訂を UAT に展開する（即時）。
- `target: production`: UAT 版の公開を**申請**する。前提条件（エラー 0 件、AI 生成要素のレビュー記録、UAT 試行の不一致 0 件、公開版からの変更がある（最初の公開は問わない）など。DS-11 5.1）を `release_plan` が確認し、1 つでも満たさなければ `applicable: false`。公開は本番画面で、申請者と別の承認者が電子署名したときに行われる。本番の承認・却下の結果は、本番が署名した結果の知らせを UAT のシステムが記録し（DS-11 9 章）、`release_status` の `requests[].status` と、公開版の `signed_by`（本番で承認した人）に出る。

**E. 施設・ユーザー（site_* / role_list / user_*）**
- 行の一覧（最大 500 行）を受け取り、追加・更新・状態の変更（施設。照合の規則・状態は DS-04 4 章、6 章）、招待・付与・取消（ユーザー）の件数を返す（URS-MCP-009）。施設は試験ごとに持ち、施設名・医療機関コードも `site_plan` で変えられる。施設番号を省いた行は新しい施設で、3 桁の連番が付く（2026-12-16。DS-04 3.1）。
- 教育訓練は EDC の外（2026-12-19 の決定。DS-01 5.2）。`user_apply` の前に、利用者が組織の教育記録で必要な教育訓練の完了を確かめる（URS-USR-005）。
- 本番の apply は承認待ちの申請を作る（URS-USR-004）。施設は試験の `site.manage`、ユーザーは試験の `user.manage`（施設を限らない付与）を持つ人が画面で内容を確かめて反映する（どちらも申請した本人も可。2026-12-12・16 の決定。DS-04 7 章）。
- `role_list` が返すロールは、spec の `roles`（なければ試験の作成時の標準のロール）から公開のときに写したもの（`site_scoped` を含む。DS-01 5.2）。ロールを変えるツールは作らない（spec に書き、`spec_plan` → `release_plan` で反映する。spec ガイド 13 章、`design/open_items.md` OI-A11）。
- `study.read` の範囲は「試験・施設」（DS-01 5.1）。施設を限って付与された人には、`site_list` はその施設だけを返す。`study_list`・`study_get`・`spec_get`・`release_status`・`role_list` は施設のデータを含まないため、そのまま返す。

**F. 仮名化データ（subject_list / form_data_get / data_listing / deviation_list）**
- すべて絞り込み条件が必須（施設・症例・Visit など、ツールごとに `anyOf` で指定）。1 回 100 件まで。
- 値は 6 章の規則で変換する。各症例に `day_basis`（起点に何を使ったか）を付ける。
- 同意撤回で撤回前のデータを使わない症例（`withdrawal_data_use = exclude`。DS-05 7 章）は、`subject_list` に `data_excluded: true` として出し、`form_data_get`・`data_listing` には値を返さない。
- `form_data_get` は各フォームに `status`（入力状態）・`lock`（`none`・`frozen`・`locked`）・`signed`（有効な署名の有無）・`sdv`（`not_required`・`pending`・`done`）を付ける。`subject_list` は症例の `lock`・`signed` と、署名・SDV が残るフォームの数を付ける。AI はロック中（`locked`）のフォームにクエリの下書きを作らない（作っても `form_locked` で除外される）。
- `data_listing` の `where` には EC-DSL の条件を書ける（例: `AE.AETOXGR >= 3`）。サーバの評価エンジンで絞り込むので、AI が大量の行を読まずに済む。参照できるのは、そのフォームの、値をそのまま返す（`ai_exposure` が `pass`）数値・選択肢・時刻の項目だけ（識別情報・自由記述・日付を条件にすると、行の有無から伏せた値・実日付を割り出せるため。DS-08 8 章）。繰り返しグループは行ごとに 1 件で返し、`row`（行番号）を付ける。
- `form_data_get` の繰り返しグループの値（`rows`）は `{row, values}` の配列で、`row` は保存した行番号（削除した行は返さず、番号は詰めない）。クエリの下書きの対象（`DataPoint.row`）にそのまま使う。

**G. クエリ（query_list / query_stats / query_draft_plan / query_draft_apply / query_draft_list）**
- `query_list` は日時を返さず経過日数で返す。施設の回答文は 6.4 の伏せ字をかけて返す。
- `query_draft_plan` の各下書きには、対象データ、クエリ文の案、DM 向けの判断理由、根拠データ（読み取ったときの値）が必須（URS-QRY-004）。
- **施設向けのクエリ文では、日付を項目名で示す**（例:「転帰日が発現日より前になっています」）。AI は実日付を知らず、施設は Day を知らないため、実日付も Day n も書かない。Day n が判断に必要なら DM 向けの判断理由にだけ書く。
- サーバは次の下書きを除外し、理由を返す。文面の検査（実日付・Day・盲検語）の参照実装は `ai_view.check_query_text`。

  | 除外理由 | 内容 |
  |---|---|
  | `target_not_found` | 対象のデータ（症例・Visit・項目・行）がない |
  | `evidence_changed` | 根拠データが、読み取ったときから変わっている |
  | `open_query_exists` | 同じ項目に未解決のクエリがある |
  | `real_date_in_text` | クエリ文に実日付の形の文字列がある（年月日、月日、3/15 など） |
  | `day_in_text` | クエリ文に相対日の表記がある（Day 29、D-3、第 15 日など）（URS-QRY-008） |
  | `blinded_term` | 盲検試験で、クエリ文に群・割付に触れる語がある（プラセボ、実薬、割付群、spec の群名など）（URS-QRY-007） |
  | `form_locked` | 対象のフォームがロック済み |

- `query_draft_apply` は DM の承認待ちキューに入れるだけ。施設への発行は DM が画面で承認（必要なら修正）したとき（URS-QRY-003）。承認・修正承認・却下と却下理由は `query_draft_list` で集計できる（URS-QRY-005）。

**H. KRI（kri_get）**
施設ごとの集計値だけを返す。症例単位のデータ・日付は含まない（URS-AI-007）。値は画面の「KRI」・出力の CSV と同じ（基準日は利用者のタイムゾーンの今日、猶予日数は 7 日で固定。値のない指標は返さない）。試験全体の `kri.read` が要り、施設を限った付与は `PERMISSION_DENIED`（DS-12 10 章・決定 31。2026-12-17 に作った）。

---

## 5. 共通の入出力

| 項目 | 規則 |
|---|---|
| `study` | 試験単位のツールはすべて必須（`whoami`・`study_list` を除く） |
| `request_id` | すべての応答に含める（`req_` + ULID）。監査証跡・アクセスログとの照合に使う |
| ページング | 一覧系は `cursor` と `page_size`（一覧 200 件まで、臨床データ・クエリ系 100 件まで）。応答は `items`・`next_cursor`（最後なら null）・`total` |
| 入力の検証 | すべての入力スキーマは `additionalProperties: false`。知らない引数はエラーにする |
| 出力 | MCP の `structuredContent` に `outputSchema` どおりの JSON を返す。あわせて `content` に日本語の短い要約（件数など）を入れる |
| 文字の扱い | 表示名は `{ja, en}`。ja は必須 |

### 5.1 エラー

ツールの失敗は、MCP の `isError: true` と次の `structuredContent` で返します。

```json
{"request_id": "req_...", "error": {"code": "PLAN_STALE", "message": "plan の作成後に下書きが更新されました。spec_get で最新を取得し、plan からやり直してください。", "details": {}}}
```

| コード | 意味 |
|---|---|
| `UNAUTHENTICATED` | トークンがない・期限切れ |
| `SCOPE_REQUIRED` | トークンに必要なスコープがない |
| `PERMISSION_DENIED` | 試験ロールに必要な権限がない |
| `NOT_AVAILABLE_IN_ENV` | その環境では使えないツール（通常は一覧に出ないので起きない） |
| `INVALID_INPUT` | 入力がスキーマに合わない |
| `FILTER_REQUIRED` | 絞り込み条件がない（データ系） |
| `NOT_FOUND` | 試験・症例・版などがない |
| `PLAN_NOT_FOUND` / `PLAN_EXPIRED` | plan がない・期限切れ（30 分） |
| `PLAN_DIGEST_MISMATCH` | plan_digest が plan と一致しない |
| `PLAN_OWNER_MISMATCH` | plan を作った人と apply する人が違う |
| `PLAN_STALE` | plan の作成後に対象が更新された |
| `PLAN_NOT_APPLICABLE` | plan にエラーがある・前提条件を満たさない |
| `PLAN_ALREADY_APPLIED` | 同じ plan は 2 回 apply できない |
| `RATE_LIMITED` | 呼び出しが多すぎる（既定: 利用者ごとに 1 分 120 回） |
| `INTERNAL` | 想定外のエラー。内容は返さず、`request_id` で運用者が調べる（詳細設計書 DS-01 3.2） |

---

## 6. AI に返すデータの変換規則（URS-MCP-007、URS-AI-002）

参照実装は `mcp/tools/ai_view.py`、テストベクトルは `mcp/tests/ai_view_cases.yaml`（49 ケース。うち値の変換 33、起点 5、クエリ文 11）です。**Rails の実装は全ケースで同じ結果を返すこと**を、ソフトウェアのテスト（OQ）の合格基準にします。

### 6.1 相対日の起点（Day 1）

試験ごとに spec の `study.ai` で決めます。

| 設定 | 既定 | 説明 |
|---|---|---|
| `reference_date` | 割付のある試験は `SYS.RANDDT`（割付日）、ない試験は `SYS.ENRLDT`（登録日） | システム値か date 型の項目 |
| `reference_fallback` | なし | 起点が未確定の症例（割付前・スクリーニング脱落など）で使う起点。割付日を起点にする試験は同意取得日の項目を推奨（なければ lint が警告） |

- 症例ごとに、`reference_date` に値があればそれを、なければ `reference_fallback` を使う。応答には `day_basis`（`reference` / `fallback` / `none`）を付ける。
- どちらもない症例の日付は `{"masked": true, "reason": "no_anchor"}` で返す。
- 割付のある試験の既定を割付日にしたのは、Visit ウィンドウ（Day 1 = 割付日）とエディットチェックの Day を AI の見る Day と一致させるため。

### 6.2 値の変換

| データ型・設定 | 返す値 | 例 |
|---|---|---|
| date | `{"dy": n}`。Day 1 = 起点、**Day 0 はない**（起点の前日は Day -1） | 割付日 2027-01-10 のとき 2027-02-07 → `{"dy": 29}` |
| partial_date（年月） | `{"dy_min", "dy_max", "precision": "month"}`（その月の初日〜末日の Day） | 2027-02 → `{"dy_min": 23, "dy_max": 50, "precision": "month"}` |
| partial_date（年のみ） | 同上で `precision: "year"` | 2026 → `{"dy_min": -374, "dy_max": -10, ...}` |
| 日付が全部不明（UNK など） | `{"unknown": true}` | |
| 未実施（`item_data.state = not_done`。DS-05） | `{"not_done": true}`（型によらない。識別情報の項目は伏せ字を優先） | |
| datetime | `{"dy": n, "time": "HH:MM"}` | |
| single_choice / multi_choice | `{"code", "decode"}`（複数選択は配列） | `{"code": "Y", "decode": "はい"}` |
| integer / float / time | そのまま | |
| text（既定） | `{"redacted": true, "present": true/false}`（記載の有無だけ） | |
| text（`ai_exposure: pass`） | 本文。ただし 6.4 の伏せ字をかける | |
| `identifiable: true`（既定） | `{"masked": true, "reason": "identifiable"}` | |
| `ai_exposure: mask` | `{"masked": true, "reason": "ai_exposure"}` | |
| 空欄 | `null` | |

- 日付項目は、`ai_exposure: pass` を指定しても相対日にする（多重防御）。lint もこの設定をエラーにする。
- 起点の日付そのものは返さない（起点は常に Day 1）。

### 6.3 盲検

割付群は CRF の項目ではなく、どのツールの出力スキーマにも存在しません（`arm`、`allocation`、`seed` などの名前を検査で禁止。9 章 R12）。盲検試験でも非盲検試験でも同じです。

### 6.4 自由記載の伏せ字

`ai_exposure: pass` の自由記載と、クエリの施設回答文には、次の置換をかけます（上から順に適用）。

| 置換後 | 対象 |
|---|---|
| `[メール]` | メールアドレス |
| `[電話]` | 0 から始まる、ハイフン区切りの電話番号 |
| `[日付]` | 和暦の年月日、西暦の年月日・年月、「3月15日」、「3/15」 |
| `[番号]` | 6 桁以上の数字（カルテ番号など） |

医学用語や短い数値（`Grade 3`、`ANC 450/μL` など）はそのまま残します。**この置換は日付・番号の形をした文字列しか検出できません（氏名は検出できない）。** そのため次のように運用します。

- **`pass` にする項目:** 医学用語・コードの自由記載（有害事象名、薬剤名、使用理由、疾患名、部位の詳細、病変 ID など）。crf-spec スキルの既定（確認事項 No.3）。
- **既定（`redact`）のままにする項目:** 中止理由の詳細、コメントなど、患者の事情や氏名が書かれうる文章。
- **クエリの施設回答文:** 伏せ字付きで返す（確認事項 No.4）。施設向けの EDC 利用案内に「クエリの回答に患者・職員の氏名を書かない」を入れる。

---

## 7. plan と apply

1. plan を呼ぶと、サーバは入力を検証し、差分・件数・検証結果を計算して **plan レコード**を保存する。plan レコードには、利用者、環境、ツール、正規化した入力、基準（`base_revision` など）、計算した変更、作成日時を持つ。
2. `plan_digest` = plan レコードの内容（正規化 JSON）の SHA-256。DB が保存のときに計算し、応答で返す（DS-08 6.2）。
3. AI は plan の要約を利用者に見せ、了承を得てから apply を呼ぶ（Claude Code の設定で apply は毎回確認にする。10 章）。
4. apply は次をすべて確認してから実行する。どれかに失敗したら何も変えずにエラーを返す。
   - plan が存在し、期限内（30 分）で、まだ apply されていない
   - `plan_digest` が plan レコードと一致する
   - plan を作った人と同じ利用者、同じ環境
   - plan の基準が今も最新（他の人の更新がない）
   - plan が `applicable: true`
5. apply は plan レコードに保存した変更をそのまま実行する（入力を再解釈しない）。実行した変更は、変更理由と「MCP・AI 支援」の印とともに監査証跡に記録する。
6. 確認と 1 回限りの適用は DB の関数 `mcp_plan_apply` が行い、MCP 経路の変更は apply 中の plan の中でだけ DB が通す（DS-08 6.3、6.4）。
7. plan レコードは、適用したか否かにかかわらず試験の保存期間まで残し、試験のアーカイブに含める（DS-08 決定 3）。

---

## 8. 監査証跡とアクセスログ（URS-MCP-003、008、URS-AUD-002、007）

MCP のすべての呼び出しで、次を記録します。

| 項目 | 内容 |
|---|---|
| request_id | 応答の `request_id` と同じ |
| 日時 | UTC とタイムゾーン |
| 利用者 | OAuth で認証した本人 |
| 操作経路 | `mcp` |
| クライアント | MCP の initialize で受け取ったクライアント名・版（例: Claude Code x.y.z） |
| AI の関与 | `ai_assisted`（MCP 経由の操作はすべて AI 支援として扱う） |
| ツール・環境 | ツール名、uat / production |
| 入力 | 変更系は入力全体、読み取り系は絞り込み条件 |
| 結果 | 成功・エラーコード、件数 |
| 返したデータ（読み取り系） | 返した症例 ID・フォームの一覧（アクセスログ） |
| プロトコル原本の取り出し | `protocol_get` の URL で取り出したとき（アクセスログ `protocol_download`。利用者・版・種類・ファイル名・大きさ・SHA-256・URL を発行した request_id。2026-12-14） |

apply で実際に変更した記録（定義、施設、ユーザー、下書き）には、通常の監査証跡（変更前後の値、変更理由）に加えて、操作経路 `mcp`・発生源 `ai_assisted`・plan_id を記録します。

---

## 9. 定義の検査規則（mcp_tools_check.py）

`python mcp/tools/mcp_tools_check.py --write` は、次の規則に 1 つでも違反があると生成を止めます。規則が違反を検出することは `mcp/tests/test_mcp_tools_check.py`（17 ケース）で確認しています。

| No | 規則 | 根拠 |
|---|---|---|
| R01 | ツール名は英小文字と `_`、64 文字以内、重複なし | MCP の命名制約 |
| R02 | kind・scope・permission・全環境の効果が定義済みの値 | 3 章 |
| R03 | 読取は read / none、plan・apply は direct / request / draft / none。**本番で direct は禁止** | URS-MCP-004 |
| R04 | apply ごとに対応する plan があり、名前・スコープ・権限・環境が一致。apply のない plan もない | URS-MCP-005 |
| R05 | apply の入力は `study`・`plan_id`・`plan_digest` だけ。出力に `effect` | URS-MCP-005 |
| R06 | plan の出力に `plan_id`・`plan_digest`・`applicable`・`validation` | URS-MCP-005、009 |
| R07 | 試験単位のツールは `study` が必須 | 3 章 |
| R08 | 入力スキーマは `additionalProperties: false` | 入力検証 |
| R09 | 出力に `request_id` | URS-MCP-003 |
| R10 | 一覧は `cursor`・`page_size`・`items`・`next_cursor` を持ち、上限は一覧 200、臨床データ・クエリ系 100 | URS-MCP-006 |
| R11 | 臨床データを返すツールはページングと絞り込み条件（`required` か `anyOf`）が必須 | URS-MCP-006、URS-AI-006 |
| R12 | 出力に割付群・割付表・シード・キット番号の名前（`arm`、`allocation`、`seed`、`kit_no` など）がない | URS-RND-008、010、URS-AI-005 |
| R13 | 臨床データ・クエリ系の出力に実日付（`format: date` / `date-time`）がない | URS-MCP-007、URS-AI-002 |
| R14 | title と description がある | AI がツールを選ぶため |
| R15 | 使われていない `$defs` は警告 | 保守性 |
| R16 | 入出力スキーマが JSON Schema 2020-12 として妥当 | |
| R17 | （R03 に含む）本番で臨床データを変えるツールがない | URS-DAT-006 |
| R18 | 件数の上限（下書き 50、行 500、テスト症例 50、spec 2 MB）が `limits` と一致 | URS-MCP-009 |

---

## 10. Claude Code 側の設定（運用リポジトリの .claude/）

MCP サーバができたら、運用リポジトリに次を置いて版管理します（URS-QMS-009）。URL は基本設計で決めます。

`.mcp.json`:

```json
{
  "mcpServers": {
    "edc-uat": {
      "type": "http",
      "url": "https://edc-uat.<組織のドメイン>/mcp",
      "oauth": { "clientId": "<UAT で登録した Claude Code 用のクライアント ID>" }
    },
    "edc-prod": {
      "type": "http",
      "url": "https://edc.<組織のドメイン>/mcp",
      "oauth": { "clientId": "<本番で登録した Claude Code 用のクライアント ID>" }
    }
  }
}
```

EDC は動的クライアント登録（DCR）を提供しないため、Claude Code 用のクライアントをシステム管理者が環境ごとに事前登録し、そのクライアント ID を書きます（基本設計書 8 章）。公開クライアント（PKCE 必須）なので、クライアントシークレットは書きません。

**確認結果（2026-12-02、Claude Code 2.1.334）:**

| 確認事項 | 結果 |
|---|---|
| `.mcp.json` の書き方 | 上の形で正しい。`claude mcp add --transport http --scope project --client-id <ID> --callback-port 53682 edc-uat <URL>` で生成される内容と一致した |
| EDC に登録するリダイレクト URI | `http://localhost:53682/callback`（`127.0.0.1` ではなく `localhost`、パスは `/callback`）。ポートを固定しないと毎回ランダムになり、事前登録と一致しない。**2026-12-23 に変更:** EDC は `localhost` のポートを問わないようにした（DS-02 11.1）。登録は `http://localhost/callback`、`--callback-port`・`callbackPort` は要らない |
| クライアントシークレット | 公開クライアントはクライアント ID だけでよい（シークレットは `.mcp.json` には書かれず、使う場合も各 PC の資格情報ストアに保存される） |
| 認可サーバの見つけ方 | Claude Code は RFC 9728（`/.well-known/oauth-protected-resource`）を先に見て、なければ RFC 8414（`/.well-known/oauth-authorization-server`）を見る。EDC は両方を公開する（基本設計書 8 章） |
| DCR がない場合 | `clientId` を書いておけば DCR を使わずに接続する。書いていないと「動的クライアント登録に対応していない」というエラーになる |
| ログイン | Claude Code の `/mcp` から、又は `claude mcp login edc-uat`。ログアウトは `claude mcp logout edc-uat`。設定の確認は `claude mcp get edc-uat` |
| 必要な版 | 2.1.231 以上（2.1.229 にはリダイレクト URI が `127.0.0.1` になる不具合があった）。運用リポジトリの CLAUDE.md に最低版を書く |
| PKCE | **対応している**（試作サーバで実機確認）。認可要求に `code_challenge`・`code_challenge_method=S256`・`resource` を付け、トークン要求で `code_verifier` を送る。要求するスコープは 5 つすべて |
| ツールの呼び出し | 試作サーバの読み取り 4 ツールを Claude Code から呼べた。応答の `content`（要約文＋JSON 文字列）と `structuredContent` の両方を受け取り、相対日・伏せ字のまま扱った |
| ログイン画面 | ログイン画面の CSP の `form-action` に `http://localhost:*`（試作では `http://localhost:53682`）を入れないと、ブラウザがログイン後のリダイレクトを止める（基本設計書 8 章） |

- Rails の実装（DS-08 17 章）にも、Claude Code 2.1.337 から同じ手順で接続できました（2026-12-05、開発の PC。ログイン・同意・`spec_plan` と `spec_apply` まで）。
- 固定ポートは 53682 に決めていましたが、2026-12-23 にやめました（DS-02 11.1）。認証の途中の Claude Code や rclone と受け口が重なると、次のログインを始められないためです。
- `claude mcp login` は対話できる端末で実行します（ブラウザで開く URL と、リダイレクト URL を貼り付ける入力欄が出ます）。
- Claude Code は、DCR の代わりにクライアント ID メタデータ文書（CIMD）を使う方式にも自動で対応しています。EDC は登録していないクライアントを拒否する方針のため、CIMD は使いません。
- `oauth.scopes` でトークンのスコープを絞れますが、UAT・本番とも 5 つのスコープをすべて使うため指定しません（ロールの権限で絞られる）。

`.claude/settings.json`（読取と plan は確認なし、apply は毎回確認）:

```json
{
  "permissions": {
    "allow": [
      "mcp__edc-uat__whoami", "mcp__edc-uat__study_get", "mcp__edc-uat__spec_get",
      "mcp__edc-uat__spec_validate", "mcp__edc-uat__spec_plan", "mcp__edc-uat__uat_check_run",
      "mcp__edc-prod__whoami", "mcp__edc-prod__subject_list", "mcp__edc-prod__form_data_get",
      "mcp__edc-prod__data_listing", "mcp__edc-prod__query_list", "mcp__edc-prod__query_draft_plan"
    ],
    "ask": [
      "mcp__edc-uat__spec_apply", "mcp__edc-uat__uat_testdata_apply", "mcp__edc-uat__release_apply",
      "mcp__edc-uat__site_apply", "mcp__edc-uat__user_apply",
      "mcp__edc-prod__site_apply", "mcp__edc-prod__user_apply", "mcp__edc-prod__query_draft_apply"
    ]
  }
}
```

（allow の一覧は抜粋です。サーバ完成時に全ツールで作り直します。）

---

## 11. 典型的な流れ

### 11.1 試験の初期構築（UAT）

1. `protocol_get` で登録済みのプロトコル原本を落とし、crf-spec スキルで原本から spec YAML を作り（`study.protocol` に版と `sha256`）、手元の `spec_lint.py` でエラー 0 件にする。
2. `whoami` で UAT に接続していることを確認する。
3. `spec_validate` → `spec_plan`（変更理由・根拠文書付き）→ 利用者が差分を確認 → `spec_apply`。
4. `spec.review` を持つ人が、`approval_url` の画面で AI 支援要素を要素ごとにレビューする（URS-PRT-005。変更した本人もレビューできる。DS-03 決定 12）。差し戻されたら `spec_review_list` で理由を読んで直す。レビューが済むまで UAT に展開できない。
5. `uat_testdata_plan`（EC テストを症例データにし、`expect` を付ける）→ `uat_testdata_apply` → `uat_check_run` で不一致 0 件を確認する。
6. `site_plan` / `site_apply`、`user_plan` / `user_apply` で UAT の施設とユーザーを用意し、画面で UAT を行う（試験の作成で UAT 用の施設 `T01`〜`T03` が準備中で入っている。DS-04 決定 9）。入力は運用マスタから `ops_lint.py --emit-mcp` で作る（spec ガイド 12.4。施設 → 利用者 → 施設の状態の順）。付与するロールは spec の `roles`（なければ標準のロール）から選ぶ。ロールは UAT 展開で spec から入る（spec ガイド 13 章）。
7. `release_plan(target: production)` で前提条件を確認 → `release_apply` で公開を申請。
8. 承認者が本番画面で電子署名し、公開する。

### 11.2 クエリの下書き（本番）

1. `whoami` で本番に接続していることを確認する。
2. `subject_list`（施設を指定）で対象症例を選ぶ。`kri_get` で優先する施設を決めてもよい。
3. `form_data_get` / `data_listing`（`where` で絞り込み）でデータを読み、矛盾を探す。基準・許容範囲はプロトコルで確かめる（`protocol_get` で本番の原本を落とす）。
4. `query_draft_plan`（判断理由・根拠付き）→ 利用者が要約を確認 → `query_draft_apply`。
5. DM が画面で下書きを承認（必要なら修正）し、施設へ発行する。
6. `query_draft_list` で採用率と却下理由を確認し、AI 支援の性能監視に使う。

---

## 12. 確認事項と決定（2026-12-02）

| No | 事項 | 決定 | 反映先 |
|---|---|---|---|
| 1 | **相対日の起点と URS-MCP-007 の文言**: URS は「同意日又は登録日を起点」 | 試験ごとに spec で設定する。既定は、割付のある試験は割付日、ない試験は登録日。割付前の症例用にフォールバックを指定できる | 6.1、spec（`study.ai`）。URS v0.4 で URS-MCP-007 を改訂済み |
| 2 | **本番の施設・ユーザー一括操作**: URS-MCP-004（本番は読取とクエリ下書きに限定）と URS-USR-004・URS-SITE-003（MCP で一括実行）の関係 | 本番では承認待ちの**申請を作るまで**。反映は画面での承認後 | 4 章（本番の効果 = 申請）。URS v0.4 で URS-MCP-004・URS-SITE-003・URS-USR-004 を改訂済み |
| 3 | **医学用語の自由記載** | 有害事象名・薬剤名・使用理由・疾患名・部位の詳細・病変 ID などは**伏せ字付きで渡す**（`ai_exposure: pass`）。文章の自由記載は既定（redact）のまま | 6.4、crf-spec スキル、spec ガイド 6 章、EX-001（9 項目）・サンプル（3 項目） |
| 4 | **施設の回答文**: 伏せ字は日付・番号の形しか検出できない | **伏せ字付きで返す**。施設向け案内で「回答に氏名を書かない」を周知する | 4.1 G、6.4 |
| 5 | **職員の個人情報**（`user_list` の氏名・ログイン） | **返してよい**（業務の情報で、使うのは職員本人のアカウント。2026-12-14 の決定で、URS v0.5 で Bedrock 東京をやめたことに合わせ、根拠を「Bedrock 東京・組織契約内」から改めた） | 変更なし |
| 6 | **公開申請の経路** | **UAT の MCP で申請し、本番画面で別の承認者が電子署名**（本設計のまま）。環境間の版の受け渡し方式は基本設計で決める | 変更なし |
| 7 | **クエリ文の日付**: AI は相対日しか知らない | 施設向けの文面では日付を**項目名で示す**（「転帰日が発現日より前」）。実日付・Day n は書かない。Day n は DM 向けの判断理由にだけ書く | 4.1 G、`tools.yaml`（除外理由 `day_in_text`）、`ai_view.check_query_text` とテスト 11 ケース。URS v0.4 で URS-QRY-008 を追加済み |
| 8 | **キット番号**（薬剤番号管理） | **保留**のまま。扱いが決まったら、出力の禁止名（R12）とツールに反映する | — |
| 9 | **plan の有効期限** | **30 分**。大きな spec の確認は、plan の前に CRF 仕様書（Excel）で済ませる | 7 章 |
| 10 | **フォームの状態**（DS-10 13 章 No.2） | **足す（ユーザー、2026-12-04）。** `form_data_get` の 1 つにまとめた `status`（未入力〜ロック）を、入力状態 `status`・フリーズとロック `lock`・署名 `signed`・SDV `sdv` に分けて必須にした。`subject_list` に `lock`・`signed`・`forms_unsigned`・`forms_sdv_pending` を足した | 4.1 F、`tools.yaml`（`LockLevel`）、試作の出力 |

---
## 13. 成果物と使い方

| ファイル | 内容 |
|---|---|
| `mcp/schema/tools.yaml` | ツール定義の正本（入出力・権限・環境） |
| `mcp/schema/generated/tools.uat.json`、`tools.production.json` | MCP の `tools/list` で返す定義（生成物。手で直さない） |
| `mcp/schema/generated/policy.json` | Rails の認可表（生成物） |
| `mcp/tools/mcp_tools_check.py` | 定義の検査と生成 |
| `mcp/tools/ai_view.py` | AI に返す値の変換の参照実装 |
| `mcp/tests/test_mcp_tools_check.py` | 検査規則の検出テスト（17 ケース） |
| `mcp/tests/ai_view_cases.yaml`、`test_ai_view.py` | 変換とクエリ文検査のテストベクトル（49 ケース）と実行スクリプト。Ruby 版の試作 `mcp/prototype_rb/` も同じベクトルで全件一致 |
| `mcp/prototype/` | 認可と読み取り 4 ツールの試作サーバ（Python 標準ライブラリ）とテスト。使い方は同フォルダの README.md |

```powershell
python mcp\tools\mcp_tools_check.py --write
python mcp\tests\test_mcp_tools_check.py
python mcp\tests\test_ai_view.py
```

spec 側の関連変更（本設計に合わせて追加）:
- `study.ai.reference_date` にシステム値（`SYS.RANDDT` / `SYS.ENRLDT`）を書けるようにし、`reference_fallback` を追加した。
- lint: 起点の検査（存在、型、割付のない試験での `SYS.RANDDT`、割付日以外を起点にした場合の警告、フォールバックがない場合の警告）、日付項目の `ai_exposure: pass` をエラーに。
- EX-001 とサンプル試験の起点を割付日（フォールバック: 同意取得日）に変更した。
- 医学用語・コードの自由記載を `ai_exposure: pass` にした（EX-001 9 項目、サンプル 3 項目）。lint は自由記載の pass を警告から情報表示に変更した。

<details>
<summary>改訂履歴（クリックで展開）</summary>

今の版 1.10 はドラフト。日付は、元の文に改訂の日付が書かれているものだけ（ないものは「—」）。0.1 の日付は作成日。

| 版 | 日付 | 内容 |
|---|---|---|
| 0.1 | 2026-12-02 | 初版。 |
| 0.2 | — | 確認事項 9 件を決定（12 章）。クエリ文の日付は項目名で書く規則と除外理由 `day_in_text` を追加。医学用語・コードの自由記載を伏せ字付きで渡す方針を追加。 |
| 0.3 | 2026-12-04 | `form_data_get`・`subject_list` にフォーム・症例のフリーズ・ロック・署名・SDV の状態を足した（12 章 No.10。DS-10 13 章 No.2）。 |
| 0.4 | 2026-12-04 | 運用マスタからの `site_plan`・`user_plan` の入力の作り方（spec ガイド 12 章、`design/open_items.md` OI-B14）を 11.1 に足した。 |
| 0.5 | 2026-12-04 | ロールと教育訓練の要件は spec に書いて管理し、公開で反映すること（OI-A11）を 4.1 の E と 11.1 に足した。 |
| 0.6 | 2026-12-04 | `study.read` の範囲の変更（DS-01 5.1）。`study.read` を施設を限って付与された人には `site_list` がその施設だけを返すことを 4.1 の E に足した。 |
| 0.7 | 2026-12-05 | Rails の実装（DS-08 17 章）に合わせて `tools.yaml` の値の候補を 2 か所直した。`whoami` の `env` に開発の環境 `dev` を足した（ツールの公開は UAT と同じ）。 |
| 0.7（続き） | 2026-12-05 | `study_list` の `status`（入力の絞り込みと出力）を DB の値 `setup`・`active`・`closed`・`archived`・`disposed`（DS-13 4 章）に合わせた（前は `locked` があり、`archived`・`disposed` がなかった）。 |
| 0.7（続き） | 2026-12-05 | 10 章に、Rails の実装への Claude Code 2.1.337 の実機からの接続の結果を足した。 |
| 0.8 | — | Rails の実装（DS-08 18 章）に合わせて、`data_listing` の `where` で参照できる項目を限り、`form_data_get` の `rows` に行番号を付けた（4.1 の F、`tools.yaml`）。 |
| 0.9 | — | `uat_check_run` の照合の規則と `summary.not_evaluated` を 4.1 の C と `tools.yaml` に足した。 |
| 1.0 | 2026-12-12 | `spec_review_list`、未レビューの AI 支援要素が残る下書きは UAT に展開できないこと（DS-03 決定 13・14）を 4 章・4.1 の B・11.1 に足した。 |
| 1.1 | 2026-12-13 | 公開の申請の前提条件に公開版からの変更（`has_changes`）を足し、本番の結果を本番の結果の知らせで UAT に戻すこと（DS-11 決定 6・10）を 4.1 の D に足した。 |
| 1.2 | 2026-12-14 | URS v0.5 の URS-AI-001（利用者ごとの Claude のアカウントで使い、Bedrock をやめた）に合わせて 1 章の前提と 12 章 No.5 の根拠を直した。 |
| 1.3 | 2026-12-14 | 同じ日の決定で、プロトコル原本を MCP で渡す `protocol_get`（UAT と本番、5 分・1 回かぎりの URL、アクセスログだけに残す。DS-03 決定 16）を 4 章・4.1 の A と B・8 章・11 章に足した。 |
| 1.4 | 2026-12-16 | 施設を試験ごとに持つようにした（DS-04 3.1）ことを 4.1 E に反映。 |
| 1.5 | 2026-12-16 | 試験の作成で UAT 用の施設 T01〜T03 が入ること（DS-04 決定 9）を 11.1 に足した。 |
| 1.6 | 2026-12-16 | 本番の `user_apply` の申請も、施設と同じく画面で直せる人（試験の `user.manage`。申請した本人も可）が確かめて反映することにした（4.1 E、DS-04 0.11）。 |
| 1.7 | 2026-12-17 | `kri_get` を作り、値（画面・CSV と同じ、基準日と猶予日数は固定、値のない指標は返さない）と権限（試験全体の `kri.read`）を 4.1 H に書いた（DS-12 決定 31）。 |
| 1.8 | 2026-12-19 | 教育訓練を EDC の外にした決定（DS-01 5.2）で、`user_list` の `training_complete` と `user_plan` の要約の `inactive_until_training` をなくした（4.1 E、11.1）。 |
| 1.9 | 2026-12-22 | 冒頭の対応する要求を URS v0.10 にそろえた（段階 26）。 |
| 1.10 | 2026-12-23 | 固定ポートをやめた（10 章）。 |

</details>
