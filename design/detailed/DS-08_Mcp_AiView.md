# DS-08 MCP サーバと AI ビュー（Mcp・AiView）詳細設計書

| 項目 | 内容 |
|---|---|
| 文書番号 | EDC-DS-08 |
| 版 | 0.23 |
| 作成日 | 2026-12-03 |
| 上位文書 | 基本設計書（design/basic_design.md）8 章、MCP ツール設計書（`mcp/docs/mcp_tool_design.md`）、URS v0.10 の URS-MCP-001〜009、URS-AI-001〜007、URS-AUD-007 |
| 前提 | DS-01 共通基盤（`app.*` の文脈・`access_logs`・監査証跡）、DS-02 Identity（Doorkeeper・アクセストークン 15 分）、DS-03〜DS-07（MCP から呼ぶサービスと表） |
| 後続 | DS-09 Randomization（割付群を MCP に出さない確認）、DS-11 Release（`release_plan` / `release_apply`）、DS-12（アクセスログの画面・出力）、DS-13 アーカイブ（`mcp_plans` を含める） |
| DDL | `ddl/08_mcp.sql`（テスト `ddl/tests/09_mcp_test.sql`） |
| 試作 | `mcp/prototype/`（Python。OAuth と Claude Code の実機確認）、`mcp/prototype_rb/`（Ruby。公式 SDK の評価。README に結果） |

## 目次

- [1. 決定事項](#1-決定事項)
- [2. 範囲と環境](#2-範囲と環境)
- [3. 構成](#3-構成)
- [4. 呼び出しの流れ](#4-呼び出しの流れ)
- [5. SDK の使い方](#5-sdk-の使い方)
- [6. plan と apply（MCP 設計書 7 章）](#6-plan-と-applymcp-設計書-7-章urs-mcp-005009)
- [7. 読み取りの記録と 1 日の読み取り数（決定 2、8）](#7-読み取りの記録と-1-日の読み取り数決定-28)
- [8. AI ビュー変換（AiView::Transform）](#8-ai-ビュー変換aiviewtransform)
- [9. 流量・大きさ・時間](#9-流量大きさ時間)
- [10. 記録の対応（MCP 設計書 8 章）](#10-記録の対応mcp-設計書-8-章)
- [11. 表](#11-表)
- [12. テスト](#12-テスト)
- [13. 要求・規制との対応](#13-要求規制との対応)
- [14. 試作で分かったこと](#14-試作で分かったこと)
- [15. 実行結果](#15-実行結果)
- [16. 残る確認事項](#16-残る確認事項)
- [17. 実装の記録（MCP サーバの骨格と試験定義のツール、2026-12-05）](#17-実装の記録mcp-サーバの骨格と試験定義のツール2026-12-05)
- [18. 実装の記録（症例データの読み取り・AI ビュー・UAT のテストデータと展開、2026-12-08）](#18-実装の記録症例データの読み取りai-ビューuat-のテストデータと展開2026-12-08)
- [19. 実装の記録（UAT でのチェックの試行、2026-12-08）](#19-実装の記録uat-でのチェックの試行2026-12-08)
- [20. 実装の記録（16 章の決定の反映、2026-12-08）](#20-実装の記録16-章の決定の反映2026-12-08)
- [21. 実装の記録（AI の変更のレビューのツール、2026-12-12）](#21-実装の記録ai-の変更のレビューのツール2026-12-12)
- [22. 実装の記録（環境ごとの MCP の登録と、本番で試験の設定を変えられないことの確かめ、2026-12-13）](#22-実装の記録環境ごとの-mcp-の登録と本番で試験の設定を変えられないことの確かめ2026-12-13)
- [23. 実装の記録（段の割付日、2026-12-17）](#23-実装の記録段の割付日2026-12-17)
- [24. 実装の記録（利用者の道具、2026-12-19）](#24-実装の記録利用者の道具2026-12-19)
- [25. 実装の記録（警告の目安の画面と作業表の掃除、2026-12-22）](#25-実装の記録警告の目安の画面と作業表の掃除2026-12-22)

---

## 1. 決定事項

| No | 事項 | 決定 | 決めた人・日 |
|---|---|---|---|
| 1 | MCP の Ruby SDK（基本設計書 決定 4） | **公式 SDK（`mcp` gem）を使う。** Ruby の試作（`mcp/prototype_rb/`）で、Streamable HTTP・Bearer トークンの確認・保護リソースのメタデータ・利用者ごとのツール一覧・出力スキーマの検証を SDK で満たし、Python 試作と同じテスト（44 項目）と AI ビューの共通テストベクトル（49 件）が通った。入力の検査とエラーの形だけは SDK に任せない（決定 5） | ユーザー（試作して評価）、2026-12-03 |
| 2 | 1 日の読み取り数の上限 | **止めずに警告と通知。** 1 人が 1 日に MCP で読んだ症例数が試験ごとの目安（既定 500 例）を超えたら、読み取りは続けたまま、アクセスログに印を付け、警告の出来事を記録し、試験の管理者にメールで知らせる（1 日 1 回） | ユーザー、2026-12-03 |
| 3 | plan の記録の保存 | **すべて試験の保存期間まで。** 適用した plan も、適用しなかった plan（期限切れ・エラー）も消さずに残し、試験のアーカイブに含める | ユーザー、2026-12-03 |
| 4 | 接続の形 | SDK の Streamable HTTP を**ステートレス**（`stateless: true`、`enable_json_response: true`）で使う。セッションを持たないため、ALB の後ろで複数台にでき、再起動で接続が切れない | 本書 |
| 5 | 入力の検査 | SDK の既定の検査を止め（`MCP::Tool::InputSchema` の子クラス）、`Mcp::Dispatcher` が json_schemer で検査して `INVALID_INPUT`（箇所付き）を返す。SDK の検査は文面だけのエラーを返し、MCP 設計書 5.1 の形（`error.code`・`request_id`）にならないため | 本書 |
| 6 | plan の digest | **DB が計算する。** plan を保存するとき、トリガが内容の正規形の SHA-256 を `digest` に入れる。アプリは計算しない（Ruby と DB で正規形を合わせる必要がない） | 本書 |
| 7 | MCP 経路の変更の確認 | **DB が確かめる。** 経路が `mcp` の変更（監査証跡・plan の ID を持つ表）は、同じトランザクションで `mcp_plan_apply` が適用の印を付けた plan の中でだけ通す。アプリの不具合で plan を経ない変更が起きても DB が止める | 本書 |
| 8 | 数える読み取り | 値を返すツール（`form_data_get`・`data_listing`）が返した症例だけを数える。一覧（`subject_list`）・逸脱・クエリの読み取りは記録するが数えない。日の区切りは日本時間 | 本書 |
| 9 | 警告の宛先 | その試験で `alert.receive`（試験の管理者への知らせ。2026-12-16 に `change.approve` から名前を変えた）を持つ利用者（試験の管理者）。本文に症例番号・臨床データを書かない（基本設計書 決定 6） | 本書（16 章 No.1） |
| 10 | `spec_apply` の効果 | **下書きの新しい改訂（AI 支援・未レビュー）。** 応答の `approval_url` に、その改訂の「AI の変更とレビュー」のタブ（要素ごとのレビュー）の URL を返す。差し戻されたら、Claude Code は `spec_review_list` で理由を読む（DS-03 決定 8・13・14、8.4）。同じ日の初めの決定（AI の下書きを作り DM が採用する）は、取りやめた | ユーザー、2026-12-12 |
| 11 | Claude Code の使い方 | Claude Code は EDC の外で、利用者の個人の Claude のアカウントで、別のウィンドウで使う（EDC のサーバは AI を呼ばない）。画面のサイドバーの「Claude Code を開く」は、PC の起動用プログラム（決定 13）か Claude Code の deep link（`claude-cli://open`）で新しいターミナルに開く。依頼文は渡さない（URL に症例のデータを載せない）。作業フォルダは押すたびに確かめる（DS-03 決定 6） | ユーザー、2026-12-12 |
| 12 | MCP を使える人と試験 | **AI の下書きを作れる権限（`spec.define` か `query.draft`）を持つ試験だけ。** MCP のツールは、その権限を持つ試験だけを対象にし、ほかの試験は MCP からは見えない（試験の一覧に出さない。ロールのある試験を指定したら `PERMISSION_DENIED`「この試験は MCP では使えません」、ロールのない試験は今までどおり `NOT_FOUND`）。（続きは表の下） | ユーザー、2026-12-12 |
| 13 | 環境ごとの MCP の登録と認可 | **Claude Code には環境（開発・UAT・本番）ごとに別の名前で登録し、それぞれでログインして認可する。** 名前は `config/mcp.yml` の `oauth.claude_code.server_names`（`edc-dev`・`edc-uat`・`edc-prod`）。（続きは表の下） | ユーザー、2026-12-13・2026-12-23 |

**表の続き:**

- **No.12 MCP を使える人と試験**（決定の続き）:
  - どの試験でも持たない人には、トークンがあってもツールの一覧を空にし、呼び出しも断る（一覧をすり抜けた呼び出しも `Mcp::Dispatcher` が断る）。
  - OAuth の同意の画面は変えない。
  - 画面の「Claude Code を開く」とサイドバーの「MCP の接続」も同じ規則で出す（試験の画面ではその試験で、ほかの画面ではどれかの試験で判定）。
  - 例: 試験 A で CRC、試験 B で DM の人は、B だけで MCP を使え、A の画面にはボタンを出さない。
  - 標準のロールでは DM だけが使える（施設の権限 `site.manage` や `release.request` だけの人、モニター・LEAD_DM・統計担当は使えない）。
- **No.13 環境ごとの MCP の登録と認可**（決定の続き）:
  - 認可（OAuth の認可とトークン）は環境ごとの DB にあり、ほかの環境の認可では使えない（MCP の URL・issuer も環境ごと）。
  - 「Claude Code を開く」の窓と「MCP の接続」（接続中のアプリ）の画面に、この環境の名前・MCP の URL・登録のコマンド（`claude mcp add …`）を出して、ほかの環境の MCP との取り違えを防ぐ。
  - **「Claude Code を開く」は、押した環境の MCP だけをつなぐ（2026-12-23）:** PC に準備した起動用プログラム（`tools/claude_launcher`。`edc-claude://open`）が、選んだ作業フォルダで `claude --mcp-config` を使って起動する。
  - どのフォルダでも使え、Claude Code への登録は要らない。
  - リンクで受け取るのは環境の名前とフォルダだけで、つなぐ先の URL は PC に置いたファイルから読む（リンクはどのサイトからも作れるため）。
  - Claude Code の deep link では MCP を選べないため、別に作った。
  - 起動用プログラムを使わないときは、作業フォルダだけに登録する（`--scope local`）。
  - 本番では試験の設定（spec）を変えるツールを公開しない（3 章の表。決定 13 の確かめは 22 章）。

---

## 2. 範囲と環境

| 機能 | UAT | 本番 |
|---|---|---|
| `/mcp`（Streamable HTTP、OAuth 2.1 のリソースサーバ） | ○（33 ツール） | ○（22 ツール） |
| 読み取り系ツール（AI ビュー変換を通す） | ○ | ○ |
| plan / apply | 即時反映・下書き | 申請・下書き（即時反映はない。URS-MCP-004） |
| 1 日の読み取り数の警告 | ○ | ○ |

- 認可サーバ（ログイン・PKCE・トークン発行・メタデータ RFC 8414）は DS-02 の Doorkeeper です。本書はリソースサーバ側（`/mcp`）を扱います。
- ツールの一覧・入出力は MCP 設計書と `tools.yaml`（生成物 `generated/tools.<env>.json`・`policy.json`）を正とします。本書に写しません。

---

## 3. 構成

| 部品 | 役割 |
|---|---|
| `Mcp::Endpoint` | `config/routes.rb` で `/mcp` に mount する Rack アプリ。SDK の `ProtectedResourceMetadataMiddleware`（RFC 9728）と `StreamableHTTPTransport` を組み立てる |
| `Mcp::TokenVerifier` | SDK の `token_verifier`。Doorkeeper の `oauth_access_tokens`（DS-02）をハッシュで引き、失効・期限・リソース（`resource`）を確かめ、`MCP::Server::OAuth::AccessToken` を返す |
| `Mcp::Server` | 起動時に `generated/tools.<env>.json` を読み、ツールごとに `MCP::Tool.define` を作る。`tools_list_handler` で利用者に見えるツールだけを返す |
| `Mcp::Policy` | `policy.json` を読み、スコープ・権限・環境の効果・絞り込みの要否を答える（ツールごとの権限を Ruby のコードに書かない。MCP 設計書 3 章） |
| `Mcp::InputSchema` | SDK の入力検査を止める子クラス（決定 5） |
| `Mcp::Dispatcher` | ツールの呼び出しの共通処理（4 章）。ハンドラを呼び、エラーを MCP 設計書 5.1 の形にする |
| `Mcp::Tools::*` | ツールごとのハンドラ。DS-03〜DS-07 のサービスを `channel: :mcp, origin: :ai_assisted` で呼ぶだけ（URS-MCP-002） |
| `Mcp::PlanStore` | `mcp_plans` の作成と `mcp_plan_apply` の呼び出し（6 章） |
| `Mcp::ReadLog` | `mcp_record_read` で読み取りを記録し、警告が初めて出たら通知のジョブを積む（7 章） |
| `Mcp::RateLimiter` | 利用者ごとの呼び出し回数（9 章） |
| `AiView::Transform` | AI に返す値の変換（8 章）。`mcp/tools/ai_view.py` の Ruby 版 |
| `Mcp::ReadWarningMailer` | 1 日の読み取り数の警告メール（SES） |

---

## 4. 呼び出しの流れ

1. **HTTP**（SDK）: Host・Origin の確認（DNS リバインディング対策。許すのは環境の FQDN だけ）→ Bearer トークンの確認（`Mcp::TokenVerifier`。無効なら 401 と `WWW-Authenticate: Bearer resource_metadata=…`）→ JSON-RPC の解析。
2. **tools/list**（SDK → `tools_list_handler`）: 環境で公開 ∩ トークンのスコープ ∩ 利用者のいずれかの試験ロールの権限、で絞ったツールを返す。tools/call も同じ一覧でツールを探すため、見えないツールは呼べない（JSON-RPC エラー -32602）。
3. **tools/call**（`Mcp::Dispatcher`）。上から順に確かめ、最初に失敗したもののエラーを返す。
   | 順 | 確認 | エラー |
   |---|---|---|
   | 1 | 流量（9 章） | `RATE_LIMITED` |
   | 2 | トークンのスコープ | `SCOPE_REQUIRED` |
   | 3 | 絞り込み条件（`filter_required` のツール） | `FILTER_REQUIRED` |
   | 4 | 入力スキーマ（json_schemer。最大 10 件の箇所と理由） | `INVALID_INPUT` |
   | 5 | 試験の存在と試験ロールの有無 | `NOT_FOUND`（権限のない試験も同じ。試験の存在を漏らさない） |
   | 6 | 試験ロールの権限（`policy.json` の `permission`） | `PERMISSION_DENIED` |
4. DB の文脈（DS-01 4.2）を入れる: `app.user_id`、`app.study_ids`（`Access::Scope`）、`app.channel = mcp`、`app.origin = ai_assisted`、`app.request_id`（応答と同じ `req_` + ULID）。`app.mcp_plan_id` は空にし、apply のときは DB の関数が入れる（6.3）。
5. ハンドラを呼ぶ。読み取り系は読み取り専用レプリカで読み、`AiView::Transform` を通し、主 DB で `mcp_record_read` を呼んでから返す（記録に失敗したらデータを返さず `INTERNAL`）。
6. 応答: `structuredContent`（`outputSchema` どおり。SDK が検証する）と `content`（日本語の短い要約と、古いクライアント向けに同じ JSON の本文）。

**DB のエラーの変え方**

| SQLSTATE・メッセージ | MCP のエラー |
|---|---|
| メッセージが `PLAN_…:` で始まる | そのコード（`PLAN_NOT_FOUND` など） |
| メッセージが `NOT_AVAILABLE_IN_ENV:` で始まる | `NOT_AVAILABLE_IN_ENV` |
| 42501 | `PERMISSION_DENIED`（メッセージが `SOD_VIOLATION` で始まるものは `SOD_VIOLATION`） |
| 23514 | `INVALID_INPUT` |
| 23505 | `PLAN_STALE`（改訂番号の衝突） |
| 55000 | `PLAN_NOT_APPLICABLE` |
| その他 | `INTERNAL`（内容は返さない。`request_id` で運用者が調べる） |

---

## 5. SDK の使い方

| 設定 | 値 | 理由 |
|---|---|---|
| `gem "mcp"` | `Gemfile.lock` で版を固定（評価した版は 1.12.0） | 1.x で更新が速い。上げるときは 12 章のテストを通す |
| `StreamableHTTPTransport` | `stateless: true`、`enable_json_response: true`、`allowed_hosts`（環境の FQDN）、`token_verifier`、`resource_metadata`、`max_request_bytes`（4 MB。spec YAML 2 MB の上限に余裕を持たせる） | 決定 4 |
| `MCP::Configuration` | `validate_tool_call_arguments: false`、`validate_tool_call_results: true`、`instrumentation_callback`（メソッド・ツール名・所要時間・クライアント名を運用ログへ。引数・結果は入れない）、`exception_reporter`（CloudWatch へ。`RequestHandlerError` は WARN） | 決定 5。存在しないツールの呼び出しは利用者の誤りで障害ではないため |
| 保護リソースのメタデータ | `resource` = `https://<環境の FQDN>/mcp`、`authorization_servers` = 同じ FQDN（Doorkeeper）、`scopes_supported` = `policy.json` のスコープ | MCP の認可仕様 |
| `instructions` | 「最初に whoami で接続先を確認する」「日付は相対日で返り、実日付は返らない」 | MCP 設計書 2 章 |

- SDK の引数は記号のキーで渡るため、Dispatcher の入口で文字列のキーに戻します（JSON と同じ形で検査・記録する）。
- `Mcp::InputSchema` は SDK の内部メソッド（`missing_required_arguments`・`validate_arguments`）を上書きします。SDK を上げるたびに 12 章の「入力の検査」のテストで動きを確かめます。

---

## 6. plan と apply（MCP 設計書 7 章、URS-MCP-005、009）

### 6.1 plan を作るツール

`mcp_plan_tools` に、plan のツール・対応する apply のツール・権限・環境ごとの効果を持ちます（`policy.json` の写し。ずれていないことを RSpec で確かめる）。

| plan | 権限 | UAT | 本番 |
|---|---|---|---|
| `spec_plan` | spec.define | 下書き（AI の下書き。2026-12-12 の決定 10 で即時反映から変えた） | —（作れない） |
| `uat_testdata_plan` | uat.test | 即時反映 | — |
| `release_plan` | release.request | 即時反映 | — |
| `site_plan` | site.manage | 即時反映 | 申請 |
| `user_plan` | user.manage | 即時反映 | 申請 |
| `query_draft_plan` | query.draft | 下書き | 下書き |

### 6.2 plan の記録

1. plan のハンドラは、対応するサービスの「計算だけ」（差分・件数・検証。業務データを変えない）を呼び、結果を `mcp_plans` に INSERT します（番号 `pln_` + ULID はアプリが付ける）。
2. DB のトリガが次を入れます（アプリの値は使わない）: 作成者（`app.user_id`）、環境（`edc_env()`）、効果（6.1）、作成日時、期限（作成から 30 分）、`request_id`、**digest**（決定 6）。
3. digest = `sha256:` + 正規形の SHA-256。正規形は `mcp_plan_canonical()`（番号・試験・ツール・環境・効果・入力・基準・変更・検証結果・適用可否・作成者・作成日時・期限の jsonb の文字列表現。日時は UTC のマイクロ秒まで）。
4. DB は、経路が MCP であること、plan を作るツールであること、その環境で公開していること（`NOT_AVAILABLE_IN_ENV`）、権限、アーカイブした試験でないことを確かめます。
5. 応答: `plan_id`、`plan_digest`、`expires_in_minutes`（30）、`applicable`、`validation`、`effect`、変更の要約。

### 6.3 apply

apply のハンドラは、主 DB の 1 つのトランザクションで次を行います。どこかで失敗したらトランザクションごと戻り、plan は未適用のまま残ります（期限内なら同じ plan をもう一度 apply できる）。

1. `SELECT * FROM mcp_plan_apply(study, plan_id, plan_digest)`。DB が次の順に確かめます。
   | 順 | 確認 | エラー |
   |---|---|---|
   | 1 | 試験スコープ内にあり、同じ環境の plan | `PLAN_NOT_FOUND` |
   | 2 | plan を作った人 | `PLAN_OWNER_MISMATCH` |
   | 3 | 未適用（行ロックで同時の apply を直列にする） | `PLAN_ALREADY_APPLIED` |
   | 4 | 期限内（作成から 30 分） | `PLAN_EXPIRED` |
   | 5 | `plan_digest` が一致し、内容から計算し直した digest とも一致 | `PLAN_DIGEST_MISMATCH` |
   | 6 | `applicable` が true | `PLAN_NOT_APPLICABLE` |
   | 7 | 今も権限を持つ | `PERMISSION_DENIED` |
   通れば適用の印（`applied_at`・`applied_request_id`・`applied_xid` = このトランザクション）を付け、`app.mcp_plan_id` をこのトランザクションに入れ、plan の行を返します。
2. サービスが plan の基準（`base`。下書きの改訂番号など）を今の値と比べます。違えば `PLAN_STALE`（トランザクションを戻す）。
3. サービスが plan の `changes` を**そのまま**実行します（入力を再解釈しない）。効果が申請なら `change_requests`、下書きなら `query_drafts` に書きます。
4. 監査証跡には、経路 `mcp`・発生源 `ai_assisted`・`mcp_plan_id` が DB の文脈から入ります（DS-01 7.4）。

### 6.4 DB による確認（決定 7）

| 表 | 確認 |
|---|---|
| `audit_events` | 経路が `mcp` の記録は、その試験・その操作者の、このトランザクションで apply した plan の ID を持つこと。全体の区画（試験 0）には書けない（2026-12-05 に `site_plan` の apply の中だけ施設マスタの新規登録のために許したが、2026-12-16 に施設マスタをなくしたので外した。DS-04 3.1）。すべての変更は監査証跡に残るため、ここが MCP の変更の最後の網になる |
| `query_drafts` | 経路が MCP なら、apply 中の `query_draft_plan` の中であること |
| `study_versions` | 同じく `spec_plan` か `release_plan` |
| `change_requests` | 同じく `site_plan` か `user_plan` |
| `pending_invitations` | 同じく `user_plan`（本人確認待ち。2026-12-19）。画面の経路からは、このトランザクションで本人が承認した `user_bulk` の申請からだけ作れる。招待・取り消しは画面の人だけ（DS-02 9.2） |

- 別の人の plan、前のトランザクションで適用した plan、別のツールの plan の ID を文脈に入れても通りません。
- 画面（経路 `web`）と system の変更には plan は要りません。
- **例外（2026-12-08、0.6。同じ日に今の形と決めた）:** UAT のチェックの試行（`uat_check_run`。tools.yaml では `kind: read`）は plan なしで `check_runs`（`kind = uat_trial`）と `check_trial_results` を書きます（DS-06 8 章）。`audit_events` の確認は、対象が `uat_trial` の `check_runs` である `check_run.request`・`check_run.finish` だけを plan なしで通します。試行の記録はクエリ・判定の記録・臨床データを変えず、`check_runs` のトリガが UAT（と開発）だけに限り、`check_trial_results` はテスト症例だけに限ります。ほかの種類の実行（`nightly`・`manual` など）の監査証跡を経路 `mcp` で書くことは、これまでどおり拒否します（`09_mcp_test.sql` で確かめた）。

### 6.5 保存とアーカイブ（決定 3）

- `mcp_plans` は試験の保存期間まで残します。アプリには UPDATE・DELETE の権限を与えず、所有者でも内容の変更・削除・TRUNCATE はトリガが拒否します（適用の印を 1 回付けることだけができる）。
- 期限切れ・エラーありで適用しなかった plan も残ります（AI が何を提案し、人が何を適用しなかったかの記録になる）。
- 試験のアーカイブ（DS-13）は、`mcp_plans` を試験ごとに JSON Lines で出力して外部保管に含めます。件数が少ないためパーティションにはしません（`query_drafts` と同じ）。アーカイブ後の削除は DS-13 の管理タスク（`edc_migrator`）で行います。
- plan の入力には spec YAML 全体などが入ります（上限 8 MB）。臨床データの値は AI ビュー変換後のもの（`query_draft_plan` の根拠）だけです。

---

## 7. 読み取りの記録と 1 日の読み取り数（決定 2、8）

1. 読み取り系ツールは、応答を返す前に `mcp_record_read(試験, ツール, 絞り込み条件, 返した症例 ID, フォーム, 数えるか, クライアント)` を呼びます。アプリは MCP の読み取りの記録にこの関数だけを使います（`access_logs` に直接書かない。RSpec で確認）。
2. DB は `access_logs` に `data_read` を 1 行書きます。`returned` には症例 ID・フォーム（`SCR/DM` の形）と、数える読み取りではその日の症例数（`subjects_today`）と警告の印（`daily_warning`）を入れます。値そのものは入れません（DS-01 8 章）。
3. 数える読み取り（決定 8）では、利用者・試験・日（日本時間）ごとに、読んだ症例を重複なく数えます（作業表 `mcp_daily_reads`・`mcp_daily_read_totals`）。同じ利用者の同時の読み取りは集計の行のロックで直列にします。
4. 数が試験の目安（`studies.mcp_daily_read_warn`、既定 500）を**初めて**超えたとき、DB は警告の出来事 `mcp_read_warning`（その日の数・目安）を `access_logs` に書き、関数は `first_warning = true` を返します。読み取りは止めません。
5. アプリは `first_warning` のとき `Mcp::ReadWarningMailer` のジョブを積みます。

| 項目 | 内容 |
|---|---|
| 宛先 | その試験で `alert.receive` を持つ有効な利用者（決定 9） |
| 本文 | 試験名、利用者の氏名とログイン ID、その日の症例数と目安、アクセスログの画面へのリンク。**症例番号・臨床データは書かない** |
| 回数 | 利用者・試験・日ごとに 1 回 |

6. 目安は試験の設定画面で試験の管理者が変えます（変更は理由と一緒に監査証跡に残る）。変えられるのは `alert.receive` を持つ人（標準のロールでは LEAD_DM）だけです。データを読む DM が、自分への警告を緩められないようにするためです。準備中・実施中の試験だけで変えられます。
7. 作業表は記録の正ではありません（正は `access_logs`）。worker が毎日 `mcp_daily_reads_prune` で 7 日より前の行を消します（`edc:jobs:mcp_reads_prune`）。

---

## 8. AI ビュー変換（`AiView::Transform`）

- 規則は MCP 設計書 6 章です。参照実装は `mcp/tools/ai_view.py`、Ruby の試作 `mcp/prototype_rb/lib/ai_view.rb` で移植の形を確かめました（共通のテストベクトル 49 件がすべて一致）。本実装はこの移植を元にし、`mcp/tests/ai_view_cases.yaml` の全ケースで同じ結果になることを OQ の合格基準にします。
- Ruby の正規表現は既定で `\d`・`\w`・`\s`・`\b` が ASCII だけのため、伏せ字・クエリ文の検査の全パターンに `(?u)` を付けて Python と同じ意味にします（全角数字・全角空白を含める）。
- 起点（Day 1）は症例ごとに `study.ai.reference_date`、なければ `reference_fallback`。値は DS-05 の `item_data` とシステム値（割付日は DS-09。2 段目からの割付日 `SYS.RANDDT2`… も。DS-09 決定 23）から取ります。応答に `day_basis` を付けます。
- 同意撤回でデータを使わない症例（`withdrawal_data_use = exclude`、DS-05 7 章）は、`subject_list` に `data_excluded: true` で出し、`form_data_get`・`data_listing` では値を返しません。
- 未実施（`item_data.state = not_done`）は `{"not_done": true}`（DS-05 6.2）。
- `data_listing` の `where`（EC-DSL）で参照できるのは、**そのフォームの、値をそのまま AI に返す項目（`ai_exposure` の実効値が `pass`）のうち、数値・選択肢・時刻の項目だけ**です（2026-12-08。18 章）。それ以外（識別情報・自由記述・日付・ほかのフォーム・`@` の参照）は `INVALID_INPUT` にします。条件の真偽は返す行の有無で分かるため、伏せる値・実日付を条件に書けると、二分探索で値を割り出せるからです。
- 割付群・割付表は `unblinded` スキーマにあり、MCP の DB ロール（`edc_app`）から読めません（DS-01 4.1）。出力スキーマにも項目がありません（MCP 設計書 9 章 R12）。

---

## 9. 流量・大きさ・時間

| 項目 | 値 | 方法 |
|---|---|---|
| 呼び出し回数 | 利用者ごとに 1 分 120 回 | `Mcp::RateLimiter`（主 DB。`RateLimitStore`。DS-02 2 章と同じ場所。最初の呼び出しから 1 分の枠）。超えたら `RATE_LIMITED` |
| 1 ページの件数 | 一覧 200、臨床データ・クエリ系 100 | `tools.yaml` の `page_size` の上限（R10） |
| 要求の大きさ | 4 MB | SDK の `max_request_bytes` |
| 処理時間 | 30 秒 | 読み取りは DB の `statement_timeout`、plan の計算（spec の検証）はジョブにしない範囲に収める。超えたら `INTERNAL` |
| ページングの cursor | 条件のハッシュと位置を入れた不透明な文字列 | 条件が違う cursor は `INVALID_INPUT`（Python・Ruby 試作と同じ） |

---

## 10. 記録の対応（MCP 設計書 8 章）

| 記録 | 場所 |
|---|---|
| request_id・日時・利用者・経路・AI の関与・ツール・環境 | 読み取り: `access_logs`（`data_read`）。変更: `audit_events` |
| クライアント（initialize の clientInfo） | `access_logs.user_agent`、`mcp_plans.client` |
| 入力 | 変更系: `mcp_plans.input`。読み取り系: `access_logs.filters` |
| 結果（成功・エラーコード・件数） | 運用ログ（`instrumentation_callback` と Dispatcher の記録。`request_id` 付き） |
| 返したデータ | `access_logs.returned`（症例 ID・フォーム） |
| apply で変えた記録 | `audit_events`（変更前後の値・理由・`mcp_plan_id`） |

---

## 11. 表

`08_mcp.sql` で追加します。

| 表 | 内容 | RLS | 変更 |
|---|---|---|---|
| `mcp_plan_tools` | plan のツール・権限・環境ごとの効果（6.1） | なし（試験に属さない） | マイグレーションだけ |
| `mcp_plans` | plan（6.2〜6.5） | 試験 | アプリは追加だけ。適用の印は `mcp_plan_apply` だけ。削除なし |
| `mcp_daily_reads` | 利用者・試験・日・症例（作業表） | 試験 | `mcp_record_read`・`mcp_daily_reads_prune` だけ |
| `mcp_daily_read_totals` | 利用者・試験・日ごとの症例数と警告の時刻 | 試験 | 同上。アプリは読むだけ |

- 列の追加: `studies.mcp_daily_read_warn`（既定 500、1〜100000）。
- `access_logs` の出来事に `mcp_read_warning` を加えます（DS-01 8 章の表に追記）。
- トリガの追加: `audit_events`・`query_drafts`・`study_versions`・`change_requests` に apply 中の plan の確認（6.4）。
- 関数: `mcp_plan_apply`、`mcp_record_read`、`mcp_daily_reads_prune`（所有者の権限で動き、中で文脈・試験スコープを確かめる）、`mcp_plan_canonical`、`edc_mcp_plan_in_apply`、`edc_mcp_effect`。
- 権限: `edc_app` に `mcp_plans` の SELECT・INSERT、`mcp_plan_tools`・`mcp_daily_read_totals` の SELECT、上の関数の EXECUTE。`edc_unblinded` には与えません。

---

## 12. テスト

| 種類 | 内容 | 要求 |
|---|---|---|
| DDL のテスト（`09_mcp_test.sql`） | ① plan の作成（作成者・環境・効果・期限・digest は DB が入れる、MCP だけ、ツールと権限、本番で公開しないツールは作れない、本番の施設は申請） ② plan は変えられず消せない（所有者でも） ③ apply…（全文は表の下） | URS-MCP-003〜005、008、009、URS-AUD-007 |
| SDK を通したテスト（RSpec。`mcp/prototype_rb/test_server.rb` を移す） | 401 とメタデータ、Host の確認、ステートレス、利用者ごとのツール一覧、見えないツールの拒否、エラーの形（`INVALID_INPUT` の箇所・`FILTER_REQUIRED`・`NOT_FOUND`）、出力スキーマの検証、ログに秘密・臨床データが残らない | URS-MCP-001、003、006 |
| 差分テスト | `AiView::Transform` とクエリ文の検査を `ai_view_cases.yaml` の全ケースで Python 版と一致させる | URS-MCP-007、URS-AI-002 |
| 定義の一致 | `mcp_plan_tools` と `policy.json` の plan・apply の行が一致する | URS-MCP-004、005 |
| 実機の確認（UAT） | Claude Code から Doorkeeper の認可を経て全ツールを呼ぶ（Python 試作で確認済みの手順。基本設計書 決定 9） | URS-MCP-001 |

<details>
<summary>表の続き（DDL のテスト（09_mcp_test.sql））</summary>

- **DDL のテスト（`09_mcp_test.sql`）**（内容の全文）: ① plan の作成（作成者・環境・効果・期限・digest は DB が入れる、MCP だけ、ツールと権限、本番で公開しないツールは作れない、本番の施設は申請） ② plan は変えられず消せない（所有者でも） ③ apply（ない・digest 違い・エラーあり・他人・2 回目・期限切れ・MCP 以外は拒否、戻れば未適用のまま、apply の中の変更に plan の ID） ④ MCP の変更は apply 中の plan の中だけ（plan なし・未適用・前のトランザクション・別のツール・他人の plan は拒否、監査証跡でも止まる、画面の経路は影響なし） ⑤ 読み取りの記録（症例 ID・フォーム・数、値を残さない、重複は数えない、数えないツール、試験にない症例） ⑥ 1 日の警告（止めない、印と出来事を 1 日 1 回、利用者ごと） ⑦ 作業表の掃除 ⑧ 試験スコープと非盲検の接続。

</details>

- DDL のテストは `ddl/tests/run_tests.ps1` が DS-07 のテストの後に `08_mcp.sql` を当ててから実行します。`08_mcp.sql` は MCP 経路の変更に apply 中の plan を求めるため、架空の plan ID で MCP 経路を試す DS-03〜DS-07 のテストより後に当てます。
- 実行結果は 15 章（全項目合格）。

---

## 13. 要求・規制との対応

| 要求 | この文書 |
|---|---|
| URS-MCP-001（MCP で接続できる） | 3〜5 章、決定 1 |
| URS-MCP-002（画面と同じ業務ロジック） | 3 章（`Mcp::Tools::*` はサービスを呼ぶだけ） |
| URS-MCP-003（MCP の操作の記録） | 6.3、7 章、10 章 |
| URS-MCP-004（本番は申請・下書きまで） | 6.1（本番で即時反映なし、DB の検査制約） |
| URS-MCP-005（plan と apply、確認してから実行） | 6 章、決定 6、7 |
| URS-MCP-006（絞り込みとページング） | 4 章、9 章 |
| URS-MCP-007、URS-AI-002（仮名化・相対日） | 8 章 |
| URS-MCP-008、URS-AUD-007（アクセスログ） | 7 章、10 章 |
| URS-MCP-009（一括操作の件数・差分の提示） | 6.2 |
| URS-AI-005（割付情報を AI に出さない） | 8 章 |
| URS-AI-006（大量の読み取りを避ける） | 7 章、決定 2 |

---

## 14. 試作で分かったこと

| No | 内容 | 本書での扱い |
|---|---|---|
| 1 | SDK の入力検査は文面だけのエラーを返す | 決定 5 |
| 2 | 存在しないツールの呼び出しが `exception_reporter` に ERROR で届く | 5 章（WARN に落とす） |
| 3 | 引数は記号のキーで渡る | 5 章 |
| 4 | 保護リソースのメタデータの応答に charset がない（JSON は UTF-8 のため問題なし。Windows PowerShell 5.1 では文字化けして見える） | 対応しない |
| 5 | Ruby の正規表現は既定で Unicode の数字・空白に合わない | 8 章（`(?u)`） |
| 6 | Ruby 試作は `subject_list` の症例も 1 日の数に入れていた | 決定 8 で値を返すツールだけに改めた（試作は評価用のため直さない） |

---

## 15. 実行結果

- 2026-12-03、PostgreSQL 17.11 で全項目合格（DS-08 は 60 件、全体 567 件、並行性も合格）。`08_mcp.sql` は修正なし。テストは初回に準備の SQL を 1 か所直した（3 つ目まで `NULL` が続く `UNION ALL` で列が text と推定され、4 つ目の bigint と合わなかったため、最初の `NULL` を `NULL::bigint` にした）。
- Ruby の試作（SDK を通したテスト 44 項目、AI ビューの共通テストベクトル 49 件）はすべて合格（`mcp/prototype_rb/README.md`）。

---

## 16. 残る確認事項

| No | 事項 | 案 |
|---|---|---|
| 1 | 警告の宛先 | `alert.receive`（前の `change.approve`）を持つ人（試験の管理者）にした。**決定（ユーザー、2026-12-22。運用設計書 `design/operations/operations_design.md` 決定 6）:** QA（`audit.read`）には送らない |
| 2 | 目安の既定値 | **決定（ユーザー、2026-12-22。運用設計書 `design/operations/operations_design.md` 決定 6）。** 500 例。大規模試験で DM の通常の作業が超えるなら、試験ごとに上げる |
| 3 | 期限切れの plan の扱い | **解決（DS-12 8.4。OI-E02）。** 消さずに残す（決定 3）。DS-12 8.4 で決めたこと: 監査証跡の画面に plan の一覧を置き、既定は「適用済み・有効期限内」の過去 30 日。期限切れ・適用できないもの・作成者・ツール・期間で絞れる（新しい索引は不要） |
| 4 | `study.ai.enabled` | **決定（ユーザー、2026-12-08）。** 試験ごとに AI への受け渡しを止める意味にする。（続きは表の下） |
| 5 | `data_listing` の `where` の範囲 | **決定（ユーザー、2026-12-08）。** 8 章のとおり、同じフォームの値をそのまま返す数値・選択肢・時刻の項目に限る。ほかのフォームの項目（例: 年齢で AE を絞る）を使いたい要望が出たら、参照先も同じ条件を満たすときだけ許す形に広げるかを改めて決める |
| 6 | `form_data_get` の `rows` の形（18 章） | **決定（ユーザー、2026-12-08）。** 行番号つきの `{row, values}` の配列のままにする。2026-12-15 に、log の Visit のフォーム（行ごとに入力完了。DS-05 決定 12）の行に行の入力状態 `status`（`in_progress`・`complete`）を足した（ほかの行には付けない） |

**表の続き:**

- **No.4 `study.ai.enabled`**（案の続き）:
  - 今の版（UAT は最新の UAT 版、本番は最新の公開版）の値が `false` なら、権限 `data.read_ai` のツール（`subject_list`・`form_data_get`・`data_listing`・`deviation_list` など）を、その試験では `PERMISSION_DENIED`（理由の文面つき）にする（`Mcp::Dispatcher#ai_enabled?`）。
  - `tools/list` は利用者ごとで試験によらないため、ツールは隠さない。
  - 試験定義・施設・UAT のツールは使える。
  - spec ガイドにも書いた。

---

## 17. 実装の記録（MCP サーバの骨格と試験定義のツール、2026-12-05）

MCP サーバの骨格（3〜6 章、9 章）と、試験定義・ライブラリのツールを Rails（`web/`）で実装した。SDK は `mcp` 1.12.0（決定 1。試作で評価した版）。設計と違う点・補った点を記録する。

| 節 | 実装 | 設計との違い・補足 |
|---|---|---|
| 3 章 構成 | `web/app/lib/mcp/`（`Endpoint`・`TokenVerifier`・`AccessToken`・`Policy`・`InputSchema`・`Dispatcher`・`Tools`・`PlanStore`・`RateLimiter`・`Pager`・`ToolError`・`Settings`）。`/mcp` は `config/routes.rb` で mount。（続きは表の下） | `Mcp::Server` は置かず、`Mcp::Endpoint` が SDK のサーバを組み立てる。開発（dev）は UAT の定義と効果を使う |
| 2 章 作ったツール | 10 個: `whoami`・`study_list`・`study_get`・`role_list`・`spec_get`・`spec_validate`・`spec_plan`・`spec_apply`・`library_list`・`library_get` | ハンドラのまだないツールは一覧に出さず、呼ぶと JSON-RPC の -32602（見えないツールと同じ）。残りは DS-04 以降の段で足す |
| 4 章 確かめの順 | 認証 → ツール → 流量 → スコープ → 環境で公開 → 絞り込み → 入力スキーマ → 試験 → 権限 | 4 章の表に「環境で公開」（`NOT_AVAILABLE_IN_ENV`）を足した。tools/list に出ないため普通は届かないが、定義の写しの誤りへの備え |
| 4 章の 5 読み取り | 今のツールは臨床データを返さないため、`Mcp::ReadLog`・`AiView::Transform`・読み取り専用レプリカはまだ使わない | 臨床データ以外の読み取り（試験の一覧・spec・ライブラリ）は `access_logs` に書かず、運用ログ（`request_id` 付き）だけに残す。`data_read` は臨床データの読み取りの記録（URS-AUD-007、7 章）のため。`form_data_get` などと一緒に DS-05 の段で作る |
| 4 章 DB のエラー | `Mcp::ToolError.from_db` | `mcp_plan_apply` は `PLAN_NOT_FOUND` を SQLSTATE P0002 で返すため、SQLSTATE より先にメッセージの接頭辞を見る。57014（時間切れ）は `INTERNAL` に上限の秒数を添える |
| 5 章 SDK | 5 章のとおり | ① SDK は tools/list の `inputSchema` に `$schema` を足す（テストはそれを除いて比べる）。② ステートレスでは initialize の `clientInfo` が tools/call に届かないため、クライアント名は User-Agent で補う（運用ログ・`mcp_plans.client`）。③ `instrumentation_callback` の記録と Dispatcher の記録（結果のコード・所要時間）を運用ログに出す |
| 6.2 plan の記録 | `Mcp::PlanStore.create!`（SQL の INSERT。トリガが入れた値ごと読み直す） | `mcp_plans.changes` は Active Record の `changes`（変更の追跡）と同じ名前のため、モデル `McpPlan` の属性にしない（SQL で読み書き。DS-01 15 章の `audit_events.hash` と同じ扱い） |
| 6.3 apply | `spec_apply` は、plan に保存した入力（spec YAML）から、画面と同じ `StudyBuild::ApplySpec` で計算し直し、plan の時の結果の digest（`base.plan_digest`。DS-03 4.1 の画面の照合と同じもの）と比べる。違えば `PLAN_STALE`。`mcp_plan_apply` は、`ApplicationService.call` に足した「サービスの処理の前に同じトランザクションで呼ぶ」ブロックで呼ぶ | 6.3 の 3「`changes` をそのまま実行」の代わり。（続きは表の下） |
| 9 章 処理時間 | `Db::Scope` が経路 `mcp` のとき、トランザクションの `statement_timeout` を 30 秒にする（入れ子のときは抜けるときに戻す） | Ruby の `Timeout` は使わない（途中で止めると後始末が危ないため）。spec の検証は見本の spec（9 フォーム・31 項目）で約 0.1 秒、plan と apply も 0.5 秒以内（開発の PC）で、上限に遠い |
| 9 章 流量・cursor | `Mcp::RateLimiter`（主 DB。2026-12-22 までは Rails のキャッシュ）、`Mcp::Pager`（位置と条件のハッシュを base64url の JSON に。条件が違えば `INVALID_INPUT`） | 開発・テスト・本番で同じ（2026-12-22。OI-B35） |
| `tools.yaml` | `whoami` の `env` に `dev` を足した。`study_list` の `status` を DB の値（`setup`・`active`・`closed`・`archived`・`disposed`）に合わせた | 生成物（`generated/`）と `config/mcp` の写しも直した |
| 認可サーバ | DS-02 16.2 | — |
| 施設のツール（2026-12-05） | `site_list`・`site_plan`・`site_apply`（DS-04 14 章）。作ったツールは 13 個 | `site_apply` は、効果が `request`（本番）なら `Sites::RequestBulk` で申請だけを作り、`ref` を `CR-<番号>`、`approval_url` を申請の画面にする。全体の区画への記録の確認（6.4）を `08_mcp.sql` の `mcp_plan_guard` に足した |

<details>
<summary>表の続き（3 章 構成・6.3 apply）</summary>

- **3 章 構成**（実装の続き）: 設定値は `config/mcp.yml`、ツールの定義は `config/mcp/`（`mcp/schema/generated` の写し。一致はテストで確かめる）。
- **6.3 apply**（設計との違い・補足の続き）:
  - spec の取り込みは画面と同じサービスを通す（URS-MCP-002）。
  - 計算し直した結果が plan と同じであることを確かめるため、plan で見せた変更と違う変更は起きない。

</details>

**確かめたこと（2026-12-05）**

- RSpec（`spec/requests/mcp_spec.rb` 25 件、`oauth_spec.rb` 15 件、`spec/config/mcp_copies_spec.rb` 4 件、日次ジョブの OAuth 1 件）。12 章の「SDK を通したテスト」は、Ruby 試作のテストを移すのではなく、同じ観点（401 とメタデータ、Host、ステートレス、利用者ごとの一覧、見えないツールの拒否、エラーの形、出力スキーマ、ログに秘密を残さない）を Rails のテストとして書き直した。12 章の「定義の一致」（`mcp_plan_tools` と `policy.json`）も `mcp_copies_spec.rb` にある。全体で 305 件合格（RuboCop・Brakeman の指摘 0）。
- 守りを 1 つずつわざと外すとテストが失敗すること（11 か所: トークンの `resource`、一覧のスコープの絞り込み、試験ロールの権限、流量、処理時間、apply の適用の印（DB が止める）、リフレッシュトークンの即時失効、トークンの窓口の `resource`、失敗したコードの失効、同意のスコープの絞り込み、`iss`）。
- 開発のサーバ（`bin/rails server`）で、Claude Code と同じ手順を通しで動かした: メタデータ → 401 → 認可（PKCE S256）→ ログイン（パスワード・TOTP）→ 同意 → コード・`state`・`iss` → トークン（15 分、`no-store`）→ initialize（セッションなし）→ tools/list（10 ツール）→ `whoami` → `study_list` → `spec_get` → `spec_validate` → `spec_plan` → `spec_apply`（下書きの改訂を作成。2 回目は `PLAN_ALREADY_APPLIED`）→ リフレッシュ（回転）→ `/oauth/revoke` → 401。監査証跡に経路 `mcp`・発生源 `ai_assisted`・plan の ID が入ることも確かめた。
- **Claude Code の実機からの接続**（12 章の最後の行。開発の PC での試行、記録としての確認は UAT で）: Claude Code 2.1.337（Windows。WSL のターミナルから起動）で、開発のサーバ `http://localhost:3000/mcp` に接続した。`claude mcp add --transport http --client-id claude-code --callback-port 53682` → `claude mcp login`（ブラウザでログイン・確認コード・同意）→ `whoami`・`study_list`・`spec_get`・`spec_validate`・`spec_plan`・`spec_apply`（DEMO-001 の下書きに改訂を 1 つ作成）。Claude Code は 5 つのスコープをすべて要求し、DM のロールでは 5 つとも許可された。監査証跡に経路 `mcp`・発生源 `ai_assisted`・plan の番号が、`mcp_plans.client` に `claude-code/2.1.337`（User-Agent）が入った。
- 実機で分かったこと: ① `claude mcp login` の受け口（ポート 53682）は待ち時間が切れると閉じる。ログインと確認コードに手間取ると、許可の後のブラウザが `ERR_CONNECTION_REFUSED` になる（EDC 側は正常。ログインからやり直す。ターミナルにリダイレクト先の URL を貼る方法もあるが、認可コードは 60 秒で切れる）。② `--scope local` の登録は、そのフォルダで起動した Claude Code にしか見えない。デスクトップアプリ・ブラウザの Claude（クラウドのセッション）からは見えず、PC の `localhost` にも届かない。③ 失敗した試行の後、Claude Code が保存した資格情報について `[mcp-sdk] SEP-2352 … no 'issuer' stamp` と表示するが、接続には影響しない。④ Rails は `mcp_plans.applied_xid`（xid8）の型を知らず、起動後に一度 `unknown OID 5069` と警告する（文字列として扱う。DB の関数だけが使う列で影響はない）。


---

## 18. 実装の記録（症例データの読み取り・AI ビュー・UAT のテストデータと展開、2026-12-08）

症例・データの読み取り（DS-05 14 章）、AI ビューの変換（8 章）、読み取りの記録と 1 日の警告（7 章）、UAT のテストデータ（DS-05 11 章）、UAT 展開（DS-11 4 章）のツールを Rails で実装した。作ったツールは 7 個増えて 20 個（`subject_list`・`form_data_get`・`data_listing`・`uat_testdata_plan`・`uat_testdata_apply`・`release_plan`・`release_apply`）。設計と違う点・補った点を記録する。

| 節 | 実装 | 設計との違い・補足 |
|---|---|---|
| 8 章 変換 | `AiView::Transform`（`web/app/lib/ai_view/transform.rb`。Ruby 試作 `mcp/prototype_rb/lib/ai_view.rb` の移植） | 保存した文字列を型の値に戻す `stored_value` を足した（整数・小数・複数選択）。正規表現は 8 章のとおりすべて `(?u)` |
| 8 章 値の読み出し | `AiView::Reader`（起点の値、フォームの記録と状態、AI ビューへの変換） | 起点（Day 1）の値は症例の登録日・割付日（`SYS.*`）と項目の値（削除していない行）から取る。フォームは、そのフォームの版の定義で変換する（付け替え前の記録も正しく読む）。使用を終えた項目は値があるときだけ返す。並びは spec の Visit の順 → 繰り返しの番号 → フォームの順 |
| 4 章の 5 読み取り | 主 DB の `Db::Scope.read`（RLS） | **読み取り専用レプリカはまだ使わない**（AWS の構築で決める。17 章と同じ） |
| 7 章 記録 | `Mcp::ReadLog.record!`（`mcp_record_read` だけを呼ぶ） | 決定 8 のとおり、`form_data_get`・`data_listing` が返した症例を数え、`subject_list` は記録するが数えない。値を返さなかった読み取り（0 件・同意撤回の症例）は症例 ID を空で記録する |
| 7 章 5 警告のメール | `Mcp::ReadWarningMailer`（`Notify.mail`。コミットの後に送る） | 宛先は `access_effective_permissions` で `alert.receive` を持つ有効な人（メールアドレスのある人）。リンクはアクセスログの画面（DS-12）がまだないため、試験の画面にした。**7 章 6 の目安を変える画面はまだない**（`studies.mcp_daily_read_warn` は DB にある。DS-12 の画面と一緒に作る） |
| `subject_list` | 施設か状態で絞る（必須）。並びは症例番号 | `last_event` は Visit と繰り返しの番号だけ（**`dy` は付けない**。`event_instances` に Visit の日付の列がないため）。`forms_entered`・`forms_missing` は症例一覧の画面（`Subjects::Grid`）と同じ数え方。`signed` は署名の単位が症例のとき、`forms_unsigned` は署名がない・無効になったフォーム、`forms_sdv_pending` は SDV が未・一部のフォームの数 |
| `form_data_get` | 1 症例のフォームの記録ごとに 1 件 | **出力の `rows` を `{row, values}` の配列にした**（`tools.yaml`）。`row` は保存した行番号（削除した行は返さず、番号は詰めない）で、クエリの下書きの対象（`DataPoint.row`）にそのまま使える。番号の分からない配列では、AI が行を指せないため。同意撤回でデータを使わない症例は `items: []`・`data_excluded: true` |
| `data_listing` | 1 フォームの横断の一覧。繰り返しグループは行ごとに 1 件（`row` を付ける） | **`where` の参照を限った**（8 章）。式の評価で型の誤りになる行は条件に合わないとして扱う（判定の記録は作らない）。繰り返しグループが 2 つ以上あるフォームは `INVALID_INPUT`（行を 1 つに決められないため。例の spec にはない） |
| 9 章 cursor | `Mcp::Pager#next_cursor(total)` | `subject_list` は DB で件数と 1 ページ分だけを読む（全件を読んでから切らない）ため、件数から次の cursor を作る部品を分けた |
| 施設を限った付与 | `Mcp::Tools.visible_subjects` | `data.read_ai` の範囲は「試験」（`config/access/permissions.yml`）で施設を限って付与できないが、念のため見える施設の症例だけにする |
| UAT のテストデータ（DS-05 11 章） | `DataCapture::TestData`（plan の計算と `Apply`）、`uat_testdata_plan`・`uat_testdata_apply` | plan で、症例（番号の重複・既存、施設が登録中か）、`system_values`（割付のない試験の割付日、登録日より前の割付日。2 段目からの割付日 `SYS.RANDDT2`… は、その段の割付のない試験・前の段の割付日がない・前の段の割付日より前を断る。DS-09 決定 23）、Visit（使用終了・繰り返し・重複）、フォーム、項目…（全文は表の下） |
| UAT 展開（DS-11 4 章、12 章） | `Release::PlanUat`（計算だけ）、`release_plan`・`release_apply`（`target: uat`） | 変更の一覧は今の UAT 版から下書きへの差分。公開版がある試験では公開版との分類（`migration`）を添える。apply は画面と同じ `Release::DeployUat` に plan の digest を渡し、試験の排他のロックを取ってから計算し直して比べる（違えば `PLAN_STALE`）。下書きが今の UAT 版と同じなら警告。（続きは表の下） |

<details>
<summary>表の続き（UAT のテストデータ（DS-05 11 章）・UAT 展開（DS-11 4 章、12 章））</summary>

- **UAT のテストデータ（DS-05 11 章）**（設計との違い・補足の全文）:
  - plan で、症例（番号の重複・既存、施設が登録中か）、`system_values`（割付のない試験の割付日、登録日より前の割付日。2 段目からの割付日 `SYS.RANDDT2`… は、その段の割付のない試験・前の段の割付日がない・前の段の割付日より前を断る。DS-09 決定 23）、Visit（使用終了・繰り返し・重複）、フォーム、項目（知らない・行で渡すべき・自動計算）、値の正規化（DS-05 5.1）を確かめ、保存できない値は `rejected`・`validation` に出す。
  - ほかの値で決まる誤り（表示条件で隠れる項目の値など）は apply のときに `INVALID_INPUT`（場所 `TEST-…/Visit#n/フォーム` を付ける）で、何も入れず plan は未適用のまま。
  - 値は画面と同じ `DataCapture::SaveForm` で保存する（`test_data: true` は `uat.test` とテスト症例を求め、発生源 `test_data` は DB が入れる）。
  - plan の基準（版・既存のテスト症例・施設の `lock_version`）が変われば `PLAN_STALE`。
  - `expect` は plan の入力に残し、`uat_check_run`（DS-06）が使う。
- **UAT 展開（DS-11 4 章、12 章）**（設計との違い・補足の続き）: **`target: production`（公開の申請のパッケージ）は公開の申請の段で足す**（今は `INVALID_INPUT`）。

</details>

**確かめたこと（2026-12-08）**

- RSpec: 段階 7 の分 71 件（AI ビューの差分テスト `spec/lib/ai_view_spec.rb` 52 件: `mcp/tests/ai_view_cases.yaml` の値 33・起点 5・クエリの文面 11 の全 49 件が Python 版と一致し、保存した値の型の戻し・全角の伏せ字を足した。読み取り `spec/requests/mcp_data_spec.rb` 8 件: 見えるツールと `FILTER_REQUIRED`、`subject_list` の項目・ページング・記録（数えない）、`form_data_get` の相対日・識別情報の秘匿・未実施・コードと表示・伏せ字・削除した行・実日付を返さないこと・記録（数える）、絞り込みと cursor の条件違い、`data_listing` の行ごとの一覧と `where`、`where` の参照の制限、施設の担当にはツールがないこと、1 日の警告（メールは 1 回、読み取りは止めない）。UAT のテストデータ `spec/requests/mcp_uat_testdata_spec.rb` 8 件、UAT 展開 `spec/requests/mcp_release_spec.rb` 3 件）。全体で 443 件合格（RuboCop・Brakeman の指摘 0）。Python の `mcp/tests/test_ai_view.py`・`test_mcp_tools_check.py`（`tools.yaml` を直した後）も合格。
- 守りを 1 つずつわざと外すとテストが失敗すること（13 か所: `where` の参照の制限、`data_listing`・`form_data_get` の同意撤回の除外、`form_data_get` を数えること、`subject_list` を数えないこと、警告のメール、読み取りの記録、削除した行を返さないこと、テストデータの plan の照合、テストデータのサービスの `uat.test`、`SaveForm` のテスト症例の確かめ、UAT 展開の plan の計算し直し、`target: production` の拒否）。テストデータのサービスの `uat.test` は、外しても初めはどのテストも失敗しなかった（手前の Dispatcher の権限・DB の `mcp_plan_apply` の権限・`SaveForm` の確かめが同じものを止めるため）。サービスを直接呼ぶテストを足し、外すと失敗することを確かめた。

---

## 19. 実装の記録（UAT でのチェックの試行、2026-12-08）

エディットチェック（DS-06）と一緒に、UAT でのチェックの試行のツール `uat_check_run` を実装した。作ったツールは 21 個。

| 節 | 実装 | 設計との違い・補足 |
|---|---|---|
| 6.4 DB による確認 | `08_mcp.sql` の `mcp_plan_guard` に、`uat_trial` の `check_run.request`・`check_run.finish` だけを plan なしで通す例外を足した（6.4 の例外） | tools.yaml の `uat_check_run` は `kind: read`（plan / apply ではない）だが、試行の記録を書く。DS-06 8 章と DS-08 6.4 の食い違いを、DB の最小の例外で解いた |
| `uat_check_run` | `Mcp::Tools::UatCheckRun` と `Checks::Trial`。最初の呼び出しで試行して記録し、1 ページ目を返す。cursor に試行の ID を入れ、続きのページは記録から読む | 期待の照合の規則と `summary.not_evaluated` は DS-06 8 章（0.4）。`summary.not_evaluated` を tools.yaml の出力の定義に足した |
| 9 章 cursor | `Mcp::Pager` に、cursor に持たせる追加の値（`extra`）と `first_page?` を足した | 条件のハッシュの確かめは今までどおり（条件を変えた cursor は `INVALID_INPUT`） |

- DDL のテスト（`09_mcp_test.sql`）に 4 件足した: system の `nightly` の実行、MCP の `uat_trial` の実行（依頼から終了まで、監査証跡は経路 `mcp`・plan なし）、`nightly` の終了の監査証跡を経路 `mcp` で書けないこと、MCP からの `manual` の実行を拒むこと。全体 OK 1,412、NG 0。
- RSpec: `spec/requests/mcp_uat_check_run_spec.rb` 3 件（DS-06 16 章）。

## 20. 実装の記録（16 章の決定の反映、2026-12-08）

- `study.ai.enabled`（16 章 No.4）: `Mcp::Dispatcher#ai_enabled?` が、試験を指定するツールのうち権限 `data.read_ai` のものを呼ぶ前に、今の版の `study.ai.enabled` を見る。`false` なら `PERMISSION_DENIED`（理由の文面 `mcp.errors.ai_disabled`）にし、値は読まず、読み取りの記録も残さない。spec ガイド（`spec/docs/study_spec_guide.md`）に意味を書いた。
- `data_listing` の `where` の範囲（No.5）、`form_data_get` の `rows` の形（No.6）、6.4 の `uat_trial` の例外は今の実装のまま決まった。
- RSpec: `spec/requests/mcp_data_spec.rb` に 1 件足して 9 件（`false` の版を UAT に展開すると、`subject_list`・`form_data_get` は `PERMISSION_DENIED` で読み取りの記録もなく、`study_get` は使える）。全体で 462 件合格。守りを外すとこのテストが失敗することを確かめた。

## 21. 実装の記録（AI の変更のレビューのツール、2026-12-12）

- `spec_apply`（決定 10）: 下書きの改訂を作り、`approval_url` に `<base_url>/studies/<id>/versions/r<n>#elements` を返す（`ApplyResult` の `approval_url` の説明に spec_apply の場合を足した）。要約の文に、利用者がレビューすること・未レビューが残ると UAT に展開できないことを書いた。
- `spec_review_list`（新規。UAT だけ、`edc.build`・`spec.define`、ページ送り）: 最新の下書きの改訂の AI 支援要素（`element`・読める名前・`op`・`state`・コメント）と、前の改訂で差し戻した要素（`rejected_in`・`reverted_revision`・理由）。件数（`counts`）は状態の絞り込みの前。理由・コメントは `AiView::Transform.scrub` で日付・番号を伏せる。中身は画面と同じ `StudyBuild::ReviewList`。
- ツールは UAT 33 個・本番 22 個（`tools.yaml` から `mcp_tools_check.py --write` で生成し、`web/config/mcp` に写した）。
- RSpec: `spec/requests/mcp_spec.rb` に `approval_url` の確かめと `spec_review_list` の 1 件（空のとき、承認と差し戻しの後、状態の絞り込みとページ送り、伏せ字）。ツールの一覧の確かめに `spec_review_list` を足した。

## 22. 実装の記録（環境ごとの MCP の登録と、本番で試験の設定を変えられないことの確かめ、2026-12-13）

本番環境での確かめの途中の指摘で作った。開発の PC で UAT（localhost:3000）を `edc-dev` で登録すると、本番環境（127.0.0.1:3001）の画面の「Claude Code を開く」からも「つながっている」ように見えた（実際は UAT につながっていた。Claude Code の登録が 1 つだけだったため）。EDC の側の認可は前から環境ごと（環境ごとの DB。UAT のトークンは本番では見つからない）のため、Claude Code の登録を環境ごとに分ける形にし、画面にこの環境の接続先を出すことにした（決定事項。決定 13）。

| 節 | 実装 | 補足 |
|---|---|---|
| 設定 | `config/mcp.yml` の `oauth.claude_code.server_names`（dev: `edc-dev`、uat: `edc-uat`、production: `edc-prod`）。（続きは表の下） | 設定の変更は変更管理の対象（`config/mcp.yml` の冒頭） |
| 画面 | 共有の props `mcp_server`（名前・URL・登録のコマンド・起動用プログラムの準備のコマンド。MCP を使える人だけ。`InertiaPages#mcp_server_props`）。`McpServerInfo`（`components/McpServerInfo.tsx`）を「Claude Code を開く」の窓と「接続中のアプリ」の画面に出す（名前・URL、環境ごとに登録・認可すること、Claude Code に使う名前を頼むこと、登録のコマンドとコピー） | — |
| 本番環境の準備 | `edc:dev:prodsim` が `edc:oauth:register_client` を流す（本番環境の DB に Claude Code の OAuth クライアントを登録する） | 今の本番環境の DB には、`edc:oauth:register_client` を本番環境の DB に向けて 1 回流す |
| 本番で試験の設定を変えられないこと | 前から 4 重: (1) `policy.json` の production で `spec_validate`・`spec_plan`・`spec_apply`・`spec_review_list`・`library_*`・`release_plan`…（全文は表の下） | RSpec に、本番の一覧に出ないことと、直に呼んでも断ること（JSON-RPC の -32602 と `Mcp::Dispatcher` の `NOT_AVAILABLE_IN_ENV`）、版と plan が増えないことの 1 件を足した…（全文は表の下） |
| テスト | RSpec: `spec/requests/ai_tools_visibility_spec.rb`（MCP を使える人だけに渡すこと、開発・UAT・本番の名前と登録のコマンド）、`spec/requests/mcp_spec.rb`（上の 1 件）。vitest: `ClaudeCode.test.tsx`（窓に名前・URL・コマンド、渡されなければ出さない）。実ブラウザ: `viewer.spec.ts`（窓に `edc-dev` と登録のコマンド） | — |

<details>
<summary>表の続き（設定・本番で試験の設定を変えられないこと）</summary>

- **設定**（実装の続き）: `Mcp::Settings.claude_code_server_name`・`claude_code_add_command`（`claude mcp add --transport http --scope local --client-id claude-code <名前> <MCP の URL>`。ポートは指定しない。Claude Code が空いているポートを使う。DS-02 11.1）。
- **本番で試験の設定を変えられないこと**（実装の全文）:
  - 前から 4 重: (1) `policy.json` の production で `spec_validate`・`spec_plan`・`spec_apply`・`spec_review_list`・`library_*`・`release_plan`・`release_apply`・`uat_testdata_*`・`uat_check_run` は `none`（一覧に出さない）、(2) 呼び出しの確かめ（`Mcp::Dispatcher`）が `NOT_AVAILABLE_IN_ENV` で断る、(3) DB の `mcp_plans` のトリガが本番で `none` のツールの plan を作らせない（DDL のテスト ① で確かめ済み）、(4) DB の `study_versions_release_guard` が本番に下書き・UAT 版を作らせない（版は UAT のパッケージの取り込みと承認だけ）。
  - 本番で変えられるのは、施設と利用者の申請（`request`。画面の承認が要る）とクエリの AI の下書き（`draft`）だけ。
- **本番で試験の設定を変えられないこと**（補足の全文）: RSpec に、本番の一覧に出ないことと、直に呼んでも断ること（JSON-RPC の -32602 と `Mcp::Dispatcher` の `NOT_AVAILABLE_IN_ENV`）、版と plan が増えないことの 1 件を足した（`spec/requests/mcp_spec.rb`）。

</details>


## 23. 実装の記録（段の割付日、2026-12-17）

DS-09 決定 23（同じ症例の再割付）の MCP の側。

| 節 | 実装 | 設計との違い・補足 |
|---|---|---|
| 8 章 起点 | `AiView::Reader` のシステム値に `Subject#system_date`（`SYS.RANDDT2`… も）。AI に群・段の割付の有無の理由は渡さない（割付日だけ） | — |
| UAT のテストデータ | `mcp/schema/tools.yaml` の `uat_testdata_plan`・`uat_testdata_apply` の `system_values` に `SYS.RANDDT2`〜`SYS.RANDDT5`（生成した `tools.uat.json` を `web/config/mcp/` に写した。本番の定義と方針は変わらない）。`DataCapture::TestData` が段の割付日を確かめ、テスト症例の `rand_dates` に入れる | — |
| テスト | RSpec `spec/requests/rerandomization_spec.rb`（相対日の起点 `SYS.RANDDT2`、テストデータの段の割付日の確かめと反映）、`mcp_uat_testdata_spec.rb` | — |

## 24. 実装の記録（利用者の道具、2026-12-19）

段階 17 の 17-2。DS-14 の点検（2026-12-18）で、`tools.yaml` にあって作っていなかった利用者の道具を作った（DS-02 9.1 の 9・9.2・16.8）。

| 節 | 実装 | 設計との違い・補足 |
|---|---|---|
| ツール | `Mcp::Tools::UserList`（有効な付与ごと。`site`・`role` でしぼる。出力に定義にない `status`（アカウントの状態）を足した）、`UserPlan`（`Users::BulkPlan`。`mcp_plans` に残す）、`UserApply`（UAT は `Users::ApplyBulk`、本番は `Users::RequestBulk`） | 新しい人はアカウントを作らず本人確認待ち（`pending_invitations`）に入れる（決定事項）。（続きは表の下） |
| 6.4 DB の確認 | `pending_invitations` に `mcp_plan_guard('user_plan')` と、画面の経路の作成を承認した申請に限るトリガ | 全体の区画（試験 0）の監査証跡を MCP の経路で書かない規則は変えていない |
| 応答 | UAT の `user_apply` は、本人確認待ちがあれば `approval_url` に試験の利用者の画面を返す（定義の説明は「request / draft のとき」） | 人が本人確認を記録する画面を AI が利用者に伝えられるように。`tools.yaml` の `user_plan`・`user_apply` の説明にも本人確認待ちと施設を限った付与で使えないことを足し、生成した定義を `web/config/mcp` に写した |
| テスト | `spec/requests/mcp_users_spec.rb`、`spec/config/mcp_copies_spec.rb`（作っていないツールの除外をなくし、ハンドラのないツールもないこと）、DDL `09_mcp_test.sql` ⑩ | — |

<details>
<summary>表の続き（ツール）</summary>

- **ツール**（設計との違い・補足の続き）: 施設を限った `user.manage` では `user_plan` を `PERMISSION_DENIED`（画面で招待する旨の文）で断る。

</details>

## 25. 実装の記録（警告の目安の画面と作業表の掃除、2026-12-22）

| 節 | 実装 | 設計との違い・補足 |
|---|---|---|
| 7 章 6 目安 | 試験の画面（`Studies/Show`）の「MCP の読み取りの警告」と `Studies::UpdateReadWarning`。監査証跡は `study.update` | その日にすでに出た警告は変わらない |
| 7 章 7 掃除 | `Mcp::ReadCounts.prune!`（`edc:jobs:mcp_reads_prune`）。すべての試験を見る。1 試験の誤りで残りを止めない | — |
| テスト | `spec/requests/read_warning_spec.rb` | — |

<details>
<summary>改訂履歴（クリックで展開）</summary>

今の版 0.23 はドラフト。日付は、元の文に改訂の日付が書かれているものだけ（ないものは「—」）。

| 版 | 日付 | 内容 |
|---|---|---|
| 0.2 | 2026-12-04 | 2026-12-04 に残る確認事項の決定（`design/open_items.md`）を反映。 |
| 0.3 | 2026-12-05 | 2026-12-05 に MCP サーバの骨格と試験定義・ライブラリのツールを Rails で実装し、17 章に記録した。Claude Code の実機からの接続の試行も 17 章に足した。 |
| 0.4 | — | 施設のツール（DS-04 14 章）と、全体の区画への MCP の記録の確認（6.4）を 17 章に足した。 |
| 0.5 | 2026-12-08 | 2026-12-08 に症例・データの読み取り、AI ビューの変換、読み取りの記録と警告のメール、UAT のテストデータ、UAT 展開のツールを Rails で実装し、18 章に記録した。`data_listing` の `where` で参照できる項目を限った（8 章）。 |
| 0.6 | — | `uat_check_run`（DS-06 8 章）を実装し、試行の依頼・終了の監査証跡を plan なしで通す例外を 6.4 に足して 19 章に記録した。 |
| 0.7 | — | 16 章 No.4・No.5 と 6.4 の例外、`form_data_get` の `rows` の形をユーザーが決め、`study.ai.enabled` を実装した。 |
| 0.8 | 2026-12-12 | 2026-12-12 に、`spec_apply` の効果を AI の下書きに変え、画面から Claude Code を開くボタンを足し、MCP を使える人と試験を AI の下書きの権限のある試験に限った（決定 10〜12、6.1）。 |
| 0.9 | 2026-12-12 | 同じ日に、ユーザーの選択で `spec_apply` の効果を下書きの改訂に戻し（AI の下書きを取りやめ、決定 10 を変更）、レビューの状態と差し戻しの理由を読む `spec_review_list` を足した（2 章・21 章）。 |
| 0.10 | 2026-12-13 | 2026-12-13 に、環境ごとの MCP の登録と認可（ユーザーの選択。決定 13）と、本番で試験の設定を変えられないことの確かめを 22 章に足した。 |
| 0.11 | 2026-12-15 | 2026-12-15 に、`form_data_get` の行に行の入力状態 `status` を足した（DS-05 決定 12。16 章 No.6）。 |
| 0.12 | 2026-12-16 | 2026-12-16 に、施設マスタをなくした（DS-04 3.1）ため、MCP から全体の区画に書ける例外を 6.4 の表から外した。 |
| 0.13 | 2026-12-16 | 2026-12-16 に、警告の宛先の権限の名前を `change.approve` から `alert.receive` に変えた（DS-01 5.1。決定 9・7 章・16 章・実装の記録）。 |
| 0.14 | 2026-12-17 | 2026-12-17 に、同じ症例の再割付（DS-09 決定 23）の段の割付日 `SYS.RANDDT2`… を AI の起点（8 章）と UAT のテストデータの `system_values` に足した（23 章）。版の欄が 0.12 のままだったのも直した。 |
| 0.15 | 2026-12-19 | 2026-12-19 に、MCP の利用者の道具（`user_list`・`user_plan`・`user_apply`）と本人確認待ちの DB の規則を作った（段階 17 の 17-2。6.4・24 章）。 |
| 0.16 | 2026-12-22 | 2026-12-22 に、冒頭の上位文書を URS v0.10 にし、MCP ツール設計書の古い版の表記を外した（段階 26）。 |
| 0.17 | — | 警告の宛先と目安を運用設計書の決定にし（16 章 No.1・2）、まだない定期処理と画面を 7 章に書いた。 |
| 0.18 | — | 警告の目安を試験の画面で変えられるようにし、作業表の毎日の掃除を足した（7 章。25 章）。 |
| 0.19 | 2026-12-22 | 2026-12-22 に、回数の制限を主 DB で数える形にした（OI-B35。9 章）。 |
| 0.20 | — | Claude Code への登録を、環境ごとの作業フォルダだけにした（決定 13、22 章）。 |
| 0.21 | — | 登録のコマンドから固定のポートを外した（22 章）。 |
| 0.22 | — | 「Claude Code を開く」で、押した環境の MCP だけをつなぐ起動用プログラムを足した（決定 11・13、22 章）。 |
| 0.23 | 2026-12-23 | 2026-12-23 に MCP サーバーの名前（serverInfo の name。`config/mcp.yml` の `server_name`）を、製品の名前に合わせて `daybraik` に変えた。接続の名前 `edc-dev`・`edc-uat`・`edc-prod` は変えない。 |

</details>
