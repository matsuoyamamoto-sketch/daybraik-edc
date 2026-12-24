# 基本設計書（DaybrAIk v0.1 ドラフト）

| 項目 | 内容 |
|---|---|
| 版 | 0.37 |
| 作成日 | 2026-12-02 |
| 対応する要求 | URS（EDC-URS-001）v0.12 の全要件（要件ごとの設計・テストの対応は `design/detailed/oq/trace_matrix.md`） |
| 関連文書 | MCP ツール設計書（`mcp/docs/mcp_tool_design.md`）、試験スペック解説（`spec/docs/study_spec_guide.md`） |
| GAMP 5 上の位置づけ | カテゴリ 5。この文書は機能仕様と設計仕様の間をつなぐ基本設計。詳細設計（モジュールごとの設計仕様）はこの文書の章ごとに作る |
| 詳細設計 | `design/detailed/`。DS-01 共通基盤（サービスの骨格、認可、RLS、監査証跡）と DDL 案を作成済み。番号の割り振りは DS-01 14 章 |

この文書は、EDC 本体（Ruby on Rails）の構成、データモデル、主要な処理方式、セキュリティ、環境、テストの方針を定めます。基本設計の段階で決めた前提は次の 4 点です（2026-12-02 確定）。

| 前提 | 決定 |
|---|---|
| 認証基盤 | Rails で自前管理（Rails 8 の認証機能＋TOTP の多要素認証＋Doorkeeper による OAuth 2.1 認可サーバ） |
| 臨床データの保存 | 項目単位の行（1 値 = 1 行、`item_data`）。試験ごとにパーティション |
| エディットチェックのエンジン | Ruby で実装。Python 版（`spec/tools/ecdsl.py`）を参照実装として残し、同じテストで結果の一致を CI で確認 |
| 環境の分離 | UAT と本番を別の AWS アカウントに置く。公開版は署名付きパッケージで UAT から本番へ受け渡す |

## 目次

- [1. 全体構成](#1-全体構成)
- [2. データモデル](#2-データモデル)
- [3. セキュリティとアクセス制御](#3-セキュリティとアクセス制御)
- [4. 監査証跡](#4-監査証跡urs-aud-001007)
- [5. データ入力とエディットチェック](#5-データ入力とエディットチェック)
- [6. クエリ・割付・署名・ロック](#6-クエリ割付署名ロック)
- [7. 環境とリリース](#7-環境とリリース)
- [8. MCP サーバの実装方針](#8-mcp-サーバの実装方針)
- [9. 非機能](#9-非機能)
- [10. テストとトレーサビリティ](#10-テストとトレーサビリティ)
- [11. URS との対応（主なもの）](#11-urs-との対応主なもの)
- [12. 決定事項と残る確認事項](#12-決定事項と残る確認事項)

---

## 1. 全体構成

### 1.1 アプリケーションの構成

**1 つの Rails アプリケーション（モジュラーモノリス）** とし、同じコンテナイメージを用途別の 3 つのサービスで動かします。画面と MCP が同じサービス層を通るという要件（URS-MCP-002）を、コードを 1 つにすることで担保します。

| ECS サービス | 役割 | スケール |
|---|---|---|
| `web` | Web 画面（React・Mantine を Inertia で Rails につなぐ。2026-12-07 の決定）、ログイン、OAuth 2.1 の認可エンドポイント | 同時接続 500 人を基準に水平スケール |
| `mcp` | MCP エンドポイント（`/mcp`、Streamable HTTP） | 小規模。WAF ルールと流量制限を `web` と分ける |
| `worker` | ジョブ（全例バッチチェック、エクスポート、アーカイブ、通知、R による検証の起動） | ジョブの滞留量でスケール |

画面は、Rails のコントローラが画面の名前と値（props）を返し、ブラウザの React（部品は Mantine）が描く（Inertia）。JavaScript はビルドの時だけ Node.js（esbuild）で 1 つのファイルにまとめ、コンテナには入れたファイルだけを置く（動かすときに Node.js は要らない）。表示条件・自動計算の評価、権限、入力の検証は画面の途中でもサーバで行い、ブラウザには同じ処理を持たない（DS-05 13 章）。ログイン・パスワードなど初めに ERB で作った画面も、2026-12-08 の決定ですべて React に移した（ログイン前の画面はサイドバーのない中央のカード。DS-05 19 章）。

このほかに、割付のリプレイ検証用の R コンテナ（`r-verify`）を ECS のタスクとして必要なときだけ起動します（URS-RND-007、URS-QMS-006）。

PDF（CRF 見本・aCRF・監査証跡など）は、サーバでヘッドレス Chromium（Ferrum で操作）が作ります（DS-12 4.7。CRF 見本・aCRF は画面と同じものを描く）。コンテナイメージに Chromium を入れ、場所を環境変数 `EDC_CHROME_PATH` で渡します。日本語のフォント（Noto Sans JP、OFL 1.1）はリポジトリに入れ、PDF に埋め込みます。Chromium は外のネットワークにつながない設定で動かします。CRF 仕様書の提出用の PDF は、Excel を LibreOffice（MPL 2.0。画面のない `soffice`）で PDF にします（Excel のページ設定のとおりにするため。DS-03 23 章）。コンテナイメージに `libreoffice-calc-nogui` と日本語のフォント `fonts-noto-cjk`（OFL 1.1）を入れ、場所は環境変数 `EDC_SOFFICE_PATH`（なければ PATH の `soffice`）で渡します。

### 1.2 AWS 構成（1 環境分）

```text
          利用者（施設・DM・モニター）          Claude Code（DM・試験構築者）
                    │ HTTPS                              │ HTTPS（OAuth 2.1）
                    ▼                                    ▼
             ┌──────────── AWS WAF ＋ ALB（TLS。3.5）─────────────────┐
             │       /           → web          /mcp → mcp           │
             └──────────────────────────────────────────────────────┘
                    │                                    │
        ┌───────────┴──── ECS on Fargate（プライベートサブネット）────┴──────┐
        │  web            mcp             worker            r-verify（随時）  │
        └──────┬───────────────┬───────────────┬─────────────────────────────┘
               ▼               ▼（読取系）      ▼
       RDS PostgreSQL（Multi-AZ・KMS・PITR）── 読み取り専用レプリカ
               │
       S3: documents / exports / audit-archive（Object Lock）/ release-inbox（本番のみ）/ release-results（UAT のみ）
       KMS（データ用 CMK、署名用の非対称鍵）、Secrets Manager、CloudWatch Logs
       AWS Backup → 大阪リージョンへ複製（URS-AVL-005）
```

- データ一覧・MCP の読み取りは読み取り専用レプリカで処理します（URS-PRF-004）。エクスポートは、全ファイルの抽出時点をそろえるため主 DB の 1 つのトランザクション（REPEATABLE READ）で処理し、1 件 30 分を上限とします（DS-12 決定 6・7）。主 DB への影響は DS-14 の性能試験で測り、問題になればレプリカで行う方式を考えます（DS-12 決定 27、URS v0.5 の URS-PRF-004）。
- アプリからインターネットへの出口は、メール送信（Amazon SES）と、OS・gem の更新取得（ビルド時のみ）に限ります。
- **メール**は Amazon SES（東京リージョン）で送ります。送信ドメインに SPF・DKIM・DMARC を設定します（組織のドメイン管理者と調整）。メール本文には臨床データ・症例番号を含めず、「確認が必要な項目があります」という通知と EDC へのリンクだけにします。
- **インフラは Terraform で定義**し（URS-ENV-002）、変更は `terraform plan` の差分をレビュー・承認してから適用します。state は環境ごとのアカウントの S3（バージョニング・暗号化・ロック）に置き、dev・uat・prod は同じモジュールを環境別の変数で使って構成差異を検証できるようにします。

### 1.3 Rails 内のモジュール

`app/` の下を業務単位の名前空間に分けます。モジュール間の呼び出しは**サービスオブジェクトの公開メソッドだけ**とし、他のモジュールのモデルを直接更新しません。

| モジュール | 主な責務 | 主なサービス（例） |
|---|---|---|
| `Identity` | 利用者、パスワード、多要素認証、セッション、OAuth | `Identity::Login`、`Identity::Reauthenticate` |
| `Access` | ロール、権限、試験 × 施設 × ロールの付与、職務分離、RLS の設定 | `Access::Grant`、`Access::Policy` |
| `StudyBuild` | 試験定義（spec）の版管理、取り込み、差分、レビュー記録 | `StudyBuild::PlanSpec`、`StudyBuild::ApplySpec` |
| `Sites` | 試験の参加施設（施設名・医療機関コードは試験ごと）、施設の状態、一括登録（MCP・CSV・Excel）、申請（DS-04） | `Sites::BulkPlan`、`Sites::BulkApply`、`Sites::ChangeStatus` |
| `Subjects` | 症例登録、状態、システム値（登録日・割付日） | `Subjects::Enroll` |
| `DataCapture` | Visit・フォーム・項目データの入力と修正 | `DataCapture::SaveForm` |
| `EditChecks` | EC-DSL エンジン（Ruby）、即時・バッチ評価、逸脱一覧 | `EditChecks::Evaluate`、`EditChecks::BatchRun` |
| `Queries` | クエリ、回答、AI 下書きと承認 | `Queries::Raise`、`Queries::ApproveDraft` |
| `Randomization` | 割付（ブロック・層別・最小化法）、緊急キーオープン | `Randomization::Allocate`、`Randomization::Unblind` |
| `Signatures` | 電子署名、SDV、ロック | `Signatures::Sign`、`Signatures::Lock` |
| `Audit` | 監査証跡、アクセスログ、アーカイブ | `Audit::Record`、`Audit::Archive` |
| `Release` | UAT 展開、公開パッケージ、公開申請と承認 | `Release::BuildPackage`、`Release::Import` |
| `Mcp` | MCP エンドポイント、ツールの振り分け、plan レコード | `Mcp::Dispatcher`、`Mcp::PlanStore` |
| `AiView` | AI に返す値の変換（相対日・伏せ字） | `AiView::Transform` |
| `Exports` | CSV（横持ち）、SAS の読込プログラム（CSV から sas7bdat と書式を作る。XPORT・縦持ち・ODM-XML は 2026-12-14 にやめた）、監査証跡・記録・CRF 見本・aCRF の PDF、KRI、アーカイブ（DS-12、DS-13） | `Exports::Build` |

**すべての変更系サービスは同じ骨格を通ります。**

```text
Service#call(actor:, channel:, origin:, reason:, request_id:, plan_id: nil)
  1. 権限の確認（Access::Policy）        … 画面・MCP 共通
  2. 入力の検証                          … 型、範囲、状態（ロック済みでないか等）
  3. トランザクション開始・RLS の設定（SET LOCAL）
  4. 変更の実行
  5. 監査証跡の記録（Audit::Record）     … 同じトランザクション内
  6. コミット後: 即時チェックの結果反映、通知のジョブ投入
```

`channel` は `web` / `mcp` / `system`、`origin` は `human` / `system` / `ai_assisted` です（URS-AUD-002、URS-MCP-003）。MCP 経由の呼び出しでは、`Mcp::Dispatcher` が `channel: :mcp, origin: :ai_assisted` を必ず付けます。

---

## 2. データモデル

### 2.1 方針

- **試験に属する表はすべて `study_id` 列を持ち、RLS（行レベルセキュリティ）の対象にする**（URS-SEC-006）。
- **大量データの表は `study_id` によるリストパーティション**にする（URS-PRF-003）。試験の登録時にパーティションを作り、試験の終了・アーカイブ後に切り離す。対象: `item_data`、`item_group_rows`、`audit_events`、`access_logs`、`queries`、`query_messages`、`check_results`（`query_drafts`・`deviations` は件数が少ないため分けない。DS-07）。
- **試験定義は版ごとに不変**。公開した版は変更せず、変更は新しい版として作る。データは、入力した時点の定義の版を持つ。
- **項目の識別は OID の文字列**（`AE.AETERM` の `AE` と `AETERM`）で行う。spec・EC-DSL・aCRF・エクスポートと同じ識別子を使い、変換表を持たない。
- 主キーは `bigint`（内部）。外部に見せる ID（クエリ番号、下書き番号、plan_id、request_id）は ULID。

### 2.2 主要な表

```mermaid
erDiagram
  studies ||--o{ study_versions : "版"
  studies ||--o{ study_sites : "参加施設"
  study_sites ||--o{ subjects : ""
  subjects ||--o{ event_instances : "Visit"
  event_instances ||--o{ form_instances : "フォーム"
  form_instances ||--o{ item_group_rows : "項目グループの行"
  item_group_rows ||--o{ item_data : "値（1 値 1 行）"
  item_data ||--o{ queries : "クエリ"
  queries ||--o{ query_messages : "やりとり"
  form_instances ||--o{ signatures : "署名（フォーム単位）"
  subjects ||--o{ signatures : "署名（症例単位）"
  item_data ||--o{ sdv_records : "SDV（値の版ごと）"
  subjects ||--o| allocations : "割付（群は別スキーマ）"
  users ||--o{ role_assignments : "試験×施設×ロール"
  studies ||--o{ roles : ""
```

**試験定義**

| 表 | 主な列 | 説明 |
|---|---|---|
| `studies` | oid、name（ja/en）、regulatory_category、blinding、status（setup / active / closed / archived / disposed）、retention_years、closed_at・retain_until・archived_at・disposed_at | 試験（状態は終了・アーカイブの手続きだけが変える。DS-13） |
| `study_versions` | study_id、kind（draft / uat / published）、revision、version_label、spec_yaml、spec_json、sha256、based_on_id、created_by | spec の版。spec_json は取り込み時に検証・正規化したもの。draft は改訂番号ごとに 1 行 |
| `spec_elements` | study_version_id、element_key、content_sha256、ai_assisted、changed_by | 版ごとの要素とハッシュ（差分・レビューの引き継ぎ・移行の分類に使う。DS-03 5 章） |
| `spec_reviews` / `spec_review_items` | study_version_id、reviewer_id、result、comment / 要素のキーとハッシュ | AI 生成要素のレビュー記録（URS-PRT-005）。**記録だけで電子署名はしない**（DS-03 決定 2） |
| `protocol_documents` | study_id、protocol_version、file_name、sha256、storage_key、withdrawn_at | プロトコル原本（URS-PRT-001。ファイルは S3） |
| `library_forms` | form_oid、version、content_json、status、registered_by、decided_by | CRF ライブラリ（URS-CRF-010。試験に属さない） |
| `metadata_items` | study_version_id、form_oid、group_oid、item_oid、data_type、repeating、codelist_oid ほか | spec_json から作る検索用の索引（UAT 版・公開版ごと） |

**施設・利用者・権限**

| 表 | 主な列 | 説明 |
|---|---|---|
| `study_sites` | study_id、site_id（DB が id と同じ値を入れる）、site_code（試験の施設番号。001 からの自動の連番）、institution_code（試験の中で一意。なければ DB が S＋6 桁）、name_ja / name_en（試験ごとの施設名）、status（準備中・登録中・登録終了・終了・中止。中止は準備中に戻せる）…（全文は表の下） | 試験の参加施設（URS-SITE-001。DS-04 3.1・3.2、4 章。2026-12-16 に施設マスタ `sites` をなくし、施設を試験ごとに持つ） |
| `users` | login、email、name、password_digest、password_changed_at、locked_at、failed_attempts、last_used_at、status | 利用者（個人ごとに一意、URS-USR-001） |
| `password_histories` | user_id、password_digest | 再利用禁止の判定用 |
| `mfa_credentials` | user_id、kind（totp）、secret（暗号化）、confirmed_at | 多要素認証 |
| `roles` | study_id（null = 管理者権限）、code、name、permissions（text[]）、blinded、site_scoped、active | 試験ごとのロール。試験の作成時に標準のロールを入れ、以後は spec の `roles` から公開のときに写す（DS-01 5.2、DS-11 7.3） |
| `role_assignments` | user_id、study_id、site_id（null = 全施設）、role_id、active、granted_by | 試験 × 施設 × ロール（URS-USR-002） |
| `change_requests` | study_id、kind（site_bulk / user_bulk / publish）、payload、payload_sha256、status、requested_by、decided_by | 本番の MCP が作る承認待ちの申請。決定は画面で。施設の一括は `site.manage`、ユーザーの一括は `user.manage` を持つ人（どちらも申請した本人も可。2026-12-16）、公開は申請者以外（DS-04 7 章） |

**表の続き:**

- **`study_sites`**（主な列の全文）: study_id、site_id（DB が id と同じ値を入れる）、site_code（試験の施設番号。001 からの自動の連番）、institution_code（試験の中で一意。なければ DB が S＋6 桁）、name_ja / name_en（試験ごとの施設名）、status（準備中・登録中・登録終了・終了・中止。中止は準備中に戻せる）、irb_approved・head_approved・contract_signed（審査委員会の承認・実施医療機関の長の許可・契約を書類で確かめたかの印。2026-12-16 に日付から変えた）、timezone。

**症例・データ**

| 表 | 主な列 | 説明 |
|---|---|---|
| `subjects` | study_id、study_site_id、subject_no、status、is_test、enrolled_on（SYS.ENRLDT）、eligibility_confirmed_on、randomized_on（SYS.RANDDT）、treatment_ended_on（治療終了日）、ended_on（観察終了日）、consent_withdrawn_on、withdrawal_data_use | 症例。subject_no は `<施設番号>-<施設内連番>` を DB が採番し、個人情報を含めない（URS-DAT-001）。（続きは表の下） |
| `event_instances` | study_id、subject_id、event_oid、repeat_no、opened_after_end_confirmed | Visit の実施（追記のみ）。終了後に開ける条件は DS-05 7 章 |
| `form_instances` | study_id、event_instance_id、form_oid、study_version_id、entry_status、completed_by / at | フォームの記録。入力時の定義の版を持つ。入力完了は入力者が押す（DS-05）。SDV・署名・フリーズとロックは列を足さず別の表に持ち、状態はビュー `form_states` で返す（DS-10） |
| `item_group_rows` | study_id、form_instance_id、group_oid、row_no、removed_by / at、remove_reason | 項目グループの行（繰り返しでないグループは行 1）。行の削除は印を付けるだけで値は残す |
| `item_data` | study_id、form_instance_id、group_oid、row_no、item_oid、value（text）、value_num、value_date_lo / hi、state（value / not_done）、source（entry / derived / system / test_data）、version、updated_by、updated_at | **1 値 1 行**。部分日付は取りうる範囲（lo / hi）も持つ。（続きは表の下） |

<details>
<summary>表の続き（subjects・item_data）</summary>

- **`subjects`**（説明の続き）:
  - 状態の遷移・撤回の扱いは DS-05 4 章。
  - 治療終了日・観察終了日・同意撤回日は spec で指定したフォームの値から入る（DS-05 4.2）。
- **`item_data`**（説明の続き）:
  - 修正は version を上げて上書きし、前の値は監査証跡に残す（URS-AUD-004）。
  - 監査証跡は DB のトリガが書く（DS-05）。

</details>

- `item_data` の値は文字列で正規化して持ちます（日付は ISO 8601、部分日付は `2027-03` / `2027`、選択肢はコード）。数値と日付は検索・集計用に `value_num`・`value_date_lo / hi` にも入れます。
- 一意制約: `(study_id, form_instance_id, group_oid, row_no, item_oid)`。

**チェック・クエリ**

| 表 | 主な列 | 説明 |
|---|---|---|
| `check_results` | study_id、check_oid、form_instance_id、row_no、subject_id、event_instance_id、outcome（pass / fail / skip / void）、refs_digest、study_version_id、evaluated_at、suppress_digest | 評価単位（チェック × 対象のフォーム × 行）ごとの最新の判定。入力完了のフォームの fail にシステムクエリが付く（DS-06） |
| `check_runs` | study_id、kind（nightly / publish_recheck / manual / uat_trial）、status、scope、study_version_id、件数 | 全例バッチと UAT の試行の実行記録（DS-06） |
| `deviations` | study_id、query_id、check_result_id、check_oid、subject_id、event_instance_id、refs_digest、recorded_by、recorded_at | 逸脱一覧（`deviation: true` のチェックのシステムクエリを「データは正しい」で閉じたもの。DB のトリガだけが書く。DS-07） |
| `queries` | study_id、number（`qry_` + ULID）、form_instance_id・group_oid・row_no・item_oid（対象）、check_oid、check_result_id、origin（system / dm / monitor / ai_draft）、status（open / answered / closed / cancelled）、text（日本語・英語）、raised_by…（全文は表の下） | クエリ（URS-QRY-001、002。状態はやりとりの追記で DB が変える。DS-07） |
| `query_messages` | study_id、query_id、kind（answer / requery / close / cancel）、close_kind、body、author_id | やりとり（追記のみ。DS-07） |
| `query_drafts` | study_id、number（`qdr_` + ULID）、mcp_plan_id、対象（form_instance_id・group_oid・row_no・item_oid）、text、reason、evidence・evidence_versions（jsonb）、status…（全文は表の下） | AI 下書き（URS-QRY-003〜005。承認はクエリの発行で行い、発行したクエリの approved_draft_id から下書きをたどる。DS-07） |

**表の続き:**

- **`queries`**（主な列の全文）: study_id、number（`qry_` + ULID）、form_instance_id・group_oid・row_no・item_oid（対象）、check_oid、check_result_id、origin（system / dm / monitor / ai_draft）、status（open / answered / closed / cancelled）、text（日本語・英語）、raised_by、approved_draft_id、close_kind。
- **`query_drafts`**（主な列の全文）: study_id、number（`qdr_` + ULID）、mcp_plan_id、対象（form_instance_id・group_oid・row_no・item_oid）、text、reason、evidence・evidence_versions（jsonb）、status（pending / approved / edited_approved / rejected / expired）、decided_by、reject_reason、expire_reason。

**割付・署名・監査**

| 表 | 主な列 | 説明 |
|---|---|---|
| `allocations` | study_id、subject_id、seq、allocation_no、stratum、levels、factors（jsonb）、design_digest、allocated_at | 割付の記録（群・乱数値・割付数を除く）。URS-RND-006（DS-09） |
| `unblinded.allocation_arms` | allocation_id、arm、u・v（乱数値）、block_no、counts、imbalance、best | **群と、群を推測できる値（乱数値・割付数・不均衡スコア）は別スキーマ**。通常のアプリの DB ロールからは読めない（3.4） |
| `unblinded.allocation_lists`・`allocation_list_entries` | study_id、file_sha256、uploaded_by、retired_at ／ stratum、seq、arm、rand_no | 割付表方式の割付表（URS-RND-003） |
| `signatures` | study_id、subject_id、target_type（subject / form_instance / unblinding_event）、target_id、meaning、signer_id・signer_name（署名時の氏名）、content_sha256、reauth_id、signed_at、invalidated_at・reason | 電子署名（URS-ESG-001〜005、URS-LCK-002。DS-10） |
| `signature_reauths` | user_id、session_id、kind（id_password / password）、verified_at、consumed_at | 署名の再認証の成功。1 行を 1 署名が 2 分以内に消費する（DS-10 4.5） |
| `sdv_records` | study_id、item_data_id、item_version、verified_by / at、revoked_at | SDV の記録。今の版の記録があれば SDV 済み（DS-10 5 章） |
| `data_locks`・`data_lock_releases` | scope（study / subject / form）、level（freeze / lock）、reason、released_at ／ 申請・承認・却下 | フリーズとロック、ロック解除の申請と承認（URS-LCK-001〜004。DS-10 6 章） |
| `audit_events` | study_id、seq、occurred_at、actor_id、channel、origin、action、target、old_value、new_value、reason、request_id、mcp_plan_id、prev_hash、hash | 監査証跡（4 章） |
| `access_logs` | study_id、occurred_at、actor_id、channel、tool、filters、returned（jsonb）、request_id | 読み取りの記録（URS-MCP-008、URS-AUD-007） |
| `mcp_plans` | study_id、number（`pln_` + ULID）、tool、env、effect、input（jsonb）、base、changes（jsonb）、validation、applicable、digest（DB が計算）、created_by、expires_at、applied_at・applied_request_id | MCP の plan レコード（MCP 設計書 7 章）。適用しなかったものも保存期間まで残す（DS-08） |
| `mcp_daily_read_totals` | study_id、user_id、read_date、subjects、warned_at | 1 日の読み取り数と警告（DS-08 7 章。作業表 `mcp_daily_reads` と組） |

### 2.3 試験定義の取り込み

1. spec YAML を受け取り、`spec/schema/study_spec.schema.json` で検証する。
2. lint 相当の参照検査と EC-DSL の構文検査、EC テストを、Ruby の検証エンジンで実行する（`spec_lint.py` と同じ規則。8 章の差分テストで一致を確認）。
3. 正規化した `spec_json` と、検索用の `metadata_items` を作る。
4. 前の版との差分を計算する。公開版を基にした draft では、変更を 2.4 の規則で分類し、移行できない変更はエラー、自動で移行する変更は影響件数とともに報告する。
5. draft の新しい改訂として保存する（MCP では plan / apply の 2 段階、画面では差分確認画面を経る）。

**定義の変更とデータの関係:** フォームは入力した時点の版（`form_instances.study_version_id`）で表示・検証します。公開版を更新したときの既存フォームの扱いは 2.4 の移行規則に従います。

### 2.4 公開版を更新したときの移行規則（URS-REL-005）

**変更の種類で、自動で移行するか、変更そのものを認めないかを決めます。** 判定は spec の plan（差分計算）で行い、移行できない変更を含む plan はエラーにします。

| 変更の種類 | 扱い | 移行の内容 |
|---|---|---|
| ラベル、ヘルプ、選択肢の表示名、英語訳の変更 | 自動 | 既存フォームを新しい版に付け替える（値は変わらない） |
| 項目・項目グループ・フォーム・Visit の追加 | 自動 | 既存フォームでは空欄として表示する。必須項目を追加した場合は、既存フォームでは未入力の警告として扱う |
| 選択肢の追加 | 自動 | 値は変わらない |
| 桁数・許容範囲・必須の変更 | 自動 | 値は変わらない。既存の値が新しい条件に合わない場合は、移行後のチェックでクエリが出る |
| エディットチェックの追加・変更・無効化、Visit ウィンドウの変更 | 自動 | 移行後に全例バッチチェックを再実行し、判定が変わったものだけクエリを発行・自動クローズする |
| データ型の変更、単位の変更、項目・選択肢の削除、繰り返しの有無の変更、項目の別フォーム・別グループへの移動（属性ごとの分類は DS-03 6.2） | **不可** | 新しい項目（新しい OID）を作り、古い項目は「使用終了」にする。使用終了の項目は新規入力では表示せず、入力済みの値は表示・エクスポートに残す |

- **使用終了の指定:** spec の項目・選択肢・フォーム・Visit に `retired`（`reason` 必須、`protocol_version`・`replaced_by` は任意）を付けます。Visit の使うフォームは、その Visit だけで使用終了にできます（`forms[]` の要素を `{form, retired}` にする。DS-03 6.2）。CRF 見本では省き、aCRF では灰色にして注記（版・後継・理由）を付けて残します。書き方と lint の検査は試験スペック解説書 5.4 を参照。
- **影響の提示と承認:** UAT の plan で変更を分類し、その分類を公開パッケージ（7.2）の manifest に入れます。本番は取り込み前に、本番のデータで変更ごとの移行対象のフォーム数・症例数を数えて承認画面に示し、**公開の承認と一緒に承認**します（移行だけの承認は設けない）。
- **移行の記録:** 本番への取り込み後、`worker` がフォーム単位で版を付け替え、フォームごとに監査証跡（操作 = 版の移行、変更前後の版、公開申請の ID）を記録します。移行中のフォームは入力をロックし、完了後に解除します。
- **署名との関係:** 値が変わらない移行では、署名を無効化しません（署名は値の内容ハッシュに対するもの）。

### 2.5 試験定義の作成支援（URS-PRT-004・006）

試験定義（spec YAML）の案と、人がレビューする資料は、EDC の外（運用リポジトリの Claude Code）で作ります。EDC は、出来上がった spec を 2.3 の手順で取り込みます。

| 作るもの | 作り方 | 要求 |
|---|---|---|
| spec の案 | CRF 仕様書作成スキル（運用リポジトリの `.claude/skills/crf-spec/`）がプロトコルから作る（続きは表の下） | — |
| CRF 仕様書（Excel） | `spec/tools/spec_to_xlsx.py`。レビュー欄と、確認事項・プロトコル外の追加のシートを付ける | URS-PRT-004 |
| プレビュー | `spec/tools/crf_render.py` の CRF 見本・aCRF（紙の CRF の形。HTML・PDF）。EDC に取り込んだ後は、画面からも CRF 見本・aCRF（入力画面と同じ部品で描き、aCRF は CDASH の変数の注釈。SDTM の aCRF は EDC の外。2026-12-13）を出せる（DS-12 11 章） | URS-PRT-004 |
| プロトコル改訂の変更案 | スキルのプロトコル改訂モード。新旧のプロトコルの差分を一覧にし、旧版の spec に変更を反映した案を作る。公開済みの要素は消さず `retired` にする（2.4）。EDC に取り込むと、plan の差分（2.3 の 4）で変更の分類と影響が出る | URS-PRT-006 |

**表の「spec の案」の続き:**

- プロトコルは EDC に登録済みの原本を MCP の `protocol_get`（5 分・1 回かぎりの URL）で受け取り、spec の `study.protocol` に版と本文の SHA-256 を書く（EDC が登録した原本と照らす。DS-03 決定 16。2026-12-14）。
- 各要素に出典（プロトコルの版・章節）を付け、項目 OID は命名のルール（32 文字まで・標準の名前は `cdash`・ドメイン＋語幹・DAT・TIM。DS-03 決定 17）で付け、`spec/tools/spec_lint.py` で検証する。

**案と、取り込んだ後の扱い:**

- AI が作るのは案までです。レビューの記録（`spec_reviews`、2.2）がなければ UAT 版に反映できません。
- **取り込んだ後の修正（2026-12-12 の決定。DS-03 決定 6〜14）:** EDC の外の Claude Code（MCP。利用者の個人の Claude のアカウントで、別のウィンドウ）に頼むと、`spec_plan` → `spec_apply` で下書きの新しい改訂（AI 支援）ができます。`spec.review` を持つ人（変更した本人も可）が EDC のビューアー（版の詳細の「AI の変更とレビュー」）で、AI が作った・変えた要素を 1 つずつ前と今を比べて「レビュー済みにする」か「差し戻す」（EDC がその要素を前の内容に戻した改訂を作る）を選びます。未レビューの要素が残る改訂は UAT に展開できません（DS-03 決定 1・13・14）。EDC のサーバは AI を呼びません。画面のサイドバーから Claude Code を開けます。MCP を使えるのは、AI の下書きを作れる権限（`spec.define` か `query.draft`）を持つ試験だけです（DS-08 決定 12）。小さな直し（決定 3 の範囲）は画面編集でも行えます。
- EDC に取り込んだ後は、版の画面の「出力」から CRF 仕様書（Excel。SDTM の列を除き、AI の変更のレビューの結果をレビュー結果の列に入れる）と CRF 見本・aCRF（CDASH）（HTML・PDF）も出せます（DS-03 決定 11、DS-12 11 章）。SDTM 周り（SDTM の aCRF・変換・define.xml）は EDC と別のシステムで考えます（2026-12-13 の決定）。
- スキルとツール、MCP の接続設定（`.mcp.json`）は、運用リポジトリの `.claude/` などで Git により版管理し、その手順で変更します（URS-QMS-009）。EDC 本体のリリース（7.3）とは別です。
- 確かめ方は DS-14 の OQ-PRT-01・02（手動）です。AI の出力の中身は合否の判定に使いません。

### 2.6 拡張の余地（URS-EXT-001〜004）

今の版では作りません。後から足すときに表の作りを大きく変えずに済むよう、足す場所を決めておきます（DS-14 RV-13 で確かめる）。

| 拡張 | 足す場所 | 今の設計で使えるもの |
|---|---|---|
| ePRO・eCOA（URS-EXT-001） | 値の発生源 `item_data.source`（今は `entry`・`derived`・`system`・`test_data`）に被験者の入力（例 `subject`）を足し、施設の入力と同じ表で区別する。被験者の入口は新しい経路（`channel`）とし、監査証跡の `origin` でも区別する。被験者の認証は利用者（`users`）とは別に設ける | 項目単位の値の表（2.2）、値の版と監査証跡、フォームの状態、エディットチェックとクエリ |
| 電子同意（URS-EXT-002） | 同意説明文書は `protocol_documents` と同じ形（版・SHA-256・ウイルス検査・S3）で、文書の種類を足す。同意の取得の記録は新しい表（症例・文書の版・同意日・取得者・撤回）とし、症例の従属表（テスト症例の削除）とアーカイブの登録（DS-13 5 章）に足す | 文書の原本の管理（DS-03）、症例の同意撤回日（`subjects.consent_withdrawn_on`） |
| 安全性 DB 連携・E2B(R3)（URS-EXT-003） | 出力の種類（`export_jobs.kind`）に E2B を足し、有害事象のフォームから E2B(R3) の要素への対応表を spec に持たせる | 出力の依頼・抽出時点・監査証跡・ダウンロードの期限（DS-12） |
| 外部システムの API（URS-EXT-004） | 外部システムごとに OAuth のクライアント（Doorkeeper）とサービス用の利用者を登録し、新しい経路（例 `api`）で受ける。処理は画面・MCP と同じサービスの骨格（DS-01 3 章）を通し、権限の確認・RLS・監査証跡・アクセスログを同じに効かせる | 認可サーバ（8 章）、文脈とサービスの骨格（DS-01） |

- どの拡張も、DB の検査（`channel`・`origin`・`source`・文書の種類・出力の種類の CHECK）を広げる DDL の変更、アーカイブの登録、OQ のケースの追加が要ります。
- 薬剤番号・在庫（URS-RND-012）は 12 章の残る確認事項 No.1 です。

---

## 3. セキュリティとアクセス制御

### 3.1 ログインと多要素認証（URS-SEC-003〜005）

| 項目 | 方式 |
|---|---|
| パスワード | Rails 8 の認証機能（`has_secure_password`、bcrypt）。12 文字以上、3 種以上の文字種、**有効期限 1 年**、直近 5 回の再利用禁止（初期値。設定で変更可）。多要素認証を必須とする前提で期限を長めにした（NIST SP 800-63B は定期変更を推奨しないため、頻繁な変更による弱いパスワードを避ける）。漏えいの疑いがあるときは管理者が即時の変更を強制できる |
| ロック | 5 回連続の失敗でロックし、システム管理者に通知。ロックから 30 分で自動で解除し、それより前は管理者が解除できる（どちらも監査証跡に記録。DS-02 2 章） |
| 多要素認証 | TOTP（認証アプリ）を全員に必須。初回ログイン時に登録 |
| セッション | 無操作 30 分でタイムアウト、最長 12 時間。同じ利用者の同時ログインは 1 つまで（新しいログインで古い方を終了）。詳細は DS-02 7 章 |
| MCP のトークン | アクセストークン 15 分。リフレッシュトークンは使うたびに交換し、最初の認可から 7 日で失効（24 時間使わなければ失効）。詳細は DS-02 11 章 |
| 長期未使用 | 一定期間（初期値 90 日）使っていないアカウントを自動で無効化（URS-USR-006） |
| 教育訓練 | EDC の外（組織の手順と教育記録）。ロールを付与する人が、付与の前に必要な教育訓練の完了を確かめる（URS-USR-005。DS-01 5.2。2026-12-19 の決定） |

### 3.2 電子署名（Part 11 §11.50、§11.70、§11.200）

- 署名の画面で、署名の意味（作成・レビュー・承認・責任）を表示し、**ID とパスワード**を入力させる。同じセッション内の 2 回目以降はパスワードだけ（§11.200(a)(1)(ii)）。多要素認証はログインで済んでいるため、署名ではパスワードの再入力で本人確認する。
- 署名レコードには、署名者、署名日時、意味、**対象の内容のハッシュ（`content_sha256`）**を持たせ、対象と切り離せないようにする（§11.70）。
- 署名後に対象のデータが変わったら、署名を無効化（`invalidated_at`）し、再署名を求める（URS-ESG-005、URS-LCK-002）。
- 署名者の氏名・日時・意味は、画面・印刷・PDF に必ず表示する。
- 責任医師の署名の単位（症例ごと / 指定したフォームごと）と、署名を使うかは試験ごとに spec（`study.signatures`）で決める。既定は GCP の試験が症例単位で使い、非 GCP は使わない（DS-10 決定 1、6）。
- 再認証の成功は `signature_reauths` に記録し、署名の関数が 2 分以内に 1 回だけ消費する。無効化は値・行・フォーム・症例の状態の変更のトリガが同じトランザクションで行い、`sig_verify` がトリガをすり抜けた変更を検出する（DS-10 4 章）。

### 3.3 認可（画面・MCP 共通）

`Access::Policy.allowed?(user, permission, study:, site:)` に一本化します。

- ロールの権限（`roles.permissions`）と、試験 × 施設の付与（`role_assignments`）で判定する。
- 試験のロールは spec（`roles`）に書き、CRF と同じく UAT で確かめ、公開の承認（電子署名）を経て反映する（spec ガイド 13 章、DS-11 7.3）。画面・MCP からロールを直接変えない。
- MCP では、これに加えて**トークンのスコープ**と**環境の効果**（`mcp/schema/generated/policy.json`）を確認する（MCP 設計書 3 章）。`policy.json` は起動時に読み込み、ツールごとの権限を Rails のコードに直接書かない。

### 3.4 試験間の分離と盲検の担保（RLS と DB ロール）

**試験間の分離（URS-SEC-006）:**

```sql
-- 例: item_data の RLS
ALTER TABLE item_data ENABLE ROW LEVEL SECURITY;
CREATE POLICY study_isolation ON item_data
  USING (study_id = ANY (current_setting('app.study_ids')::bigint[]));
```

- アプリは各トランザクションの最初に `SET LOCAL app.study_ids = '{...}'` を実行し、その利用者が権限を持つ試験だけを見えるようにする。`SET LOCAL` なので、コネクションプールで次の利用者に設定が残らない。
- RLS を回避できるロール（BYPASSRLS）はアプリに使わせない。試験横断の処理（利用者・管理者権限の管理など）は、試験に属さない表だけで行う。

**盲検の担保（URS-RND-008、URS-AI-005）:** 割付群は、アプリの通常の DB ロールでは**読めない**ようにします。

| DB ロール | 使う場所 | 権限 |
|---|---|---|
| `edc_app` | web・mcp・worker の通常処理 | `unblinded` スキーマへの権限なし |
| `edc_unblinded` | 非盲検統計担当者の画面と緊急キーオープンだけが使う別の接続（同じアプリ内、専用のコントローラ） | `unblinded` スキーマの読み取り |
| （関数） `rand_allocate(study_id, subject_id)` | 割付の実行（`edc_app` が画面から呼ぶ） | `SECURITY DEFINER`。群を計算して `unblinded` に書き込み、呼び出し元には割付番号・割付順・割付日だけを返す（DS-09） |

- MCP の接続は常に `edc_app` を使うため、AI はどの経路でも群を読めません。MCP ツール定義の検査（出力に `arm` などがないこと、MCP 設計書 R12）と合わせて二重に防ぎます。
- 盲検ロールのエクスポートは `edc_app` で作るため、群は含まれません（URS-EXP-006）。割付群の出力は `unblinded` スキーマの関数（`edc_unblinded`）だけで行い、`rand.unblinded_view` と `export.blinded` の両方を要します（DS-12 7.5）。
- 例外は試験の終わりのキーオープン（URS-RND-013。DS-09 決定 21・8.1）です。試験単位のロックの間に DM（`rand.key_open_request`）が電子署名で申請し、別の人（LEAD_DM、`rand.key_open_approve`）が電子署名で承認すると（取り消せない）、その後のデータの出力の症例の CSV に群・割付番号・割付因子の水準が入ります（`export_key_open_rows`。承認済みのキーオープンに結んだ出力だけ。DS-12 決定 29）。画面と MCP は盲検のままです。

### 3.5 暗号化と鍵

- 通信は TLS 1.2 以上（ALB、RDS、内部の HTTPS）（URS-SEC-001）。**本番環境のインターネットからの入口（ALB）は TLS 1.3 だけ**にする（2026-12-22 の決定。例外は 3.5.1）。
- RDS・S3・バックアップは KMS のカスタマー管理キーで暗号化（URS-SEC-002）。TOTP の秘密鍵は、さらにアプリ側で Active Record Encryption により暗号化する。割付表はアプリ側では暗号化しない（割付を DB 内の関数で行うため、DB が平文で読む必要がある）。`unblinded` スキーマの権限（3.4）と KMS による保存時の暗号化で守る（DS-09 7 章）。
- 出力の zip は、ダミーデータを除き AES-256 で暗号化する。パスワードは出力ごとに EDC が作り、依頼した本人だけが画面で見る（DS-12 7.7。リスクアセスメント R09）。
- 公開パッケージの署名には、UAT アカウントの KMS 非対称鍵（署名専用）を使う（7 章）。
- インターネットからの入口は AWS WAF（マネージドルールと流量制限。`web` と `mcp` でルールを分ける。1.2）。脆弱性診断は年 1 回以上と重要な変更の時に行い、依存ライブラリの脆弱性は CI で検査する（7.3）（URS-SEC-007）。
- **画面の応答のヘッダー**（リスクアセスメント R04・R07、OI-B34）: すべての画面に CSP を付ける（`config/initializers/content_security_policy.rb`）。スクリプト・通信・送信は自分のオリジンだけで、inline・eval のスクリプトとほかのサイトの枠への埋め込みを止める。style の inline（Mantine が使う）と、`data:` の画像（CSS の中のアイコン）は許す。OAuth のリダイレクト先を送信先に足すのは、ログインと同意の画面だけ（8 章）。すべての応答に `Cache-Control: no-store` も付け、共用の PC のブラウザのキャッシュに臨床データを残さない（スクリプト・CSS・画像のファイルは除く）。

#### 3.5.1 接続する端末の制限（2026-12-22。決定 11）

本番環境は、許可した PC からだけ接続できるようにします。人の認証（ID・パスワード・TOTP）は今のままで、その前に端末を確かめます。UAT には付けません（テスト症例とダミーデータだけのため）。**まだ作っていません。AWS の構成と一緒に作ります。**

| 項目 | 設計 |
|---|---|
| 方式 | クライアント証明書。ふだんの入口の ALB の相互 TLS（検証モード）で、証明書のない接続を EDC に届く前に断る |
| 単位 | PC 1 台に 1 枚。共用の PC も 1 枚。証明書には氏名・メールを入れず、施設番号と端末の番号だけを入れる |
| 発行 | EDC 専用のプライベート認証局。公的なサーバ証明書は使わない。認証局の置き場所（AWS Private CA など）と有効期間（案: 1 年）は AWS の構成で決める |
| 失効 | 紛失・廃棄・施設の終了のとき、失効の一覧を ALB の信頼ストアに入れる。EDC にも端末の台帳を置き、台帳で止めた端末はその場で断る（案） |
| 記録 | ALB が渡す証明書の番号から端末の番号を引き、ログインの記録に残す（案） |
| 例外の施設 | 証明書を入れられない施設は、理由・リスク評価・承認を記録して例外にできる。ALB の検証は入口（リスナー）ごとの設定なので、**例外の施設だけの別の入口**を作り、施設の固定の IP アドレスに限る。その入口からは、例外の施設に限った付与を持つ人だけがログインできるようにする（案。証明書のある施設・DM・管理者が、例外の入口で制限を避けるのを防ぐ） |
| MCP | `/mcp` と認可の画面も同じ入口を通す。Claude Code に証明書と鍵のファイル（PEM）を `CLAUDE_CODE_CLIENT_CERT`・`CLAUDE_CODE_CLIENT_KEY` で渡す。**ログイン・トークンの更新・ふだんの通信のすべてで使われることを実機で確かめた**（下） |
| TLS の版 | **1.3 だけ**（画面と MCP）。使えない端末がある施設だけ、理由・リスク評価・承認を記録して 1.2 を許す。ALB の TLS の方針も入口（リスナー）ごとなので、**1.2 を許す別の入口**を使う。この入口でもクライアント証明書は求め、暗号は「高セキュリティ型」に合わせる（案）。UAT は 1.2 以上のまま |
| 監視 | ALB の死活の確認は、証明書の要らない内側の経路（`/up`）で行う |

**Claude Code の実機の確かめ（2026-12-22）。** Windows の Claude Code 2.1.355 と、証明書のない接続を TLS の段階で断る使い捨ての MCP サーバ（この PC の中、TLS 1.3 だけ）で行った。AWS の ALB では、環境ができてから確かめる。バリデーションの記録ではない。

| 場合 | 結果 |
|---|---|
| 証明書なし、別の認証局の証明書 | つながらない。ログインも始められない。画面の文は「TLS handshake failed」などで、証明書がないためとは出ない |
| 証明書あり（環境変数、設定ファイルの `env` のどちらでも） | 接続、ツールの一覧と呼び出し、サーバからの通知の経路（GET）のすべてで証明書が使われた |
| OAuth（事前登録のクライアント、固定ポート） | メタデータの取得、コードとトークンの交換、トークンの更新のすべてで証明書が使われた。認可の画面はブラウザで開くので、**ブラウザの側にも証明書が要る** |
| パスワード付きの鍵 | `CLAUDE_CODE_CLIENT_KEY_PASSPHRASE` を渡せばつながる。渡さなければつながらない |

- 渡し方はファイルのため、Claude Code を使う PC では、ブラウザ用に OS の証明書ストアへ入れるほかに、鍵のファイルも置くことになる。鍵にはパスワードを付け、ファイルは本人だけが読めるようにする。取り出せない形でストアに入れた鍵は、この方法では渡せない。Claude Code を使わない施設の PC には、鍵のファイルを残さない。
- 変数は、公式の文書のとおり利用者の設定（`~/.claude/settings.json`）か環境変数に書く。リポジトリの設定には書かない。

- 例外の施設は、ガイドラインの端末の制限を満たさないまま使うことになる。IP アドレスで分かるのは施設の出口だけで、端末は見分けられない。

#### 3.5.2 侵入の検知・消せないバックアップ・AWS の管理（案。AWS の構成と一緒に作る）

| 項目 | 設計 |
|---|---|
| 侵入の検知 | GuardDuty を全アカウント・東京と大阪で有効にし、log-archive のアカウントに集める。S3・RDS のログイン・ECS の保護も使う。重さが「高」以上の知らせは、すぐにシステム管理者に届ける |
| 操作の記録 | 組織の CloudTrail を log-archive に集め、消せないように保管する。GuardDuty・CloudTrail・バックアップの設定を止める操作は、組織の方針（SCP）で禁じる |
| 消せないバックアップ | AWS Backup のボールト（東京・大阪）に Vault Lock をかけ、保持の間（35 日の案）は管理者も消せなくする。**確定した後は誰も外せない**ため、日数を確かめてから確定する。RDS の自動バックアップ（PITR）は Vault Lock の対象にならないので、日次のスナップショットを AWS Backup で取る |
| AWS へのログイン | IAM Identity Center だけにし、全員に多要素認証を求める。長く使うアクセスキーは作らない。ルートユーザーにも多要素認証を付け、ふだんは使わない |
| DB の管理 | インターネットから直接はつながない。多要素認証を済ませた人が Session Manager を通ってつなぎ、IAM 認証の短い時間だけの資格を使う。つないだ記録（pgaudit）を残す |
| 攻撃のときの遮断 | 入口を止める（WAF・ALB の固定の応答）、疑わしいタスクをネットワークから切り離す（セキュリティグループ）、資格を止める、の 3 つを手順にする（OP-03） |

### 3.6 規制区分による違い（URS-REG-001・002）

試験ごとの規制区分（spec の `study.regulatory_category`、`studies.regulatory_category` = `gcp`・`non_gcp`）で変わるのは、次だけです。

| 変わるもの | GCP | GCP 非適用 | 設計 |
|---|---|---|---|
| 責任医師の電子署名・SDV | 既定で使う | 既定で使わない（spec で使える） | DS-10 決定 6 |
| 施設を登録中にする条件 | 審査委員会の承認・実施医療機関の長の許可の確認と責任医師に加えて、契約の確認が要る | 審査委員会の承認・研究機関の長の許可の確認と責任医師（2026-12-16 から。それまでは承認日だけ） | DS-04 4.2 |
| spec の検査 | 署名を使わない設定に警告を出す | — | `spec_lint.py` |

**区分によらず同じもの（URS-REG-002）:** 認証と多要素認証、権限と RLS による試験間の分離、監査証跡（追記のみ・ハッシュ連鎖・日次の検証と外部保管）、アクセスログ、暗号化、バックアップと復元（9 章）、保存とアーカイブ（保存期間は試験ごとに設定する）、電子署名を使うときの仕組み（再認証・内容のハッシュ・無効化・検証の記録）。DB の関数とトリガは区分を見ずに効きます。OQ では、区分の違う 2 つの試験で確かめます（DS-14 OQ-REG-01）。

---

## 4. 監査証跡（URS-AUD-001〜007）

### 4.1 記録する内容

`Audit::Record` が、変更系サービスの同じトランザクション内で `audit_events` に書き込みます。記録項目は URS-AUD-002 のとおりです（操作者、UTC の日時とタイムゾーン、操作内容、変更前後の値、変更理由、操作経路、発生源）。MCP 経由の変更には `request_id` と `mcp_plan_id` も入れます。

### 4.2 追記のみと改ざん検出

| 対策 | 内容 |
|---|---|
| DB 権限 | `edc_app` には `audit_events` の SELECT だけを許す。追記は関数 `audit_append`（SECURITY DEFINER）だけが行い、連番・日時・ハッシュ・操作者・操作経路は関数がセッション変数から付ける（アプリが指定できない）。詳細は DS-01 7 章 |
| トリガ | UPDATE・DELETE を拒否するトリガを置く（権限設定の誤りへの備え） |
| ハッシュ連鎖 | 試験ごとに `seq` を連番で振り、`hash = SHA-256(prev_hash ‖ 行の内容)` を記録する。日次ジョブで連鎖を検証し、不一致があれば QA とシステム管理者に通知 |
| 外部保管 | 日次で前日分を S3（Object Lock・コンプライアンスモード、保存期間 = 試験の保存期間）に書き出す（URS-REC-005） |

- **連番の採番:** 試験ごとの連番は、試験単位のアドバイザリロックの下で採番します。書き込みの直列化は試験内に限られるため、試験間の性能には影響しません。
- **見読性:** 監査証跡は症例・フォーム・項目・利用者・期間で検索・表示でき（URS-AUD-006）、PDF・CSV で出力できます（URS-AUD-005、URS-REC-006）。

### 4.3 アクセスログ

MCP の読み取り（`subject_list`、`form_data_get` など）と、画面で 1 例ずつ開いた症例・フォーム・クエリ（DS-01 8.1）、ログイン・ログアウト・ログイン失敗・権限変更は `access_logs` に記録します（URS-MCP-008、URS-AUD-007）。読み取りでは、返した症例 ID とフォームの一覧を残します。

---

## 5. データ入力とエディットチェック

### 5.1 フォームの保存（`DataCapture::SaveForm`）

1. 権限、フォームの状態（ロック・署名済みか）、定義の版を確認する。
2. 入力の検証（型、桁、ハードレンジ、必須、部分日付の形式）。フォーム（行ごとに入力完了にするフォームは行）を一度でも入力完了にした後に保存済みの値を変える場合と、入力必須の項目を未実施にする場合は理由が必須（URS-DAT-003。DS-05 決定 13。一時保存の間の変更は理由を求めない）。
3. 変わった項目だけ `item_data` を更新する。監査証跡は `item_data` のトリガが同じトランザクションで書く（変更理由はセッション変数 `app.reason`。DS-05）。
4. 同じトランザクション内で、**変わった項目を参照するチェックだけ**を即時評価する（5.2）。
5. fail の判定は画面に警告として出す。**入力完了を押した時点で**まだ fail のものにシステムクエリを発行し、pass（又は対象外）になったチェックの未解決システムクエリは自動でクローズする（URS-EC-004）。「データは正しい」で閉じたクエリは、参照する値が変わるまで再発行しない（DS-06 6 章）。
6. 署名済みのフォームなら署名を無効化する。

### 5.2 EC-DSL エンジン（Ruby）

| 項目 | 方式 |
|---|---|
| 構成 | `lib/ecdsl/`（字句解析・構文解析・評価）。Python 版 `ecdsl.py` と同じ文法・関数・三値論理（Kleene）・部分日付の比較規則 |
| 依存関係の索引 | 定義の版ごとに、チェック → 参照項目（`refs_of`）の索引を作る。保存時は変わった項目から、評価すべきチェックを引く |
| 評価の単位 | チェックの target が繰り返し項目なら行ごと、Visit ウィンドウ（`in_window`）は Visit ごとに評価する。Day 1 はその Visit の起点（spec の `window.anchor` の日付: 割付日・登録日・日付の項目。2026-12-15）で、起点の項目が変わればそのチェックを評価し直す |
| データの読み込み | 1 症例分の `item_data` を 1 回の問い合わせで読み、メモリ上で評価する |
| 不明（UNKNOWN） | 判定不能はクエリを出さない（skip） |

**Visit の予定（DS-05 決定 14・7.2、2026-12-15）:** 同じ `window` と起点から、症例ごとに Visit の予定日・許容範囲・入力期限（許容範囲の終わり + 入力の猶予日数）を、画面を開くたびに計算します（保存しない）。症例一覧と症例の詳細に印（もうすぐ・実施できる・入力待ち・期限切れ・予定日未定）を出し、週 1 回、施設の時刻で月曜 8 時台に期限切れの件数をデータ入力の人と責任医師へメールで知らせます。

**全例バッチ（URS-EC-003、007）:** 症例を 500 例ずつのジョブに分けて `worker` で並列に評価します。5 万例を 1 時間で終えるには毎秒約 14 例が必要で、1 例あたりの評価を 50 ms 以内に収めれば、ワーカー 2〜4 台で達成できる見込みです（性能試験で確認）。バッチは判定の書き込みがあるため主 DB で行います。実行は毎晩・版の更新（`recheck` の変更）の直後・DM の手動で、クエリにするのは入力完了のフォームだけです（DS-06 7 章）。

### 5.3 Python 版との一致の確認（差分テスト）

Ruby 版を正式なエンジン（バリデーション対象）、Python 版を参照実装とし、CI で次を毎回実行します。

1. **spec のテストケース:** EX-001 とサンプル試験のすべての EC テスト（現在 129 件以上）を、Ruby 版で実行して期待どおりか確認する。
2. **差分テスト:** EC-DSL の式とデータをランダムに生成し（部分日付・空欄・繰り返し・`where`・`this()` を含む）、Python 版と Ruby 版の結果が一致することを確認する。生成した式と結果は保存し、不一致は回帰テストに加える。
3. **lint 規則:** `spec_lint.py` と Ruby の検証で、エラー・警告の判定が一致することを確認する。

**試作の結果（2026-12-04。OI-B15）:** 1・2 を試作で確かめた。Ruby 版 `spec/ruby/lib/ecdsl.rb`（標準ライブラリだけ）を作り、共通のテストケース `spec/tests/ecdsl_cases.yaml`（143 件）と spec のテスト 148 件が Ruby 版でも合格した。差分テスト `spec/tests/test_ecdsl_diff.py` は、10 個の乱数の種で計 10 万ケース（構文の誤りの文言、構文木、参照、値の型、run_check）がすべて一致した。途中で見つかった次の点は、Python 版（参照実装 v0.2）の規則にして両方を直した（spec ガイド 8.3.1）。
- Python の言語仕様にたまたま従っていた振る舞い: 文字列の連結・真偽値の足し算（誤りにした）、`in` の右側の文字列（部分文字列の検索になっていた。誤りにした）、`sum` の足し方（Python の版で丸めが違う。正確に丸めた和にした）、全角の数字・空白（不正な文字にした）、暦にない日付（誤りにした）。
- 桁あふれ: Python は例外、Ruby は無限大だった。どちらも不明にした。
- `round` は Ruby の `Float#round` が Python と違う（`round(2.675, 2)` が 2.68）。Ruby 版は有理数で丸めて Python と同じにした。Rails の実装でも `Float#round` を使わない。
- **YAML の読み込み:** Psych（Rails）と PyYAML（Python）で、引用符のない `12:30`・`1,000`・`yEs` の値が違う。spec_lint のエラーにした（spec ガイド 10 章）。Rails の spec の取り込みは Psych で読み、日付・時刻は書いたとおりの文字列にする（試作 `spec/ruby/lib/spec_yaml.rb`）。
- 3（lint の一致）は、Rails で lint を実装するときに作る。

---

## 6. クエリ・割付・署名・ロック

### 6.1 クエリと AI 下書き

- 発行元（system / dm / monitor / ai_draft）を区別して記録する（URS-QRY-002）。AI 下書きを承認して発行したクエリは、承認者を発行者とし、元の下書き（`approved_draft_id`）を残す。
- AI 下書きは `query_drafts` に入り、DM の承認画面に並ぶ。承認・修正して承認・却下（理由必須）を記録し、採用率を集計できる（URS-QRY-005）。
- 下書きの文面の検査（実日付・Day 表記・盲検語）は `mcp/tools/ai_view.py` の `check_query_text` を Ruby に移植し、同じテストベクトルで確認する。DM が承認時に文面を直した場合も、発行前に盲検語の検査を行う（URS-QRY-007）。

### 6.2 割付（URS-RND-001〜012）

| 項目 | 方式 |
|---|---|
| 方式 | 置換ブロック法（固定・可変ブロック）、層別ブロック法、最小化法（Pocock-Simon、ランダム要素付き）、割付表方式 |
| 直列化 | 試験単位のアドバイザリロック（`pg_advisory_xact_lock`）で割付を 1 件ずつ処理（URS-RND-005） |
| 乱数 | 割付ごとに暗号論的乱数（`gen_random_uuid()`）から 48 ビットの整数を取り、その値を記録（`u`、新しいブロックのサイズを選ぶときは `v`）。シードは持たない設計とし、再現は記録した値で行う。計算は整数・分数で厳密に行う（DS-09 5 章） |
| 記録 | 層別因子の値と水準、層、設計のハッシュ（`allocations`）。その時点の各群の割付数、不均衡スコア、乱数値、群（`unblinded` スキーマ）（URS-RND-006） |
| 割付表方式 | 非盲検統計担当者（`rand.list_upload` と `rand.unblinded_view`）が画面から登録。層ごとに「表の登録順 → 表の中の順番」で使う。使っていない表は使用中止にできる |
| 検証 | 記録を R のリプレイ用形式で出力し、`r-verify` タスクで再計算して一致を確認（URS-RND-007）。シミュレーションによる妥当性レポートも R で作る（URS-RND-011） |
| 前提条件 | 適格性の確認と層別因子の入力が済んでいない症例は割付できない（URS-RND-004）。層別因子の水準は DB の中で評価する（条件は「項目 比較 定数」と `in [...]` だけ） |
| 緊急キーオープン | 権限者が理由を入力し電子署名して実行（再認証の記録を消費し、意味「緊急キーオープン」の署名を残す。DS-10）。関係者へ自動通知（URS-RND-009） |

### 6.3 SDV・署名・ロック

- SDV は項目単位・フォーム単位で、**値の版**ごとに記録する。対象は spec のフォーム・項目の印と、各施設の最初の n 例の全項目。値が修正されるとその項目だけ未了に戻る（DS-10 5 章）。
- データの固定は 2 段階: **フリーズ**（値の変更は不可、クエリ・SDV・署名は可。解除は理由だけ）と**ロック**（すべて不可。未解決クエリがあればかけられない。解除は申請と別の人の承認）。単位はフォーム・症例・試験（DS-10 6 章）。
- ロック・ロック解除は理由と承認を要し、監査証跡に記録する（URS-LCK-003、004）。ロック中のフォームは、入力・クエリ・クエリ下書き（MCP の除外理由 `form_locked`）・SDV・署名を受け付けない。拒否は DB のトリガでも行う。
- フォームの表示の状態は「ロック > フリーズ > 署名済み > SDV 済み > クエリあり > 入力完了 > 入力中 > 未入力」（ビュー `form_states`）。

---

## 7. 環境とリリース

### 7.1 AWS アカウントの構成

| アカウント | 用途 |
|---|---|
| `edc-dev` | 開発・自動テスト。実データなし |
| `edc-uat` | 試験の構築（MCP の定義変更はここだけ）、UAT、ソフトウェアの検証（OQ） |
| `edc-prod` | 本番。MCP は読み取り・クエリ下書き・申請だけ |
| `log-archive`（共通） | CloudTrail・監査証跡アーカイブ・OQ の自動の記録の集約。本番・UAT と CI の OQ 用のジョブから書き込みのみ（OQ の記録は DS-14 決定 18） |

本番と UAT のネットワークはつなぎません。受け渡しは 7.2 のパッケージだけです。

データベースは自分がどの環境かを表 `edc_environment`（1 行、マイグレーションが入れる）で知り、UAT のテスト症例（`TEST-` で始まる番号）の作成と削除を UAT・開発に限ります（DS-05 11 章）。行がなければ本番とみなします。

### 7.2 公開パッケージ（UAT → 本番）

MCP の `release_apply(target: production)` または UAT の画面で公開を申請すると、`Release::BuildPackage` が次を作ります。

```text
EX-001_v1.0_<ULID>.edcpkg（zip）
  manifest.json      … 試験、版、元の改訂番号、各ファイルの SHA-256、申請者、申請日時、
                        UAT 試行の結果（不一致 0 件）、レビュー記録の要約、
                        変更の分類（2.4。変更ごとの移行の扱いと、再実行するチェック）
  spec.yaml          … 公開する spec（原文）
  spec.json          … 正規化した spec
  signature.bin      … manifest.json に対する署名（UAT アカウントの KMS 非対称鍵）
```

1. UAT は、本番アカウントの `release-inbox` バケット（UAT からは書き込みだけ許可）にパッケージを置く。
2. 本番はパッケージを検出し、**署名と各ファイルのハッシュを検証**してから、本番のデータで移行の影響（変更ごとの対象フォーム数・症例数）を数え、公開申請（`change_requests`）として承認画面に出す。検証に失敗したもの、移行できない変更を含むもの、基準の公開版・版の番号が本番と合わないものは取り込まない。
3. 承認者（申請者と、前の公開版以降の定義の作成者のいずれとも別人。ログイン ID で照合）が内容、UAT の結果、移行の影響を確認し、電子署名すると、本番に公開版として取り込む（二者承認、URS-REL-004）。署名は `release_approvals` に残す。版の番号は自動で付ける（最初は v1.0、プロトコルの版が変われば主番号、それ以外は副番号）。
4. 承認と同時に全施設で既存フォームの移行が始まる。フォーム（OID）ごとに 1 トランザクションで定義の版を付け替え（値・署名は変えない。フリーズ・ロック中のフォームも付け替え、自動計算のやり直しは飛ばして一覧に残す）、付け替えが終わるまでそのフォームは入力できない。すべて終わった後、必要ならワーカーが `publish_recheck` を依頼する。
5. 取り込んだパッケージは改変できない領域に保存し、公開版と紐付ける。本番の承認・却下の結果は、本番が「結果の知らせ」（本番アカウントの KMS 非対称鍵で署名）にして UAT アカウントの `release-results` バケット（本番からは書き込みだけ許可）に置き、UAT のシステムが本番の公開鍵で確かめて記録する（UAT 側の公開版。次の差分の基準になる。2026-12-13 の決定。知らせが届かないときだけ、UAT の画面で人がパッケージ ID と版の番号を記録する）。

詳しくは DS-11（`design/detailed/DS-11_Release.md`）。

署名の検証に使う公開鍵は、本番の設定（IaC）に固定して持ちます。UAT の鍵を差し替えるときは、本番の設定変更（変更管理）を伴います。結果の知らせの検証に使う本番の公開鍵も同じく UAT の設定に固定します。

### 7.3 ソフトウェアのリリース

- GitHub（組織のリポジトリ）でコードを管理し、プルリクエストでコードレビュー（AI が書いたコードを含む、URS-QMS-002）。開発者と承認者を分ける（URS-QMS-004）。
- AI が下書きしたコード・文書は、AI を操作した人がレビューしてもよい。そのことをレビューの記録に書き、レビューした人をその開発者とみなす。OQ の確認者・QA の承認・リリースの承認など、別の人と決めた承認・確認は変えない（DS-14 決定 19）。AI のコミットとプルリクエストは AI 用のアカウント（GitHub App など）から出し、AI を操作した人が自分のアカウントで承認する。main はブランチ保護で、人の承認 1 件と CI の合格を必須にする（DS-14 決定 20）。
- CI: 単体・結合テスト、EC エンジンの差分テスト、MCP 定義の検査（`mcp_tools_check.py`）、AI ビュー変換のテストベクトル、依存ライブラリの脆弱性検査（下の項）。OQ 用のジョブは、リリース候補のタグで DDL のテストなどを流し、記録を `log-archive` の S3（Object Lock）に置く（DS-14 5.2）。
- 依存ライブラリの脆弱性検査（CI の `audit` のジョブ。2026-12-22 の決定）: gem は bundler-audit（`Gemfile.lock` を ruby-advisory-db と比べる）、画面の部品は npm audit（`package-lock.json`）。重さによらず、指摘が 1 件でもあれば CI を落とす。push・プルリクエストのたびと、毎週月曜の 9 時（日本時間）の定期実行で流す（コードを変えていない間に公表されたものを拾う）。まず版を上げて直し、直せないもの（直した版がない・このアプリで起こらない）だけを、理由・確かめた日と人・見直す時期を書いて `web/config/bundler-audit.yml` の除外に入れる（npm は除外の仕組みがないため、`package.json` の `overrides` で直した版を使う）。Python の部品（spec のツール）は開発の PC と CI だけで使うため対象にしない（本番のアプリの Python は、アーカイブの検証ツールの標準ライブラリだけ）。コンテナイメージの OS の部品の検査は、AWS の構成のときにイメージの置き場所（ECR）の検査で行う。
- コンテナイメージは 1 つ作り、dev → uat → prod の順に**同じイメージ**を展開する。本番への展開は承認ゲートを通す。

---

## 8. MCP サーバの実装方針

MCP ツールの一覧と入出力は MCP 設計書と `tools.yaml` を正とします。ここでは Rails 側の実装方式だけを定めます。

| 項目 | 方式 |
|---|---|
| エンドポイント | `mcp` サービスの `/mcp`（Streamable HTTP、ステートレス）。JSON-RPC・HTTP・Bearer トークンの確認・保護リソースのメタデータは公式の Ruby SDK（`mcp` gem）を使う（Ruby の試作で評価して採用。DS-08 決定 1）。入力の検査とエラーの形は SDK に任せず `Mcp::Dispatcher` で行う |
| 認証 | Doorkeeper のアクセストークン（認可コード＋PKCE）。MCP の認可仕様に合わせ、保護リソースのメタデータ（RFC 9728）と認可サーバのメタデータ（RFC 8414）を公開する |
| クライアント登録 | **事前登録のみ**。Claude Code 用の公開クライアント（クライアントシークレットなし、PKCE 必須）を環境ごとに 1 つ登録する。リダイレクト先は `http://localhost:<固定ポート>/callback` の 1 つだけ（完全一致。Claude Code はこの形で送る）。動的クライアント登録（DCR）のエンドポイントは提供せず（認可サーバのメタデータに `registration_endpoint` を載せない）、登録していないクライアントの認可要求は拒否する。クライアントの登録・変更は管理画面で行い、監査証跡に記録する |
| ログイン画面の CSP | `form-action` に `'self'` と**登録済みリダイレクト URI のオリジン**（`http://localhost:<固定ポート>`）を入れる。ブラウザ（Chromium）は送信後のリダイレクト先にも `form-action` を適用するため、`'self'` だけだとログイン後に Claude Code へ戻れない（試作で確認） |
| ツール一覧 | `generated/tools.<env>.json` を起動時に読み込み、利用者の権限で絞って `tools/list` に返す |
| 振り分け | `Mcp::Dispatcher` がツール名からハンドラを呼ぶ。ハンドラは入力を JSON Schema で検証し、対応するサービスを `channel: :mcp, origin: :ai_assisted` で呼ぶ |
| plan / apply | `Mcp::PlanStore`（`mcp_plans`）。digest は DB が計算する。期限（30 分）、同一利用者・同一環境・基準の確認、1 回限りの適用は DB の関数 `mcp_plan_apply` が確かめ、MCP 経路の変更は apply 中の plan の中でだけ DB が通す（MCP 設計書 7 章、DS-08 6 章）。plan は適用の有無にかかわらず試験の保存期間まで残し、アーカイブに含める |
| 読み取り | 読み取り専用レプリカを使う。応答の前に必ず `AiView::Transform` を通す。`mcp/tests/ai_view_cases.yaml` の全ケースで Python 版と一致させる |
| 1 日の読み取り数 | 1 人が 1 日に値を読んだ症例数が試験ごとの目安（既定 500）を超えたら、止めずにアクセスログに印と警告を残し、試験の管理者にメールで知らせる（DS-08 7 章） |
| 流量制限 | 利用者ごとに 1 分 120 回（初期値） |

---

## 9. 非機能

| 要件 | 設計 |
|---|---|
| 可用性 99.5%、RPO 5 分（東京リージョンの中の障害。リージョン全体の障害では最後の日次の複製まで）、RTO 4 時間（URS-AVL-001〜005） | RDS Multi-AZ＋PITR（RPO 5 分以内）、ECS は複数 AZ。AWS Backup で日次スナップショットを大阪リージョンへ複製。リージョン障害時は大阪で IaC から再構築（RTO 4 時間の手順を復元テストで確認） |
| 応答 2 秒（95 パーセンタイル、同時 500 人）（URS-PRF-001） | フォーム表示は 1 フォーム分の `item_data` を 1 回で読む。定義（spec_json）は版ごとにキャッシュ。性能試験で確認 |
| 規模（URS-PRF-002、URS-REG-004） | 試験ごとのパーティションで 1 表あたりの行数を抑える（10 万例 × 約 2,000 値 ≒ 2 億行が試験あたりの上限の目安）。数万症例のレジストリでの入力・検索・出力が性能要件を満たすかは性能試験で確かめる（DS-14 11 章。規模と合格基準は本番の実装のときに決める） |
| 保存（URS-REC-001〜006、URS-EXP-007） | 試験ごとの保存期間（終了の承認日から起算）。試験終了（試験全体のロックが前提、申請と別の人の電子署名）でアーカイブ（定義、データ、監査証跡、文書、施設ごとの症例 PDF、DB なしで使える検証ツール）を S3 Object Lock に出力し、確定の承認の後に、アーカイブと照合してからパーティションを切り離して DB から削除する。満了の 180・30 日前に通知し、廃棄は申請と承認を経て記録を残す。満了日は申請と承認で延長できる（短くはしない）。（続きは表の下） |
| 3 省 2 ガイドライン（URS-SEC-008） | 対応表（`design/operations/guideline_mapping.md`。運用設計書 11 章）。満たしていないものはその 3 章 |

**表の続き:**

- **保存（URS-REC-001〜006、URS-EXP-007）**（設計の続き）:
  - アーカイブには利用者の一覧（ログイン ID と氏名）も入れる。
  - 終了の後も付与の取り消しはできる（DS-13）。

---

## 10. テストとトレーサビリティ

- RSpec のテストに要件 ID を付け（例: `it "...", urs: "URS-MCP-005"`）、トレーサビリティマトリクスを自動生成する（URS-QMS-003）。
- **共有テスト資産:** 次は Python の参照実装と Rails の両方で同じファイルを使う。
  - EC-DSL: spec の EC テスト、差分テストの生成結果
  - AI ビュー変換・クエリ文の検査: `mcp/tests/ai_view_cases.yaml`
  - MCP の入出力: `mcp/schema/generated/tools.*.json`（応答を `outputSchema` で検証）
- 割付: R によるリプレイ検証を OQ に含める。R の再計算（`r_verify.R`）は Claude が書き、統計担当者がレビューして確認する（AI を操作した人でもよい。DS-14 決定 3・16・19）。
- OQ（DS-14）: DDL のテストの実行ツールが記録（ログ・結果・環境の版・対象ファイルの SHA-256）を出し、人が行うケースは手動の記録書に残す。自動のケースは開発者、手動のケースは DM 担当者が行い、開発に関わらない DM 担当者が確認し、組織の QA が報告書を承認する。自動の記録は `log-archive` の S3（Object Lock）、署名した記録は組織の文書管理に、使用終了の後、最も遅い試験の満了日まで残す（DS-14 決定 17・18）。トレーサビリティの表は `design/detailed/oq/trace_urs.py` が設計書から作る。性能試験は本番の実装まで保留。
- 性能試験・復元テスト・脆弱性診断は、本番開始前と重要な変更時に行う。
- **AWS のエミュレータ（AWS Emulator）:** 開発者の PC と CI で、S3・KMS（署名）・Secrets Manager・SES の呼び出しと Terraform の適用を AWS 公式の AWS Emulator で試す。次は**エミュレータでは確認しない**。
  - IAM の権限・Object Lock・アカウントをまたぐアクセスは確認しない。エミュレータは IAM を再現しないためで、UAT の実アカウントで確認する。
  - RLS・パーティションは確認しない。実際の PostgreSQL（CI のコンテナ、UAT の RDS）で確認する。
  - エミュレータでの結果は IQ/OQ のバリデーション記録に使わない。バリデーションは UAT・本番の実環境で行う。
  - エミュレータは人のレビューを経ずに作られたとされるため、エミュレータで通っても実環境で必ず確かめる。

---

## 11. URS との対応（主なもの）

| URS | 設計の章 |
|---|---|
| URS-MCP-001〜009 | 8 章、MCP 設計書 |
| URS-SEC-001〜006 | 3 章 |
| URS-AUD-001〜007 | 4 章 |
| URS-EC-001〜007 | 5 章 |
| URS-QRY-001〜008 | 6.1、MCP 設計書 4.1 G |
| URS-RND-001〜012 | 6.2、3.4 |
| URS-PRT-004、URS-PRT-006 | 2.5 |
| URS-PRT-005 | 2.2（spec_reviews）、2.3 |
| URS-REL-001〜006 | 2.3、7.2 |
| URS-ESG-001〜005 | 3.2 |
| URS-LCK-001〜004 | 3.2、6.3 |
| URS-ENV-001〜003 | 7.1〜7.3 |
| URS-DAT-001〜008 | 2.2、5.1 |
| URS-AVL-001〜005、URS-PRF-001〜004、URS-REC-001〜006 | 9 章、4.2 |
| URS-QMS-002〜005 | 7.3、10 章 |
| URS-REG-001〜002 | 3.6 |
| URS-REG-004 | 9 章 |
| URS-EXT-001〜004 | 2.6 |

---

## 12. 決定事項と残る確認事項

**決定事項（2026-12-02）**

| No | 事項 | 決定 | 反映先 |
|---|---|---|---|
| 1 | IaC のツール | **Terraform**。state は環境ごとのアカウントの S3 に置く | 1.2 |
| 2 | 公開版を更新したときの既存フォームの移行 | **変更の種類で決める**。表示・追加・チェックの変更は自動で移行し、型の変更・削除などは不可（新しい項目を作り、古い項目は使用終了）。影響は公開の承認と一緒に承認 | 2.3、2.4、7.2 |
| 3 | パスワードの有効期限 | **1 年**（多要素認証の必須を前提） | 3.1 |
| 4 | MCP の Ruby SDK | 公式 SDK（`mcp` gem）を詳細設計の初めに試作で評価する。Streamable HTTP・ツール一覧・入出力の検証を満たせば使い、満たさなければ JSON-RPC 部分を自作する。認可は SDK に任せず Rails（Doorkeeper）側で行う。**→ 2026-12-03 に Ruby の試作（`mcp/prototype_rb/`、mcp 1.12.0）で評価し、採用した（DS-08 決定 1）** | 8 章 |
| 5 | Claude Code の OAuth クライアント | **事前登録**。システム管理者が Claude Code 用の公開クライアントを環境ごとに 1 つ登録し、クライアント ID を `.mcp.json` に書く。動的クライアント登録（DCR）は実装しない | 8 章、MCP 設計書 10 章 |
| 6 | メール送信 | **Amazon SES**（東京）。本文に臨床データを含めない | 1.2 |
| 7 | 使用終了の属性 | **`retired`**（理由は必須、プロトコルの版・後継は任意）。対象は項目・選択肢・フォーム・Visit。CRF 見本では省き、aCRF では灰色＋注記で残す。spec スキーマ・lint・CRF 描画・CRF 仕様書に実装済み（テスト `spec/tests/test_retired.py`） | 2.4、解説書 5.4 |
| 8 | Claude Code の事前登録クライアントの設定 | `.mcp.json` の `oauth: {clientId, callbackPort}` で指定できることを Claude Code 2.1.334 で確認した。EDC に登録するリダイレクト URI は `http://localhost:<固定ポート>/callback`。Claude Code の最低版は 2.1.231 | 8 章、MCP 設計書 10 章 |
| 9 | Claude Code の PKCE 対応と固定ポート | MCP サーバの試作（`mcp/prototype/`）で**実機確認済み**（中身は表の下） | 8 章、MCP 設計書 10 章 |
| 10 | 開発・CI の AWS | **AWS Emulator** を使う。IAM・Object Lock・アカウント間・RLS は実環境で確認し、エミュレータの結果をバリデーション記録にしない | 10 章 |
| 11 | 接続する端末の制限（ユーザー、2026-12-22） | **クライアント証明書を PC 1 台ごとに発行し、本番環境だけに適用する。** 入れられない施設は、理由を記録して例外を認める | 3.5.1 |
| 12 | 本番環境の入口の TLS の版（ユーザー、2026-12-22） | **1.3 だけ。** 使えない端末がある施設だけ、理由を記録して 1.2 を許す。UAT は 1.2 以上のまま | 3.5、3.5.1 |
| 13 | 東京リージョン全体の障害で失う範囲（ユーザー、2026-12-22） | **大阪への複製は 1 日 1 回のまま。** 最大で約 1 日分の入力・署名・割付を失うことを受け入れる。URS の RPO 5 分は東京リージョンの中の障害に限る（URS v0.12） | 9 章 |

**No.9 の実機確認の中身:**

- Claude Code 2.1.334 は認可要求に `code_challenge`（S256）と `resource` を付け、トークン要求で `code_verifier` を送る（EDC 側の検証が S256 で一致）。PKCE なしの要求は EDC が拒否する。
- ログイン後、Claude Code から読み取り 4 ツール（whoami・study_list・subject_list・form_data_get）を呼べた。
- 固定ポートは 53682 としたが、2026-12-23 にやめ、`localhost` ならどのポートの戻り先も受けるようにした（DS-02 11.1）。

**残る確認事項**

| No | 事項 | 案 |
|---|---|---|
| 1 | **キット番号・在庫管理**（保留中） | 決まったら `Randomization` モジュールに追加する。群と同様に `unblinded` スキーマで扱う |
| 2 | **オープンソース公開と有償サービス**（構想。ユーザー、2026-12-13） | AGPLv3 で公開し、サーバーの準備と CSV（コンピュータ化システムバリデーション）を有償で提供する。公開の前に確かめる 6 点（著作権の帰属・貢献の受け方・AGPL 13 条・CSV の文書の公開の範囲・商標・履歴と部品のライセンスの点検）を課題管理表の OI-D14〜D19 に置いた |

<details>
<summary>改訂履歴（クリックで展開）</summary>

今の版 0.37 はドラフト。日付は、元の文に改訂の日付が書かれているものだけ（ないものは「—」）。

| 版 | 日付 | 内容 |
|---|---|---|
| 0.2 | 2026-12-04 | 2026-12-04 に、設計の参照がなかった要件を 2.5・2.6・3.6・9 章に足した（DS-14 15 章 No.8）。 |
| 0.3 | — | OQ の担当と記録の保管（DS-14 決定 16〜18）を 7.1・7.3・10 章に反映した。 |
| 0.4 | — | AI の下書きのレビュー（DS-14 決定 19）を 7.3・10 章に反映した。 |
| 0.5 | — | 残る確認事項の決定（`open_items.md` OI-A01・A02・A10）を 2.4・3 章・7.3 に反映した。 |
| 0.6 | — | EC-DSL の Ruby 版の試作と差分テストの結果（`open_items.md` OI-B15）を 5.3 に足した。 |
| 0.7 | — | ロールと教育訓練の要件を spec に書き、公開のときに写す決定（`open_items.md` OI-A11）を 2.2・3.3 に反映した。 |
| 0.8 | — | 画面の作りを React・Mantine（Inertia）に変えた決定（2026-12-07）を 1.1 に反映した。 |
| 0.9 | — | ERB の画面をすべて React に移した（2026-12-08 の決定）ことを 1.1 に反映した。 |
| 0.10 | 2026-12-12 | spec の修正を EDC の外の Claude Code と EDC のビューアーで行う決定（2026-12-12、DS-03 決定 6〜11）を 2.5 に反映した。同じ日に、施設の一括の申請の決定の規則を表の `change_requests` の行に反映した。 |
| 0.11 | 2026-12-12 | 同じ日に、AI の下書きを取りやめ、`spec_apply` がすぐ改訂を作り、要素ごとにレビュー・差し戻し、未レビューでは UAT に展開できない形（DS-03 決定 1・8・13・14）を 2.5 に反映した。 |
| 0.12 | 2026-12-13 | 2026-12-13 に、AGPLv3 でのオープンソース公開と有償サービスの構想を 12 章の残る確認事項 No.2 に足した。 |
| 0.13 | 2026-12-13 | 同じ日に、PDF を作るヘッドレス Chromium と、CRF 仕様書を PDF にする LibreOffice をコンテナに入れることを 1.1 に、EDC の aCRF を CDASH の変数の注釈にし SDTM の aCRF を外したこと（DS-03 決定 11）を 2.5 に反映した。 |
| 0.14 | 2026-12-13 | 同じ日に、本番の承認・却下の結果を本番が署名した結果の知らせで UAT に戻す決定（DS-11 決定 10 の変更）を 1 章の構成図と 7.2 に反映した。 |
| 0.15 | 2026-12-14 | 2026-12-14 に、SAS の出力を読込プログラムだけにし、XPORT・縦持ちの CSV・ODM-XML をやめたユーザーの決定（DS-12 決定 2・3・27）を 2 章の部品の表に、出力を主 DB で処理する決定（URS v0.5 の URS-PRF-004）を 2 章の構成に反映した。 |
| 0.16 | 2026-12-14 | 同じ日に、プロトコル原本を MCP で渡すこと（UAT と本番。本番には公開パッケージで原本を送る）と項目 OID の命名のルール（DS-03 決定 16・17）を 2.5 に足した。 |
| 0.17 | 2026-12-14 | 同じ日に、subjects に治療終了日を足し、症例の日付をフォームから取ることを 2.2 の表に書いた（DS-05 4.2）。 |
| 0.18 | 2026-12-15 | 2026-12-15 に、変更の理由を入力完了の後だけに求め、未実施の理由を入力必須の項目だけにしたこと（DS-05 決定 13、URS v0.6 の URS-DAT-003）を 5.1 に反映した。 |
| 0.19 | 2026-12-15 | 同じ日に、Visit ごとの起点（`window.anchor` の日付）と Visit の予定（DS-05 決定 14・7.2）を 5.2 に足した。 |
| 0.20 | 2026-12-15 | 同じ日に、キーオープン（DS-09 決定 21・8.1）の後のデータの出力に割付群を入れることを 3.4 に足した。 |
| 0.21 | 2026-12-16 | 2026-12-16 に、施設の登録開始の条件（審査委員会の承認・実施医療機関の長の許可・契約の確認の印（日付の列はなくした）、GCP 非適用の責任医師。DS-04 決定 3）を 2.2 の表と 3.6 の区分の表に反映した。 |
| 0.22 | 2026-12-16 | 2026-12-16 に、施設を試験ごとに持つようにした（試験横断の施設マスタ `sites` をなくした。DS-04 0.7）ことを 2.2・2.3 の表に反映。 |
| 0.23 | 2026-12-16 | 同じ日に、施設の状態に中止を足した（DS-04 0.8）ことを 2.2 の表に反映。 |
| 0.24 | 2026-12-16 | 同じ日に、ユーザーの一括の申請を試験の `user.manage` を持つ人（申請した本人も可）が決めることを 2.3 の `change_requests` に反映した（DS-04 0.11）。 |
| 0.25 | 2026-12-19 | 2026-12-19 に、ユーザーの決定で教育訓練を EDC の外（組織の手順と教育記録）にした（DS-01 5.2）ことを 1.3・2.2・3.1・3.3 に反映した。 |
| 0.26 | 2026-12-22 | 2026-12-22 に、冒頭の対応する要求を URS v0.10 にし、関連文書の MCP ツール設計書の古い版の表記を外した（段階 26）。 |
| 0.27 | 2026-12-22 | 2026-12-22 に、冒頭の対応する要求を URS v0.11 にした（URS の試験横断の権限の要件で、試験横断の権限と本番環境で付けられるものを、標準の管理者権限の実装に合わせた。段階 27-1 の突き合わせで見つけた）。 |
| 0.28 | 2026-12-22 | 2026-12-22 に、7.3 の依存ライブラリの脆弱性検査の中身（gem と画面の部品、指摘があれば失敗、毎週の定期実行、除外の決まり、対象にしないもの）を書いた。段階 27-2 で CI にないことに気づき、段階 28 で作った。 |
| 0.29 | 2026-12-22 | 2026-12-22 に、3 省 2 ガイドラインの対応表（段階 29-3）への参照に直した。 |
| 0.30 | — | 4.3 に、画面での症例の閲覧を残すことを足した。 |
| 0.31 | — | 接続する端末の制限（クライアント証明書）の決定を 3.5.1 と 12 章に足した。 |
| 0.32 | — | 3.5.1 に、Claude Code の MCP の通信でクライアント証明書が使われることの実機の確かめを書いた。 |
| 0.33 | — | 本番環境の入口の TLS を 1.3 だけにする決定を 3.5・3.5.1・12 章に書いた。 |
| 0.34 | — | 侵入の検知・消せないバックアップ・AWS の管理の多要素認証を 3.5.2 に足し、リージョンの障害で失う範囲の決定（日次の複製のまま）を 9 章・12 章に書いた。 |
| 0.35 | 2026-12-22 | 2026-12-22 に、すべての画面の CSP とキャッシュに残さない印を 3.5 に書いた。 |
| 0.36 | — | 出力の zip の暗号化を 3.5 に書いた。 |
| 0.37 | — | Claude Code の固定ポートをやめた（12 章 No.9）。 |

</details>
