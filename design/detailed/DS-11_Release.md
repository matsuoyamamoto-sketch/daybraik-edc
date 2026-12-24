# DS-11 UAT 展開・公開・移行（Release）詳細設計書

| 項目 | 内容 |
|---|---|
| 文書番号 | EDC-DS-11 |
| 版 | 0.23 |
| 作成日 | 2026-12-03 |
| 上位文書 | 基本設計書（design/basic_design.md）2.4・7.2、URS v0.10 の URS-REL-001〜006、URS-ESG-001〜004、URS-USR-002・003、MCP 設計書（mcp/docs/mcp_tool_design.md）の D. リリース |
| 前提 | DS-01 共通基盤（文脈・監査証跡・RLS）、DS-02 Identity（署名の再認証）、DS-03 StudyBuild（版・要素・レビュー・プロトコル原本・差分と移行の分類）、DS-04 Sites（`change_requests`）、DS-05 Subjects・DataCapture（フォームの記録）、DS-06 EditChecks（UAT の試行・`publish_recheck`）、DS-08 MCP（plan / apply の照合）、DS-10 Signatures（再認証の記録・フリーズとロック） |
| 後続 | DS-12（版の履歴・承認記録の出力）、DS-13 アーカイブ、DS-14 OQ |
| DDL | `ddl/11_release.sql`（テスト `ddl/tests/12_release_test.sql`） |

## 目次

- [1. 決定事項](#1-決定事項)
- [2. 範囲と環境](#2-範囲と環境)
- [3. 流れ](#3-流れ)
- [4. UAT 展開（Release::DeployUat、release_deploy_uat）](#4-uat-展開releasedeployuatrelease_deploy_uat)
- [5. 公開の申請（Release::BuildPackage、release_build_package）](#5-公開の申請releasebuildpackagerelease_build_package)
- [6. 本番の取り込み（Release::ImportPackage、release_import）](#6-本番の取り込みreleaseimportpackagerelease_import)
- [7. 承認と却下](#7-承認と却下)
- [8. 既存フォームの移行（release_migrate_form）](#8-既存フォームの移行release_migrate_form)
- [9. UAT 側の結果の記録（本番の結果の知らせ release_package_receive_result、届かないとき release_package_record_result）](#9-uat-側の結果の記録本番の結果の知らせ-release_package_receive_result届かないとき-release_package_record_result)
- [10. 版の番号（決定 4、edc_release_next_label）](#10-版の番号決定-4edc_release_next_label)
- [11. 版の履歴と承認記録](#11-版の履歴と承認記録urs-rel-006)
- [12. MCP との対応](#12-mcp-との対応)
- [13. 記録（監査証跡）](#13-記録監査証跡)
- [14. 表](#14-表)
- [15. エラー](#15-エラー)
- [16. テスト](#16-テスト)
- [17. 要求・規制との対応](#17-要求規制との対応)
- [18. 実行結果](#18-実行結果)
- [19. 残る確認事項](#19-残る確認事項)

---

## 1. 決定事項

| No | 事項 | 決定 | 決定者・日付 |
|---|---|---|---|
| 1 | 既存フォームを移す時期 | **承認したときに全施設を一斉に移す。** 承認と同時に公開版を作り、既存のフォームはフォーム（OID）ごとに順に新しい版へ付け替える。付け替えが終わるまで、そのフォームの値は入力できない | ユーザー、2026-12-03 |
| 2 | 承認者になれない人 | **申請者と、前の公開版からの下書きの改訂を作った人の全員**（MCP で適用した人を含む）。本番は UAT と DB が別のため、ログイン ID で照合する（承認者の今の ID と前の ID。前の ID は DS-02 3.1 の `user_login_history`。2026-12-19） | ユーザー、2026-12-03 |
| 3 | フリーズ・ロック中のフォーム | **版は付け替える。値は変えない。** 署名も無効にしない。自動計算のやり直しで値が変わるものは、フリーズ・ロック中は行わず、移行の記録に一覧として残す。**フリーズの解除・ロックの解除の承認の後、システムが自動でやり直す**（2026-12-11 に「DM が手動で」から変更。8.3） | ユーザー、2026-12-03・2026-12-11 |
| 4 | 公開版の番号 | **自動で付ける。** 最初の公開は v1.0。前の公開版から `study.protocol.version` が変わったら主番号を上げる（v2.0）。それ以外は副番号を上げる（v1.1） | ユーザー、2026-12-03 |
| 5 | UAT 展開の前提 | 下書きの改訂（エラーがないことは適用の時点で確認済み）で、**未レビューの AI 支援要素がない**こと（DS-03 決定 14）。2026-12-02 の「AI 生成要素のレビューは UAT 展開には要らない（公開の申請で必要）」を、2026-12-12 に変えた（レビューのないものは UAT 版に上げられない）。公開の申請の前提条件 `ai_reviewed` も残す | 本書、ユーザー 2026-12-12 |
| 6 | 公開の申請の前提条件 | ① 申請する UAT 版が最新の UAT 版 ② その UAT 版の下書きに未レビューの AI 支援要素がない ③ その UAT 版で最後に終わったチェックの試行（`uat_trial`）が不一致 0 件 ④ spec の `study.protocol.version` のプロトコル原本が登録済み（検査済み・取り下げなし）⑤ 結果を記録していないパッケージがない ⑥ 試験が終了・アーカイブでない…（全文は表の下） | 本書（MCP 設計書 `release_plan`、DS-03 7.2）、ユーザー 2026-12-13 |
| 7 | 署名・SDV の設定の変更の分類（DS-03 6.2 に追加） | `study.signatures`・`study.sdv`、フォーム・項目の `sdv` の変更は **`relabel`（警告: 署名・SDV の対象が変わる。記録済みの署名・SDV は残る）** | 本書 |
| 8 | UAT 版・公開版を作る経路 | **本書の関数だけが作る。** アプリが `study_versions` に `uat`・`published` の行を直接入れることは DB で拒否する（フォームの移行を伴うため） | 本書 |
| 9 | フォームの入力に使う版 | 本番は最新の公開版、UAT は最新の UAT 版（DS-05 の `edc_study_version_id` を環境で分ける）。UAT 側の公開版の行は、差分の基準と履歴のためだけに持つ | 本書 |
| 10 | UAT 側の公開版の記録 | **本番が承認・却下の結果を「結果の知らせ」（本番の鍵で署名した JSON）にして UAT の結果の受け取り箱に置き、UAT のシステムが本番の公開鍵で確かめて記録する**（9 章）。UAT の人は結果を写さない（最終の確認は本番の承認で行う）。知らせが届かないとき（本番に届かず取り込めなかった、置けなかった）だけ、UAT の画面で人が記録する（パッケージ ID と版の番号と確かめの印）。（続きは表の下） | 本書、ユーザー 2026-12-13 |
| 11 | 承認の電子署名 | 公開の承認は DS-10 の再認証の記録（`signature_reauths`）を 1 回消費し、`release_approvals` に署名を残す（症例に属さないため `signatures` とは別の表） | 本書（DS-04 の「公開の署名は DS-11」を受けて） |
| 12 | ロール | **spec の `roles` を、UAT 展開と本番の承認のときに EDC に写す**（7.3。前は教育訓練の要件 `trainings` も写していたが、2026-12-19 の決定で教育訓練を EDC の外にしてやめた。DS-01 5.2）。本番の取り込みでは書かずに確かめ、変更を影響に入れる（承認者が見て署名する）。ロールのための別の申請・承認の流れや MCP のツールは作らない | ユーザー、2026-12-04（`design/open_items.md` OI-A11） |
| 13 | 本番環境の試験の作り方（2026-12-19） | **本番環境の試験は、本番環境の管理者権限「試験の作成（本番環境）」（`STUDY_CREATOR`。`study.create` だけ。DS-01 5.2）を持つ人が、UAT と同じ試験の作成の画面で作る。** 入れるのは試験 OID・名前・規制の区分・盲検化・保存年数と最初の DM・LEAD_DM（本番環境の利用者）で、UAT 用の施設は作らない。（続きは表の下） | ユーザー、2026-12-19（段階 18） |

**表の続き:**

- **No.6 公開の申請の前提条件**（決定の全文）: ① 申請する UAT 版が最新の UAT 版 ② その UAT 版の下書きに未レビューの AI 支援要素がない ③ その UAT 版で最後に終わったチェックの試行（`uat_trial`）が不一致 0 件 ④ spec の `study.protocol.version` のプロトコル原本が登録済み（検査済み・取り下げなし）⑤ 結果を記録していないパッケージがない ⑥ 試験が終了・アーカイブでない ⑦ 申請する UAT 版の中身が最新の公開版と違う（最初の公開は問わない。2026-12-13 に足した: 変更 0 件のパッケージを誤って送ったため）。
- **No.10 UAT 側の公開版の記録**（決定の続き）:
  - 記録するまで、その試験の次のパッケージは作れない。
  - 2026-12-03 の「UAT と本番はネットワークでつながないため人が記録する」を、2026-12-13 に変えた（「申請して送付」の後に結果を写す手間と、本番の承認の前に記録してしまう誤りをなくす）。
  - 受け渡しは本番から UAT への片方向で、症例のデータは入れない。
- **No.13 本番環境の試験の作り方（2026-12-19）**（決定の続き）:
  - 標準のロールが入るので、公開の前から本番の DM が施設の追加・担当者の招待をでき、最初の公開を本番の LEAD_DM が承認するとロールを spec に合わせる（7.3）。
  - UAT のアカウントから本番環境に試験を作る仕組みは作らない（UAT 用のアカウントで本番環境の試験を作れるのは適切でないため）。
  - 取り込みは、同じ OID の試験がなければ断って本番環境で作ってから申請し直すよう理由を返し、spec の規制の区分・盲検化が試験と違えば断る（6 章の 5）。
  - 作った後に区分・盲検化は変えられない。

---

## 2. 範囲と環境

| 機能 | UAT | 本番 |
|---|---|---|
| UAT 展開（下書き → UAT 版、UAT のフォームの移行） | ○（画面・MCP） | — |
| 公開の申請（パッケージの作成・送付） | ○（画面・MCP） | — |
| 本番の結果の記録（UAT 側の公開版） | ○（システムが本番の結果の知らせを記録。届かないときは画面） | — |
| 結果の知らせの送付（UAT へ） | — | ○（承認・却下・取り込めなかったときにシステム。送れなければ画面で送り直す） |
| 試験の作成（試験の枠・標準のロール・最初の DM と LEAD_DM） | ○（`STUDY_ADMIN`。UAT 用の施設も作る） | ○（`STUDY_CREATOR`。UAT 用の施設は作らない。決定 13） |
| パッケージの取り込み・検証・影響の集計・申請の作成 | — | ○（システム） |
| 承認（電子署名）・却下 | — | ○（画面だけ） |
| 既存フォームの移行 | ○（UAT 展開の中で即時） | ○（承認の後、フォームごとにシステムが実行） |
| 版の履歴・承認記録の閲覧 | ○ | ○ |

本番には下書き・UAT 版がありません（DS-03 2 章）。本番の版は、取り込んだパッケージを承認して作った公開版だけです。

開発環境は UAT と同じに扱います（UAT 展開・申請・結果の記録はできる）。取り込み・承認・却下・移行は**本番だけ**で行えます。開発環境は最新の UAT 版で入力するため、公開版への付け替えを行うと入力が止まったままになるからです（DB の関数が `edc_env()` で確かめる）。

---

## 3. 流れ

```text
UAT                                                    本番
 下書き r5 ──release_deploy_uat──▶ UAT 版 #3
   │（UAT のフォームを即時に #3 へ）
   │  試行（uat_trial）・レビュー・原本の登録
 release_build_package ──▶ release_packages（manifest）
   │  アプリが JCS で manifest.json を作り KMS で署名
   └─ .edcpkg を release-inbox へ ───────────────▶ release_import（署名・ハッシュの検証、影響の集計）
                                                     └▶ change_requests（publish, pending）
                                                    release_approve（承認者が再認証して電子署名）
                                                     ├▶ study_versions（published v1.1）
                                                     ├▶ release_approvals（署名）
                                                     └▶ release_migrations（フォームごと pending）
                                                    release_migrate_form × フォームの数（システム）
                                                     └▶ recheck があれば check_runs（publish_recheck）
 結果の受け取り箱 ◀──────────────────────────── 結果の知らせ（.edcres。本番の鍵で署名）
 release_package_receive_result（システムが記録）       ├ 承認・却下のコミットの後（release_result_sent で送付を記録）
   └▶ study_versions（UAT 側の published v1.1）         └ 署名を確かめたパッケージを取り込めなかったとき
 （届かないときだけ release_package_record_result で人が記録）
```

---

## 4. UAT 展開（`Release::DeployUat`、`release_deploy_uat`）

1. 権限 `release.request`、経路は画面又は MCP（MCP は `release_plan` を apply する中だけ。DS-08 の照合）。環境は UAT・開発。展開する下書きの改訂に未レビューの AI 支援要素があれば止める（決定 5。DB は `check_violation`、アプリは先に読める文の `INVALID_INPUT`、`release_plan(target: uat)` は前提条件 `ai_reviewed` を満たさず適用できない）。
2. 指定の下書きの改訂（省略時は最新）を読み、UAT 版の行を作る。spec 本体・ハッシュ・根拠文書・警告は下書きから写し、`change_reason` はリリースの説明（`note`、5〜1000 文字）。
3. 試験のアドバイザリロック `edc.lock.<試験>` を**排他**で取り（DS-10 6.2 と同じ。データの書き込みは共有で取る）、UAT のすべてのフォームを新しい UAT 版へ付け替える（8 章の手順をその場で全フォームに行う）。
4. フォームがある OID ごとに `release_migrations` を `done` で作り（件数・フリーズ・ロック中のフォーム）、監査証跡 `release.migrate_form` を残す。最後に監査証跡 `release.deploy_uat`（下書きの改訂、UAT 版の番号、付け替えたフォーム数と OID）。
5. 変更に `recheck` があれば、アプリが直後に `publish_recheck` の全例バッチを依頼する（DS-06 7 章）。実装（2026-12-08）: `Release::DeployUat` が**前の UAT 版から**下書きへの差分を見て、`recheck` か `constraint`（8 章の表）が 1 つでもあれば、コミットの後に `Checks::RequestJob` を積む（ほかのバッチが実行中なら 5 分ごとに依頼し直す）。最初の UAT 展開（症例がない）では依頼しない。2026-12-11: `recheck` の変更があるフォーム（OID）で自動計算の項目があるものは、コミットの後に `Release::RecomputeJob`（`deploy`）が自動計算をやり直す（8.3 と同じ処理。フリーズ・ロック中は飛ばす）。本番の公開の後の依頼は 8.3
6. spec に `roles` があれば、展開の書き込みの最後に UAT のロールを写す（7.3）。

公開版がある試験では、UAT 展開でも差分の分類（DS-03 6.2）を `p_changes` で受け取り（分類 `migration` は必須）、フォームごとの分類を移行の記録に残す。公開前は分類を省略でき、**不可**の変更も展開できる（DS-03 6.2）。実装（2026-12-11）: アプリは公開前も**前の UAT 版との**分類を渡し（不可も渡す。DB は公開前の不可を拒まない）、フリーズ・ロック中の `recheck` のフォームを移行の記録に残す（解除の後の自動のやり直しの対象を決めるため。8.3）。変更の一覧の形は 5.2 の `changes` と同じ（不正なら `RELEASE_CHANGES_INVALID`）。

---

## 5. 公開の申請（`Release::BuildPackage`、`release_build_package`）

### 5.1 前提条件（決定 6、`release_preconditions`）

| 名前（`name`） | 内容 |
|---|---|
| `latest_uat` | 申請する UAT 版が最新の UAT 版 |
| `ai_reviewed` | UAT 版のもとの下書きに、未レビューの AI 支援要素（DS-03 8 章）がない |
| `uat_trial` | その UAT 版で最後に終わった試行（`check_runs.kind = 'uat_trial'`、`done`）があり、不一致 0 件。評価が 0 件（テスト症例がないときなど）でも満たすが、画面に注意の印と文を、MCP の計画に警告を出す。申請は止めない（2026-12-23 の決定） |
| `protocol_document` | spec の `study.protocol.version` のプロトコル原本（`doc_kind = 'protocol'`、検査済み `clean`、取り下げなし）がある。spec に `study.protocol.sha256` があれば、その原本のどれかが同じ SHA-256（`protocol_get` で渡した原本。DS-03 決定 16。2026-12-14）。（続きは表の下） |
| `no_pending_package` | 結果を記録していないパッケージがない（決定 10） |
| `has_changes` | 申請する UAT 版の spec（`json_sha256`）が最新の公開版と違う。公開版がなければ満たす（決定 6 の ⑦。2026-12-13） |
| `study_open` | 試験が `closed`・`archived` でない |

**表の続き:**

- **`protocol_document`**（内容の続き）: `detail` は `{protocol_version, registered, sha256}` で、版はあるが SHA-256 が違えば画面と MCP にそう出す。

`release_plan(target: production)` はこの表をそのまま `preconditions` に返す。1 つでも `ok = false` なら、パッケージは作れない（`RELEASE_PRECONDITION`）。

### 5.2 manifest

DB が作る内容に、アプリが計算した変更の分類（`changes`、DS-03 6.2）を合わせる。

| キー | 内容 |
|---|---|
| `format` | `edcpkg/1` |
| `package` | パッケージ ID（`pkg_` ＋ ULID。アプリが付ける） |
| `study` | `{oid}` |
| `version` | `{expected_label, base_label, uat_seq, draft_seq, protocol_version}`。`base_label` は UAT 側の最新の公開版（なければ null）、`expected_label` は 10 章の規則で決めた番号 |
| `files` | `spec.yaml`・`spec.json` の SHA-256（UAT 版の `yaml_sha256`・`json_sha256`。spec.json は正規化した JCS のバイト列） |
| `requested_by`、`requested_at` | 申請者のログイン ID、日時（UTC、`YYYY-MM-DDThh:mm:ssZ`） |
| `authors` | 前の公開版のもとの下書きより後の、この UAT 版の下書きまでの改訂を作った人のログイン ID（重複なし・昇順。決定 2） |
| `note` | リリースの説明（5〜1000 文字。本番の公開版の変更理由になる） |
| `uat_trial` | `{check_run_id, finished_at, evaluated, mismatches}`（最後に終わった試行） |
| `reviews` | `{count, reviewers}`（作成者の範囲と同じ改訂で承認したレビューの件数と、レビューした人のログイン ID） |
| `protocol_document` | `{version, documents: [{file_name, content_type, sha256, document_date}]}`。その版の使用可の本文の原本（2026-12-14 に `document_date` を足した。本番で登録するときに使う） |
| `changes` | `[{key, op, migration, summary}]`。`key` は DS-03 5 章の要素のキー（`form:DM`、`item:VS.SYSBP` など）、`op` は `add`・`change`・`remove`、`migration` は DS-03 6.2 の分類（公開版がある試験では必須）、`summary` は 1〜1000 文字。ほかのキーは持たない |
| `recheck` | `changes` に `recheck` が 1 つでもあるか |

アプリは manifest を JCS で `manifest.json` にし、UAT アカウントの KMS 非対称鍵で署名して `signature.bin` を作る。spec.yaml・spec.json と、`protocol_document.documents` の原本のファイル（`protocol/<SHA-256>`。2 つまで・1 つ 100 MB まで。送る時に使用可の原本に同じ SHA-256 がなければ送らない。2026-12-14、DS-03 決定 16）と合わせて `.edcpkg`（zip）にし、本番の `release-inbox` に置いてから `release_package_sent` で送付を記録する（manifest のバイト列の SHA-256・鍵 ID・保存キー。1 回だけ）。

### 5.3 一度に 1 件

結果を記録していないパッケージがあれば、次のパッケージは作れない（部分一意索引）。本番で却下された・届かなかったときは、9 章で「却下」を記録してから作り直す。

---

## 6. 本番の取り込み（`Release::ImportPackage`、`release_import`）

ワーカー（経路 `system`）が `release-inbox` を見て、次の順に確かめる。どれかに失敗したパッケージは取り込まず、理由をログと運用通知に出す（申請は作らない）。実装（2026-12-11）: 受け取り箱の `incoming/<試験 OID>/<パッケージ ID>.edcpkg` を `processed/` へ移してから（2 つのワーカーが同じものを取り込まない）確かめ、失敗したものは `failed/` へ移して理由（`.error.txt`）を置き、ログと全体の管理者（`user.admin`）へのメールに出す。取り込み済み（`RELEASE_DUPLICATE`）は `processed/` に置いたまま何もしない。取り込めたら、試験の `release.approve` を持つ人に「承認待ちの公開の申請」をメールで知らせる（2026-12-11 の決定）。署名と置き場所（試験のフォルダ）を確かめたパッケージを取り込めなかったときは、UAT に「取り込めなかった」結果の知らせ（9.1。`source = import_failed`、却下、理由をコメントに）も送る（2026-12-13）。同じパッケージの 2 度目（`RELEASE_DUPLICATE`）と、署名・置き場所を確かめられないものは送らない（正しい場所から取り込んだ同じパッケージを、UAT が却下と記録しないため）。

1. **署名**（アプリ）: 本番の設定に固定した公開鍵で `signature.bin` を検証する（DB では検証できないため、検証した鍵 ID を `release_import` に渡して記録する）。
2. **manifest の形**: JSON であり、5.2 のキーがそろっている（`format = edcpkg/1`、パッケージ ID・番号・ハッシュの形、`note` 5〜1000 文字など）。不正なキーを一覧する（`RELEASE_MANIFEST_INVALID`）。
3. **同じパッケージ**: 同じパッケージ ID は 1 回だけ取り込む。却下したパッケージも取り込み直さない（`RELEASE_DUPLICATE`）。
4. **ハッシュ**: 受け取った spec.yaml・spec.json のバイト列の SHA-256 が manifest の `files` と一致する（`RELEASE_HASH_MISMATCH`）。manifest の SHA-256 は DB が受け取ったテキストから計算して記録する。spec.json に `spec_version` があり、spec.yaml が 2 MB 以下で、`study.protocol.version` が manifest の `protocol_version` と同じ（`RELEASE_MANIFEST_INVALID`）。
5. **試験**: manifest と spec の `study.oid` が試験の OID と同じ（`RELEASE_STUDY_MISMATCH`）。本番環境に同じ OID の試験がなければ取り込まない（アプリ。`release.import.no_study`。本番環境で試験を作って（決定 13）から UAT で申請し直すよう、理由を UAT にも返す）。spec の規制の区分・盲検化が試験と違えば取り込まない（アプリ。`release_import` の後の同じトランザクションで確かめて取り消す。`release.import.attribute_mismatch`。UAT の spec の取り込みと同じ確かめ（DS-03 7.1）。2026-12-19）。
6. **承認待ち・移行中**: 承認待ちの公開申請がない（`RELEASE_PENDING`）。前の公開の移行が終わっている（`RELEASE_MIGRATION_PENDING`）。
7. **基準**: manifest の `base_label` が本番の最新の公開版の番号と同じ（なければ両方 null）。`expected_label` が本番で 10 章の規則で決めた番号と同じ（`RELEASE_BASE_MISMATCH`）。UAT 側の記録漏れ・取り違えをここで止める。
8. **変更の一覧と移行の可否**: `changes` の形（5.2。公開版がある試験では分類が必須）と、`recheck` が `changes` と合うこと（`RELEASE_CHANGES_INVALID`）。公開版がある試験で `migration = not_allowed` の変更がない（`RELEASE_NOT_MIGRATABLE`）。
9. **影響の集計**（`release_impact`）: 変更があるフォーム（OID）ごとに、分類（強い方）、既存のフォーム数・症例数・フリーズ中・ロック中の数と、試験全体のフォーム数・症例数。変更の要素からフォームへの対応は、`form:F` → F、`item:F.I` → F、`check:C` → チェックの `target` のフォーム、`event:E` → E で使うフォーム、`codelist:CL` → CL を使う項目のフォーム（新旧両方の spec で引く。`study`・`randomization`・`role` はフォームに対応させない）。ロールの変更は書かずに確かめ（エラーなら取り込まない）、影響の `access` に入れる（7.3）。
（2026-12-14）展開の前に、zip の中は決まった 4 つと `protocol/<64 桁の 16 進>` だけで、原本は名前と中身の SHA-256 が合い・2 つまで・1 つ 100 MB までであることを確かめる（`Release::Package.parse`）。

10. `change_requests`（`kind = publish`、`payload` = manifest、`payload_sha256` = manifest の SHA-256、`summary` = 番号・基準・申請者・影響の合計、`change_reason` = `note`）と `release_imports` を作り、監査証跡 `release.import`。申請者（`requested_by`）はシステム利用者になるため、職務分離は manifest のログイン ID で照合する（7.1）。

11. **プロトコル原本の登録**（アプリ。`ProtocolDocuments::Receive`、`release_import` と同じトランザクション。2026-12-14）: manifest の `protocol_document.documents`（署名で守られる）とパッケージの原本が合う（足りない・余分・形式・ファイル名・日付・版の形・同じ形式の重複を拒む。合わなければ取り込まない）。同じ版・形式の使用中の原本が同じ SHA-256 なら何もせず、違えば取り下げて（理由にパッケージ ID）から、システムを登録者として登録し、監査証跡 `protocol_document.receive` に残す。登録は検査待ちで、本番は GuardDuty の結果で使用可になる（開発・テストは取り込みのコミットの後に検査済み）。本番の画面と MCP の `protocol_get` はこの原本を出す（DS-03 9 章）。

公開の申請（`kind = publish`）は `release_import` だけが作れる（アプリが `change_requests` に直接入れることは DB で拒否する）。

---

## 7. 承認と却下

### 7.1 承認（`Release::Approve`、`release_approve`）

1. 画面・人だけ。試験全体の `release.approve`。申請が承認待ち。
2. **職務分離**（決定 2）: 承認者のログイン ID が manifest の `requested_by`・`authors` のどれとも違う（大文字・小文字を区別しない。`SOD_VIOLATION`）。
3. 基準の再確認: 取り込み時の基準の公開版が、今も最新の公開版である。
4. 再認証の記録（DS-10 4.5）を 1 回消費する（`REAUTH_REQUIRED`）。
5. 試験のアドバイザリロックを排他で取り、同じトランザクションで:
   - `release_approvals` に署名を残す（意味 `approval`（DS-10 の `edc_sig_meaning_text`: 承認）、署名者の ID・ログイン ID・氏名、日時、内容のハッシュ、再認証の ID と種類、コメント）。内容のハッシュは `{package, manifest_sha256, version_label, impact}` の SHA-256（承認者が見た内容）。
   - 申請を `approved` にする（決定者・日時・コメント）。公開の申請を直接 `approved`・`rejected` に更新することは DB で拒否する（決定は `release_approve`・`release_reject` だけ）。
   - 取り込みの記録に公開版の ID を入れる（1 回だけ）。
   - 公開版の行を作る（`version_label` は取り込み時に決めた番号、`based_on_id` なし、spec はパッケージの内容）。
   - 既存のフォームがある OID ごとに `release_migrations` を `pending` で作る。
   - 監査証跡 `release.approve`（署名・番号・影響の合計）。
   - 最後に、ロールを写す（7.3）。承認者の権限を使う書き込みの後に行う（ロールの権限の変更や使用終了で、承認者の付与がその場で変わることがあるため）。
6. 承認画面には、manifest の内容（変更の一覧と分類、UAT の試行・レビューの要約、申請者・作成者）と影響の集計、承認すると直ちに全施設で付け替えが始まり、その間は該当フォームを入力できないことを示す。ロールの変更（影響の `access`）も示す。
7. コミットの後に、UAT へ結果の知らせ（9.1）を送る（`Release::SendResult`）。送れなくても承認はそのまま（申請の画面の「UAT への結果の知らせ」に「まだ送れていません」と「結果の知らせを送り直す」を出す）。

### 7.2 却下（`release_reject`）

画面・人、`release.approve`、コメント 5 文字以上。申請を `rejected` にし、監査証跡 `release.reject`。取り込んだ記録（`release_imports`）は残る（公開版は作らない）。却下には職務分離をかけない（作成者が自分の申請を止めることは妨げない）。コミットの後に、UAT へ却下の結果の知らせ（9.1。コメントを入れる）を送る（7.1 の 7 と同じ）。

---

### 7.3 ロール（`edc_release_sync_access`。決定 12）

UAT 展開（4 章）と本番の承認（7.1）の最後に、spec の `roles` を EDC に写す。本番の取り込み（6 章）では書かずに同じ検査をし、変更の一覧を影響の `access` に入れる（承認者が見て署名する内容に入る）。

| spec | EDC での扱い |
|---|---|
| `roles` がある | 試験のロールを spec に合わせる。ないロールは作り（`role.create`）、違うロールは直し（`role.update`。変わった項目の前後だけを記録）、`retired` のロールは無効にする（`role.deactivate`）。`retired` を外せば有効に戻す（`role.update`）。権限は並びを問わず集合で比べる |
| どちらもない | 何もしない（試験の作成時に入れた標準のロールのまま。DS-01 5.2） |

- **エラー:** spec の `roles` の形が違う・ロールの重複・EDC にあって spec にないロールがある（ロールは消さず `retired` にする）（`RELEASE_ACCESS_INVALID`）。全施設の有効な付与があるロールを `site_scoped: true` にする（`RELEASE_ACCESS_CONFLICT`。先に取り消すか施設を指定し直す）。展開・取り込み・承認のどこでエラーになっても、何も書かない。
- 権限が DS-01 5.1 の一覧にあるか・範囲・職務分離は、spec の検査（spec_lint と同じ規則。DS-03 7.1）で済ませる。DB は形と DB の整合（盲検の区分の制約、施設単位と付与）だけを確かめる。
- 影響の `access`: `roles`（`code`、`op`（create・update・deactivate・reactivate）、`changed`（変わった項目）、`grants`（そのロールの有効な付与の数））。
- **教育訓練は写さない（2026-12-19 の決定）。** 教育訓練は EDC の外（組織の手順と教育記録）で、ロールを付与する人が付与の前に確かめる（DS-01 5.2）。spec に `trainings` は書けない（スキーマが断る）。
- 監査証跡の操作者は、UAT 展開では展開した人、本番では承認者。理由は「UAT#n の展開」「vX.Y の公開の承認」。
- `edc_release_sync_access` はアプリに与えない（UAT 展開・取り込み・承認の関数の中からだけ呼ぶ）。

---

## 8. 既存フォームの移行（`release_migrate_form`）

### 8.1 付け替え

フォーム（OID）1 つを 1 トランザクションで行う（基本設計書 7.2）。

1. その OID の、移行先の版でないフォームの `study_version_id` を移行先の版にする。**値・入力状態・入力者・更新日時は変えない。** `lock_version` は 1 上げる（開いていた画面の保存は古いとして読み直しになる）。
2. フリーズ・ロック中のフォームも付け替える（決定 3）。その ID を `held_form_ids` に残す。署名は無効にしない（署名の内容に版は含まない。DS-10 4.3）。
3. `release_migrations` を `done` にし（件数・終了日時）、監査証跡 `release.migrate_form`（OID、分類、件数、フリーズ・ロック中の件数）を 1 件残す。

版の付け替えは、`form_instances` の BEFORE トリガで「この関数（所有者の権限）から、版と `lock_version` だけを変える更新」に限る。

### 8.2 移行中の入力の停止

DS-10 の `edc_lock_guard` に、**値の書き込み（`data`。入力完了の変更を含む）の対象フォームが今の版（決定 9）でなければ拒否する**判定を加える（`RELEASE_MIGRATING`）。承認の後、まだ付け替えていないフォームだけが止まり、付け替えたフォームと新しく作るフォーム（最新の版で作る）は入力できる。クエリの操作は止めない。

承認は試験のアドバイザリロックを排他で取るため、承認の前に始まった書き込みは承認の前に終わり、承認の後の書き込みは新しい版を見て判定する。

### 8.3 付け替えの後

すべての OID が `done` になったら、ワーカーは次を行う。

| 分類 | 処理 |
|---|---|
| `relabel`・`add`・`retire` | なし（表示・新規入力が変わるだけ） |
| `constraint` | `publish_recheck` の全例バッチ（合わない値はクエリ。DS-06） |
| `recheck` | 自動計算をやり直して値を更新し（入力者は system）、`publish_recheck` の全例バッチ。**フリーズ・ロック中のフォーム（`held_form_ids`）は自動計算をやり直さず**、リリースの画面に「自動計算をやり直していないフォーム」として一覧する（決定 3）。フリーズの解除・ロックの解除の承認のコミットの後、**システムが自動でやり直す**（2026-12-11。`Release::RecomputeJob` の `unlock`） |

付け替え（8.1）は版と `lock_version` だけを変えるため、自動計算のやり直しはアプリ（`Release::Recompute`）が付け替えの後に行う（2026-12-11 の実装）:

- フォームごとに 1 トランザクションで、経路 `system`・入力者 system・理由（「公開版 v1.1 への移行による自動計算のやり直し」など）を付けて、**自動計算の項目（`derivation`）の値だけ**を `source = derived` で書く。DB は経路 `system` に、`derivation` のある項目の `source = derived` の値（保存済みの値も `derived`・`test_data`）だけを許す（DS-05 の `edc_entry_context` に `p_system_derived` を足した。05_subjects.sql）。
- 計算の結果と保存済みの値が同じものは書かない（何度流しても同じ）。保存済みの値が入力（`source = entry`）のものは書き換えない（人の入力をシステムが変えない）。行のない値は作らない。非表示の項目は飛ばす。書いたらそのフォームのエディットチェックを同じトランザクションで評価する（画面の保存と同じ）。
- フリーズ・ロック中のフォームは飛ばす（DB の `edc_lock_guard` も拒否する）。解除の後のやり直しの対象は、移行の記録（`release_migrations`）の `recheck` の OID の `held_form_ids` のうち、今はフリーズ・ロックされていないもの。
- 終わったら、承認者に「公開版の切り替えが終わりました」をメールで知らせる（フォームの種類の数と、自動計算をやり直していないフォームの数。2026-12-11 の決定）。

**止まった移行の拾い直し（2026-12-22。`design/open_items.md` OI-B22）:** 展開・再起動でワーカーが止まったら、数分ごとの `edc:jobs:resume`（`StalledWork`）が続ける。

- `pending` の残る版は `Release::Migrate.run` で続ける。
- 付け替えは済んだが後の処理の前に止まった版は、`Release::Migrate.finish` で後の処理だけを行う。見分け方: 今の公開版で、`recheck`・`constraint` の変更があり、最後の付け替えから 10 分たっても `publish_recheck` の `check_runs` がなく、動いている全例バッチもない。このため、後の処理は自動計算のやり直しの次に、依頼の記録（`check_runs`）をその場で残す。
- 自動計算は何度流しても同じ値になる。承認者へのメールは、2 通になるか、（記録の後・送る前に止まると）届かないことがある。
- 動いているワーカーとは `Db::WorkerLock`（セッション単位のアドバイザリロック）で重ならない。
- フリーズ・ロックの解除の後のやり直し（`Release::RecomputeJob` の `unlock`）は、毎晩の `edc:jobs:recompute_nightly` が、過去 7 日に解除のあった試験でもう一度流す。値が同じなら何も書かない。
- 拾わないもの: UAT 展開の後のやり直し（`deploy`）。UAT で展開し直す。

UAT 展開（4 章）では、付け替えは展開のトランザクションの中で全 OID に行い、自動計算のやり直しはコミットの後のジョブ（`Release::RecomputeJob` の `deploy`）が前の UAT 版から `recheck` の変更があったフォームに行う。

---

## 9. UAT 側の結果の記録（本番の結果の知らせ `release_package_receive_result`、届かないとき `release_package_record_result`）

本番の承認・却下の結果は、本番が署名した結果の知らせで UAT に戻し、UAT のシステムが記録する（決定 10。2026-12-13）。UAT の人は「申請して送付」の後に結果を写さない。

### 9.1 結果の知らせ（本番。`Release::SendResult`・`Release::ResultNotice`、`release_result_sent`）

- **作る時**: 承認（7.1）・却下（7.2）のコミットの後と、署名と置き場所を確かめたパッケージを取り込めなかったとき（6 章）。
- **中身**（`.edcres`、JSON）: `{"format": "edcres/1", "body": 本文の JCS の文字列, "signature": 本文の署名の Base64, "key_id": 署名した鍵の ID}`。本文は `format`・`package`（パッケージ ID）・`study.oid`・`result`（`published` / `rejected`）・`label`（公開版の番号。`published` だけ）・`comment`（却下の理由。`rejected` は 5〜1000 文字）・`decided_at`（UTC）・`decided_by`（本番で決めた人のログイン ID。取り込めなかったときはなし）・`source`（`approve` / `reject` / `import_failed`）。64 KB まで。症例のデータは入れない。
- **署名**: 本番の鍵（ECDSA P-256・SHA-256。AWS では本番アカウントの KMS）。パッケージの署名（UAT の鍵）とは別の鍵で、UAT は本番の公開鍵だけで確かめる（`Release::Signer` の `production`）。
- **置き場所**: UAT の結果の受け取り箱（`incoming/<試験 OID>/<パッケージ ID>.edcres`。手元は `storage/release_results`、AWS では UAT アカウントの S3 で本番のロールに書き込みだけを許す）。同じ名前があれば置き直さない。
- **送付の記録**（承認・却下のとき）: 置いた後に `release_result_sent(試験, 申請, 本文の SHA-256, 鍵 ID, 保存キー)` が `release_imports` に 1 回だけ記録し、監査証跡 `release.result_send`。本番・画面 / システム・`release.approve`、決まった申請だけ（`RELEASE_RESULT_SENT`: 送付済み）。置けなければ記録せず、申請の画面の「結果の知らせを送り直す」で送り直す。置いた後に記録の前で止まったときは、置いてあるものを確かめてその値を記録する。取り込めなかったときの知らせは、申請がないため DB には記録しない（ログと全体の管理者へのメールは 6 章のとおり）。

### 9.2 受け取り（UAT。`Release::ReceiveResults`、`release_package_receive_result`）

経路 `system` が結果の受け取り箱の知らせを古い順に `processed/` へ移してから、次を確かめる。動かすのは置かれたときと数分ごと（AWS の構成で）、手元では `bin/rails edc:jobs:release_results` と、リリースの画面を開いたとき（その試験の分だけ）。結果を待つ間は、開いている画面が 15 秒ごとに読み直す（読み直すたびにサーバが記録し、届けば表示が変わる。押すボタンは置かない。隠れているタブでは読み直さない。2026-12-13 の決定）。

1. 形（9.1 の中身。キー・値の形・`source` と `result` の組み合わせ・却下の理由・決めた人）。
2. 本文の署名を、UAT の設定に固定した本番の公開鍵で確かめる（記録に鍵 ID と本文の SHA-256 を残す）。
3. 置き場所の試験 OID・パッケージ ID が本文と同じで、その試験と UAT のパッケージがある。
4. `release_package_receive_result(試験, パッケージ ID, 結果, 番号, コメント, 本文の SHA-256, 鍵 ID, 決めた人, 決めた日時)`（本番以外・システムだけ）が、手での記録と同じ確かめ（送付済み・番号・基準。下の表）をして記録する（`result_source = receipt`、監査証跡 `release.package_result` に `source`・`receipt_sha256`・`key_id`・`decided_by`・`decided_at`）。
5. パッケージを送った人に「本番の結果」をメールで知らせる（結果・本番で決めた人・コメント・リリースの画面へのリンク）。

すでに記録済み（届かないときに画面で記録した）なら、同じ結果は何もせずに `processed/` に置き、違う結果は使えなかったものとする。使えなかったもの（形・署名・置き場所・パッケージがない・番号の違い・記録済みと違う）は `failed/` へ移して理由（`.error.txt`）を置き、ログと全体の管理者（`user.admin`）へのメールに出す。本番では受け取らない。

### 9.3 記録の中身と、届かないときの手での記録（`release_package_record_result`）

| 結果 | 処理 |
|---|---|
| `published` | 送付を記録済みであること（`RELEASE_NOT_SENT`）、番号が manifest の `expected_label` と同じこと（`RELEASE_LABEL_MISMATCH`）、パッケージの作成後に UAT 側の公開版が変わっていないこと（`RELEASE_BASE_MISMATCH`）を確かめ、UAT 側の公開版の行を作る（`based_on_id` = パッケージの UAT 版、変更理由 = manifest の `note`）。（続きは表の下） |
| `rejected` | 公開版は作らない。コメント（5 文字以上）が要る。次のパッケージを作れるようになる（届かなかったときもこれで記録する） |

**表の続き:**

- **`published`**（処理の続き）:
  - 以後の下書きの差分の基準（DS-03 3.1 の `published_base_id`）と、次の作成者の範囲の起点になる。
  - UAT のフォームは最新の UAT 版のまま（決定 9）。

記録は 1 回だけ（`RELEASE_RESULT_RECORDED`）。記録の方法（`result_source`: `receipt` / `manual`）をパッケージに残し、リリースの画面の「結果を記録したパッケージ」に「本番の知らせ（本番で決めた人）」か「手で記録（記録した人）」と出す。

手での記録（権限 `release.request`、画面・人）は、リリースの画面の「本番から結果が届かないとき（手で記録する）」を開いて行う。誤った記録は取り消せないため、画面は本番の承認記録（パッケージ ID）と照合してから記録させる。あわせて、本番の申請の画面で結果を確かめたことの印（公開: 「このパッケージ ID の申請が承認されたこと（承認記録と公開版の番号）を確かめました」、却下: 「却下されたこと、又は本番に届かなかったことを確かめました」）を付けるまで「結果を記録する」を押せない（サーバも `confirmed` がなければ断る）。本番で決まる前に記録しないことは、注意の帯で示す（2026-12-13 の決定。18 章）。送付したパッケージの欄は、ふだんは「本番の結果を待っています（この画面は 15 秒ごとに確かめます）」だけを出す。

---

## 10. 版の番号（決定 4、`edc_release_next_label`）

| 前の公開版 | `study.protocol.version` | 次の番号 |
|---|---|---|
| なし | — | `v1.0` |
| `vM.N` | 前の公開版と違う | `v(M+1).0` |
| `vM.N` | 同じ | `vM.(N+1)` |

UAT はパッケージを作るときに UAT 側の公開版から `expected_label` を決め、本番は取り込むときに本番の公開版から同じ規則で決めて一致を確かめる（6 章の 4）。主・副とも 999 まで（`study_versions` の検査制約）。

---

## 11. 版の履歴と承認記録（URS-REL-006）

ビュー `release_version_history`（security_invoker）: 公開版ごとに、番号、日時、変更理由、パッケージ ID、manifest の SHA-256、申請者・作成者（manifest）、承認者の氏名・署名日時・内容のハッシュ、承認のコメント、影響の合計、移行の状態（終わった OID の数 / 全体）。UAT では UAT 版も並べる（もとの下書きの改訂、展開した人）。DS-12 がこのビューから CSV・PDF を出す（DS-12 12 章）。

---

## 12. MCP との対応

| ツール | 本書の処理 |
|---|---|
| `release_status` | 下書き（DS-03）、最新の UAT 版と最後の試行、最新の公開版と承認者・日時（UAT は 9 章の記録。本番の結果の知らせで記録したものは本番で決めた人を `signed_by`・`approver` に出す）、パッケージ・申請の一覧 |
| `release_plan(target: uat)` | 展開する改訂、`from_version` / `to_version`（UAT 版の番号）、変更の一覧（DS-03 6.1） |
| `release_plan(target: production)` | 5.1 の前提条件、`to_version` = `expected_label`、変更の一覧と分類 |
| `release_apply(target: uat)` | `release_deploy_uat` |
| `release_apply(target: production)` | `release_build_package`。パッケージを作り送るまで。公開は本番の画面で承認者が署名したときに行われる |

本番では MCP の `release_plan`・`release_apply` を公開しない（tools.yaml の `envs.production: none`。`release_status` は読み取りとして公開する）。承認・却下・手での結果の記録は画面だけ（本番の結果の知らせの記録はシステム）。実装（2026-12-11）: `release_plan(target: production)` の plan の `effect` は DB の `mcp_plan_tools` のとおり `direct`（UAT では apply がそのまま申請を作り送る）、`release_apply` の応答の `effect` は `request`（公開は本番の承認者の署名で行われる）、`ref` はパッケージ ID。

---

## 13. 記録（監査証跡）

| 操作（`action`） | 環境 | 内容 |
|---|---|---|
| `release.deploy_uat` | UAT | 下書きの改訂、UAT 版の番号、付け替えたフォーム数 |
| `release.package_build` / `release.package_send` | UAT | パッケージ ID、UAT 版、`expected_label`、作成者 / manifest の SHA-256、鍵 ID |
| `release.package_result` | UAT | 結果、番号、コメント、記録の方法（`source`: `receipt` / `manual`）。本番の結果の知らせなら本文の SHA-256・鍵 ID・本番で決めた人・決めた日時 |
| `release.result_send` | 本番 | 申請 ID、パッケージ ID、結果、本文の SHA-256、鍵 ID、置き場所 |
| `release.import` | 本番 | パッケージ ID、番号、基準、manifest の SHA-256、影響の合計 |
| `protocol_document.receive`（置き換えは `protocol_document.withdraw`） | 本番 | 取り込みで登録したプロトコル原本（パッケージ ID・版・ファイル名・形式・大きさ・SHA-256・日付）。6 章の 11（2026-12-14） |
| `release.approve` / `release.reject` | 本番 | 申請 ID、番号、署名の ID・内容のハッシュ・再認証の種類 / コメント |
| `release.migrate_form` | 両方 | OID、移行先の版、分類、件数、フリーズ・ロック中の件数（本番はその ID も）。UAT は展開の中で OID ごとに残す |
| `role.create` / `role.update` / `role.deactivate` | 両方 | spec から写したロール（変わった項目の前後。7.3）。UAT は展開した人、本番は承認者の操作 |

すべて DS-01 の `audit_append` で、記録の行と同じトランザクションに残す。

---

## 14. 表

`11_release.sql` で追加・変更します。

| 表・関数 | 内容 | RLS | 変更 |
|---|---|---|---|
| `release_packages` | UAT で作ったパッケージ（manifest、送付、結果。結果の記録の方法 `result_source` と、本番の結果の知らせの本文の SHA-256・鍵 ID・本番で決めた人・決めた日時）。結果のないものは試験に 1 件まで | 試験 | 関数だけ。送付・結果の列は 1 回だけ、ほかは不変 |
| `release_imports` | 本番で取り込んだパッケージ（manifest の原文と SHA-256、spec、鍵 ID、影響、申請。UAT への結果の知らせの本文の SHA-256・鍵 ID・置き場所・送った人・日時・要求 ID） | 試験 | 関数だけ。公開版の ID と結果の知らせの送付をそれぞれ 1 回だけ |
| `release_approvals` | 公開の承認の電子署名 | 試験 | 追記のみ |
| `release_migrations` | 版・フォーム（OID）ごとの移行 | 試験 | 関数だけ。`pending` → `done` を 1 回だけ |
| `release_version_history`（ビュー） | 11 章 | 試験（security_invoker） | — |
| `study_versions`（トリガ追加） | `uat`・`published` の行は本書の関数だけが作る。本番に下書き・UAT 版を作らない | — | — |
| `change_requests`（トリガ追加） | 公開の申請（`kind = publish`）は `release_import` だけが作り、承認・却下は `release_approve`・`release_reject` だけが行う | — | — |
| `form_instances`（トリガ置き換え） | 版の付け替え（8.1） | — | — |
| `edc_lock_guard`（置き換え） | 移行中の入力の停止（8.2） | — | — |
| `edc_study_spec`・`edc_study_review`・`edc_study_version_id`（置き換え） | 本番は公開版、それ以外は UAT 版（決定 9）。同じ種類の中では改訂番号（`seq`）の大きい方 | — | — |

関数:

| 関数 | 環境・経路 | 権限 | 内容 |
|---|---|---|---|
| `release_preconditions(試験, UAT 版)` | — | — | 5.1 の前提条件（`name`・`ok`・`detail`） |
| `release_deploy_uat(試験, 下書き, 説明, 変更)` | 本番以外・画面 / MCP | `release.request` | 4 章。UAT 版の ID を返す |
| `release_build_package(試験, パッケージ ID, UAT 版, 説明, 変更)` | 本番以外・画面 / MCP | `release.request` | 5 章。manifest を返す |
| `release_package_sent(試験, パッケージ ID, SHA-256, 鍵 ID, 保存キー)` | 本番以外・画面 / MCP / システム | `release.request`（システムは問わない） | 5.2 の送付の記録 |
| `release_package_record_result(試験, パッケージ ID, 結果, 番号, コメント)` | 本番以外・画面 | `release.request` | 9.3 の手での記録（`result_source = manual`）。UAT 側の公開版の ID を返す |
| `release_package_receive_result(試験, パッケージ ID, 結果, 番号, コメント, 本文の SHA-256, 鍵 ID, 決めた人, 決めた日時)` | 本番以外・システム | — | 9.2 の本番の結果の知らせの記録（`result_source = receipt`）。UAT 側の公開版の ID を返す |
| `release_result_sent(試験, 申請, 本文の SHA-256, 鍵 ID, 保存キー)` | 本番・画面 / システム | `release.approve`（システムは問わない） | 9.1 の送付の記録（決まった申請だけ、1 回だけ） |
| `release_import(試験, manifest, spec.yaml, spec.json, 鍵 ID, 保存キー)` | 本番・システム | — | 6 章。申請の ID を返す |
| `release_approve(試験, 申請, 再認証, コメント)` | 本番・画面 | `release.approve` | 7.1。公開版の ID を返す |
| `release_reject(試験, 申請, コメント)` | 本番・画面 | `release.approve` | 7.2 |
| `release_migrate_form(試験, 版, OID)` | 本番・システム | — | 8.1。付け替えた数を返す |
| `edc_release_next_label`・`edc_release_change_forms`・`edc_release_form_classes` | — | — | 10 章の番号、変更の要素とフォームの対応、フォームごとの分類（画面・MCP の表示用） |

- アプリには表の SELECT と、上の関数の実行だけを与える。部品（文脈と環境の確認、付け替え、manifest・変更の一覧の検査、`release_impact`）は与えない。MCP からは `release_plan` を apply する中だけで使える（DS-08 の照合）。
- 試験に属する記録だが症例には属さないため、テスト症例の削除（DS-05 11 章）の対象ではない。

---

## 15. エラー

| コード（SQLSTATE） | 意味 | 画面の扱い |
|---|---|---|
| `RELEASE_PRECONDITION`（55000） | 公開の申請の前提条件（5.1。公開版と同じ中身の `has_changes` を含む）を満たさない | 満たさない条件を一覧する |
| `RELEASE_PENDING`（55000） | 本番に承認待ちの公開申請がある（UAT の結果のないパッケージは `RELEASE_PRECONDITION` の `no_pending_package`） | 取り込まない。その申請を表示 |
| `RELEASE_MIGRATION_PENDING`（55000） | 前の公開の移行が終わっていない | 移行の状況を表示 |
| `RELEASE_MANIFEST_INVALID`（23514） | manifest が JSON でない・キーが足りない・形が違う、spec.json に `spec_version` がない、プロトコルの版が manifest と違う | 取り込まない（運用通知。不正なキーを示す） |
| `RELEASE_DUPLICATE`（55000） | 同じパッケージ ID を取り込み済み | 取り込まない |
| `RELEASE_HASH_MISMATCH`（23514） | 受け取ったファイルが manifest と違う | 取り込まない（運用通知） |
| `RELEASE_STUDY_MISMATCH`（23514） | manifest・spec の試験が取り込み先の試験と違う | 取り込まない（運用通知） |
| （アプリ）`release.import.no_study`・`attribute_mismatch` | 本番環境に同じ OID の試験がない。spec の規制の区分・盲検化が試験と違う（6 章の 5。2026-12-19） | 取り込まない（運用通知と、UAT への取り込めなかった知らせ）。試験を作ってから、又は UAT の試験と同じ値の試験で申請し直す |
| `RELEASE_CHANGES_INVALID`（23514） | 変更の一覧の形が違う（キー・op・summary、公開版がある試験の分類）、`recheck` が一覧と合わない | 画面・MCP は直して出し直す。取り込みでは取り込まない |
| `RELEASE_NOT_SENT`（55000） | 送付を記録していないパッケージを公開済みとして記録しようとした | 送付の記録を確かめる |
| `RELEASE_BASE_MISMATCH`（55000） | パッケージの基準・番号が本番の公開版と合わない | 取り込まない。UAT 側の結果の記録を確かめる |
| `RELEASE_NOT_MIGRATABLE`（55000） | 公開版がある試験で移行できない変更がある | 取り込まない |
| `RELEASE_ACCESS_INVALID`（23514） | spec の `roles` の形が違う、EDC にあって spec にないロールがある（7.3） | 展開・取り込みをしない。spec を直す（ロールは `retired` にする） |
| `RELEASE_ACCESS_CONFLICT`（55000） | 全施設の付与があるロールを施設単位にしようとした（7.3） | 付与を取り消すか施設を指定し直してから、展開・取り込み・承認をやり直す |
| `RELEASE_MIGRATING`（55000） | フォームの移行中で値・入力完了を変えられない | 「新しい版への切り替え中」と表示し、少し待って開き直すよう案内 |
| `RELEASE_LABEL_MISMATCH`（23514） | UAT で記録する番号が manifest と違う | 本番の承認記録を確かめる |
| `RELEASE_RESULT_RECORDED`（55000） | パッケージの結果を記録済み（本番の結果の知らせと手での記録の二重） | 受け取りは同じ結果なら何もしない。違えば `failed/` と管理者へのメール |
| `RELEASE_RESULT_SENT`（55000） | 申請の結果の知らせを送付済み | 送り直さない |
| `SOD_VIOLATION`（42501） | 承認者が申請者・作成者 | 別の承認者へ |
| `REAUTH_REQUIRED`（42501） | 再認証の記録がない・古い・消費済み | 再認証からやり直す |
| 権限（42501） | 権限・経路・環境・試験の範囲 | 通常の権限エラー |

---

## 16. テスト

| 種類 | 内容 | 要求 |
|---|---|---|
| DDL のテスト（`12_release_test.sql`） | ① UAT 版・公開版はアプリが直接作れない、本番に下書きを作れない ② UAT 展開（権限・経路・環境・版のつながり・フォームの即時の付け替え・監査証跡）③ 前提条件（AI 支援要素のレビュー、試行、原本、最新の UAT 版）④ パッケージ…（全文は表の下） | URS-REL-001〜006、URS-ESG-001〜004、URS-USR-002・003 |
| RSpec（パッケージ） | manifest の JCS、KMS の署名と検証（鍵の取り違え・改ざん・ファイルの差し替えを拒否）、zip の安全な展開（パス・サイズ）、結果の知らせ（本番の鍵と UAT の鍵を分ける、形の検査、結果の受け取り箱） | URS-REL-004 |
| RSpec（移行） | `recheck` の自動計算のやり直しでフリーズ・ロック中のフォームを飛ばし一覧すること、`publish_recheck` の依頼 | URS-REL-005 |
| 結合（MCP） | `release_plan` → `release_apply` の往復（target: uat / production）、前提条件の表示 | URS-MCP-005 |
| RSpec（Rails。2026-12-11） | `spec/lib/release/package_spec.rb`（署名と検証・zip の安全な展開・受け取り箱）、`spec/services/release_spec.rb`…（全文は表の下） | URS-REL-002・004・005・006、URS-ESG-001・003、URS-LCK-003、URS-MCP-005 |
| vitest（2026-12-11） | `spec/javascript/Release.test.tsx`（前提条件の表示と申請のボタン、結果の記録の送る値、本番の表示、承認のダイアログ、職務分離の表示。2026-12-13 に確かめの印、結果を待つ表示と 15 秒ごとの読み直し（隠れたタブでは読み直さない・画面を離れたら止める）・手での記録をたたむこと、UAT への結果の知らせの状態と送り直し） | URS-REL-004 |
| Playwright（2026-12-11） | `spec/e2e/release.spec.ts`（DM がリリースの画面で前提条件（7 つ。2026-12-13 に公開版からの変更を足した）と試験の状態の言葉と公開前の変更の数（操作で数える）を見て、短い説明を拒まれ、申請して送付し、本番の結果を待つ表示（押すボタンはない）を見て、届かないときの欄を開き、打ち間違えたパッケージ ID を拒まれ、UAT 側の公開版を記録し（記録の方法は手で）、版の履歴を見る。スクリプトの誤りなし） | URS-REL-002・004・006 |

<details>
<summary>表の続き（DDL のテスト（12_release_test.sql）・RSpec（Rails。2026-12-11））</summary>

- **DDL のテスト（`12_release_test.sql`）**（内容の全文）: ① UAT 版・公開版はアプリが直接作れない、本番に下書きを作れない ② UAT 展開（権限・経路・環境・版のつながり・フォームの即時の付け替え・監査証跡）③ 前提条件（AI 支援要素のレビュー、試行、原本、最新の UAT 版）④ パッケージ（manifest の内容・作成者・番号、一度に 1 件、送付と結果は 1 回だけ、番号の照合、UAT 側の公開版）⑤ 取り込み（経路、manifest の形、ハッシュ、試験、基準、番号、変更の一覧、移行できない変更、重複、影響の集計、申請を直接作れない）⑥ 承認（直接の更新の拒否、職務分離、権限、画面だけ、再認証、署名の記録、公開版、移行の記録）⑦ 移行（入力の停止、新しいフォームは入力できる、付け替え、値・入力者は変わらない、フリーズ・ロック中も付け替え、署名は有効のまま、終われば入力できる、移行中は次を取り込めない）⑧ 番号の規則 ⑨ 却下 ⑩ 履歴のビュー ⑪ 記録は書き換えられない ⑫ 監査証跡の連鎖 ⑬ ロール（UAT 展開・取り込み・承認での反映、spec にないロール・施設単位にできないロールのエラー、取り込みの影響、使用終了と付与、書かない spec では変えない）⑭ 本番の結果の知らせ（2026-12-13: 手での記録は `manual`、公開版と同じ中身では申請できない、受け取りはシステムだけ・形の検査・却下と公開の記録・番号の照合・監査証跡の `source`、受け取りの後の手での記録は記録済み、送付の記録は本番だけ・決まった申請だけ・1 回だけ・監査証跡、受け取りは本番では拒む、記録の列は書き換えられない）。
- **RSpec（Rails。2026-12-11）**（内容の全文）:
  - `spec/lib/release/package_spec.rb`（署名と検証・zip の安全な展開・受け取り箱）。
  - `spec/services/release_spec.rb`（申請・送付・送付し直し・結果の記録・公開の承認の前に UAT に展開した不可の変更を申請させない・取り込み・改ざんと置き場所の違い・承認・職務分離・却下・移行・自動計算のやり直し（移行の後・解除の後・UAT 展開の後・直接呼んでもフリーズ・ロック中は書かない・入力の値は書き換えない・経路 system は自動計算の項目のほかを書けない））。
  - `spec/requests/releases_spec.rb`（リリースの画面・本番の申請の画面の電子署名・却下・ホームの件数）。
  - `spec/requests/mcp_release_spec.rb`（`target: production`・`release_status`）。
  - 2026-12-13 に本番の結果の知らせ（却下・承認の知らせの署名と置き場所と送付の記録、UAT の記録と送った人へのメール、UAT 側の公開版、本番の鍵でない署名・形・置き場所・ないパッケージ・番号の違いを記録しない、手での記録との二重、取り込めなかった知らせ、置けなかったときの送り直し、公開版と同じ中身の申請の拒否、画面を開いたときの記録・記録の方法・送り直しのボタン、`release_status` の本番で承認した人）。

</details>

---

## 17. 要求・規制との対応

| 要求 | この文書 |
|---|---|
| URS-REL-001（版の管理: 下書き・UAT・公開・ロック） | 3 章、4 章、7 章、9 章（ロックは DS-10） |
| URS-REL-002（適用前の差分） | 5.2（`changes`）、7.1 の 6（承認画面） |
| URS-REL-003（UAT 展開・プレビュー・テストデータ） | 4 章 |
| URS-REL-004（作成者と別の承認者、電子署名） | 決定 2、7.1 |
| URS-REL-005（新しい版と移行、影響の表示） | 6 章の 7、8 章 |
| URS-REL-006（変更履歴と承認記録の出力） | 11 章、13 章 |
| URS-ESG-001〜004（署名の内容・意味・本人性・一意） | 7.1（署名者の氏名・日時・意味・内容のハッシュ、再認証、ログイン ID は一意で再割当てしない） |
| Part 11 §11.10(e)（監査証跡） | 13 章 |
| Part 11 §11.10(k)（文書・版の管理） | 5.2、6 章（パッケージの完全性）、11 章 |
| Part 11 §11.70（署名と記録の結び付き） | 7.1（内容のハッシュ） |
| URS-USR-002・003（ロールと権限） | 決定 12、7.3 |

---

## 18. 実行結果

2026-12-03、PostgreSQL 17.12（Windows x64、EDB の zip を一時フォルダに展開）で `ddl/tests/run_tests.ps1` を実行し、すべて合格した。

| 対象 | 結果 |
|---|---|
| DS-01〜DS-10 のテスト（11_release.sql を当てる前） | 843 件合格（変化なし）。割付のリプレイ検証も 76 件一致 |
| `12_release_test.sql`（① 〜 ⑫） | 140 件合格（全体 983 件） |
| 監査証跡の連鎖 | 試験 21（UAT 側）・22（本番側）で正しい |
| 並行性（DS-01 11 章） | 合格 |

確かめた主な点:

- ① アプリは UAT 版・公開版を直接作れない。下書きは作れる。本番には下書きを作れない。
- ② UAT 展開は `release.request` が要り、説明は 5 文字以上、変更の一覧は配列で op は 3 種類。最新又は指定の下書きから UAT 版を作り、spec・ハッシュを写す。UAT の入力に使う版は最新の UAT 版。展開の中でテスト症例のフォームが即時に付け替わり、値・入力状態・入力者・更新日時は変わらず `lock_version` だけ 1 上がる。OID ごとの移行の記録（`done`）と監査証跡が残る。MCP は `release_plan` の apply の中だけで展開でき（`spec_plan` の apply では不可）、経路・plan が版に残る。取り込み・承認・却下・移行は UAT ではできない。本番では展開・パッケージ・結果の記録はできない。
- ③ 前提条件: 最新の UAT 版か、未レビューの AI 支援要素（件数を返す）、試行がない・最後の試行に不一致がある、原本がない・検査待ちではそれぞれ満たさない。満たさない条件を一覧してパッケージを作らない。レビュー・不一致 0 の試行・検査済みの原本で満たす。
- ④ manifest の形式・試験・番号（最初は v1.0・基準なし）・UAT 版と下書きの番号・ファイルのハッシュ・申請者・説明・作成者（重複なし・昇順。2 回目は前の公開版より後の改訂の人だけ）・レビュー・試行・原本。一度に 1 件。送付は 1 回だけで、送付前は公開済みにできない。番号の照合（`RELEASE_LABEL_MISMATCH`）、結果の記録は画面だけ・1 回だけ。published で UAT 側の公開版を作り、UAT の入力は UAT 版のまま。公開版がある試験では分類が要る。却下の記録にはコメントが要り、公開版は作らず、作り直すと同じ番号になる。
- ⑤ 取り込みはシステムだけ。JSON でない・キーが不正（一覧する）・ハッシュが 1 バイトでも違う・別の試験・基準や番号が本番と合わない・分類がない・移行できない変更・`recheck` が一覧と合わない・同じパッケージ・承認待ちの申請があるときは取り込まない。公開の申請はアプリが直接作れない。取り込みで申請（payload = manifest、ハッシュは受け取った原文）と取り込みの記録が残る。影響の集計は OID ごとの分類（強い方。チェック・コードリストはその項目のフォーム）・フォーム数・症例数・フリーズ中・ロック中と、試験全体の数。
- ⑥ 公開の申請を直接 approved・rejected にできない。申請者・作成者（大文字・小文字を区別しない）、`release.approve` なし、MCP、再認証なし、セッションで最初の署名をパスワードだけで行うと承認できない。承認で公開版（spec・ハッシュはパッケージのまま）、承認の署名（意味「承認」・署名者の ID と氏名・内容のハッシュ・再認証・コメント）、申請の決定、取り込みの公開版の ID、再認証の消費、監査証跡が残る。本番の入力に使う版は最新の公開版。既存のフォームがある OID ごとに移行の記録が `pending` で（分類つき）できる。
- ⑦ 付け替えていないフォームの値・入力完了は変えられず、新しいフォームは最新の公開版で作れて入力でき、クエリは出せる。移行中は次を取り込まない。移行はシステムだけで、関数の外からは（スーパーユーザーでも）版を付け替えられない。付け替えで値・入力状態・入力者・更新日時は変わらず、フリーズ中・ロック中のフォームも付け替えてその ID を残す。同じ OID は 1 回だけ。署名は無効にならず `sig_verify` も一致。付け替えが終われば入力でき、フリーズはフリーズのまま。
- ⑧ 番号の規則（v1.0、副番号、プロトコルの版が変われば主番号、999 まで、形の不正）。本番でもプロトコルの版が変わったパッケージは主番号でなければ取り込まない。
- ⑨ 却下は作成者でもでき、理由は 5 文字以上。公開版は作らず、取り込みの記録は残り、却下したパッケージは取り込み直せず、承認もできない。却下の後も基準は前の公開版のまま。
- ⑩ 版の履歴のビュー: 本番は番号・パッケージ・承認者（氏名・日時・内容のハッシュ）・申請者・作成者・manifest の SHA-256・影響・移行の状態、UAT は UAT 版（もとの下書き・移行）と UAT 側の公開版（パッケージ）。
- ⑪ 承認の署名・取り込み・終わった移行・パッケージ（manifest・記録した結果）は所有者・スーパーユーザーでも書き換え・削除できない。アプリは表に直接書けない。
- ⑫ 監査証跡の件数と連鎖。

テストを書く中で直した点: 関数が書いた行を同じ SELECT の中の副問い合わせで確かめると、文の開始時の状態が見えるため、文を分けた（DS-10 と同じ注意）。

**2026-12-04 の追加（決定 12、OI-A11）:** ロールと教育訓練の要件を写す処理（7.3）と ⑬ のテストを足し、`run_tests.ps1` で流し直してすべて合格した（記録 `oq/trial/oqrun_20261204T104858Z`、全体 OK 1,399 行・NG 0 行）。増えた 28 行は、`12_release_test.sql` の ⑬（UAT 側 12・本番側 8）と ⑫ の 1、`01_foundation_test.sql` の ⑫（施設単位・無効のロールの付与。7）。テストで見つけて直した点: 承認の中でロールを写す位置を、承認者の権限を使う書き込みの後（関数の最後）に移した（全ロールの新しい教育訓練の要件で承認者の `release.approve` がその場で効かなくなり、申請の決定のトリガが拒否したため）。UAT 展開も同じく最後にした。

**2026-12-07 の追加（Rails の段階 6）:** UAT 展開（4 章）を画面から行えるようにした（`Release::DeployUat`、版の詳細の画面の「UAT に展開」。`release.request`、説明 5〜1000 文字。本番の環境では画面に出さず、DB も拒否する）。公開版がある試験では、公開版と下書きの差分の分類（DS-03 6.2。`EdcSpec::Diff`）を変更の一覧として渡す。公開前は渡さない。MCP の `release_plan` は段階 7 で足す。RSpec で、2 回目の展開で入力済みのフォームが新しい UAT 版に付け替わり、値が変わらないことを確かめた（DS-05 19 章）。

**2026-12-08 の追加（Rails の段階 7）:** MCP の `release_plan`・`release_apply` の `target: uat`（12 章）を足した（DS-08 18 章）。`release_plan` は `Release::PlanUat`（計算だけ）で、展開する下書き（`revision`、省略時は最新）、`from_version`・`to_version`、前提条件（下書きがある・試験が終了・アーカイブでない）、今の UAT 版から下書きへの変更の一覧（公開版がある試験では公開版との分類 `migration` を添える）を返し、`mcp_plans` に残す。下書きが今の UAT 版と同じなら警告。`release_apply` は画面と同じ `Release::DeployUat` に plan の digest を渡し、試験の排他のロック（`edc.lock.<試験>`、4 章の 3 と同じ）を取ってから計算し直して比べ、違えば `PLAN_STALE`（plan の後に画面で展開された・下書きが増えたなど）。UAT 版・移行の記録・監査証跡には経路 `mcp`・発生源 `ai_assisted`・plan の ID が残る。`target: production`（5 章の公開の申請）は公開の申請（`release_build_package`）を作る段で足す（今は `INVALID_INPUT`）。RSpec 3 件（`spec/requests/mcp_release_spec.rb`）。

**2026-12-11 の追加（Rails の段階 13）:** 公開の申請から移行まで（5〜11 章）を Rails で作った。2026-12-11 の決定:

| 事項 | 決定 |
|---|---|
| UAT の画面 | サイドバーの「試験定義の版」（2026-12-12 に「CRF・試験設定」に改名）の下に「リリース」を新設し、1 枚に上から並べる: 今の版 → 前提条件（✓/✗）と変更の数 → 説明と「申請して送付」→ 送付したパッケージの結果の記録（パッケージ ID と版の番号を打ち込む）→ 自動計算をやり直していないフォーム → 版の履歴（承認者・移行の状態）。`release.request` か `release.approve` を持つ人に見せる |
| 本番の承認 | 既存の「申請」の一覧と内容の画面で出す。内容はパッケージ・申請者と作成者・UAT の試行とレビュー・変更の一覧・フォームごとの影響・ロールの変更と「承認すると直ちに付け替えが始まる」の警告。承認は DS-10 の再認証のダイアログ（電子署名）、却下は理由 5 文字以上 |
| 移行の後の自動計算 | フリーズ・ロック中でないフォームはジョブがやり直す。フリーズ・ロック中のものは一覧し、**解除の後にジョブが自動でやり直す**（決定 3 を変更） |
| 手元の本番の試し方 | 本番環境の DB（`edc_prodsim`、環境 production）とサーバ（http://127.0.0.1:3001）。UAT（http://localhost:3000）と受け取り箱・鍵のフォルダを共有し、同じログイン ID を使う（`bin/rails edc:dev:prodsim`） |
| メール | 取り込み（承認する人へ「承認待ちの公開の申請」）と移行の完了（承認者へ。やり直していないフォームの数）。取り込めないものはログと全体の管理者へ。ホームに「公開の承認待ち」の件数 |

作ったもの:

- **パッケージ**（`Release::Signer`・`Release::Package`・`Release::Inbox`）: 署名は ECDSA P-256・SHA-256（KMS の `ECC_NIST_P256` と同じ方式）。開発・テストは鍵のファイル（`storage/release_keys/uat_signing.pem`、初めて使うときに作り、公開鍵を `trusted/` に置く）で署名し、`trusted/` の公開鍵で検証する。鍵 ID は `local:ecdsa-p256:<公開鍵の SHA-256>`。zip は決まった 4 つ（`manifest.json`・`signature.bin`・`spec.yaml`・`spec.json`）だけを各 1 回、大きさの上限つきで読む（パスつきの名前・ほかのファイル・UTF-8 でないものは拒む）。受け取り箱はフォルダ（`incoming`・`processed`・`failed`）。本番の S3・KMS への差し替えは 19 章の 5。
- **申請と送付**（`Release::PlanProduction`・`Release::BuildPackage`・`Release::SendPackage`）: 前提条件・番号・UAT 側の公開版からの変更と分類を計算し（MCP と画面で同じ）、`release_build_package` でパッケージを作る。公開版がある試験で不可の変更があれば申請させない（`RELEASE_NOT_MIGRATABLE`。DB は取り込みで止める）。コミットの後に spec のハッシュを UAT 版と照合し、署名して受け取り箱に置き、`release_package_sent` で記録する。置けなかったときは「送付し直す」（置いたファイルがあれば署名を確かめて使う）。MCP の apply は同じ要求 ID の経路 `system` で送付を記録する。
- **結果の記録**（`Release::RecordResult`）: パッケージ ID を打ち込ませて照合し、`published`（版の番号）か `rejected`（理由 5 文字以上）を 1 回だけ記録する。
- **取り込み**（`Release::ImportPackage`、`bin/rails edc:jobs:release_inbox`）: 6 章の実装の記述のとおり。置き場所の試験 OID と manifest の試験 OID が違うものも取り込まない。
- **承認・却下**（`Release::Approve`・`Release::Reject`）: 再認証の前に申請と職務分離（manifest のログイン ID）を確かめ、`release_approve` の後に `Release::MigrateJob` を積む。
- **移行と自動計算**（`Release::Migrate`・`Release::Recompute`・`Release::RecomputeJob`）: 8.3 の実装の記述のとおり。フォーム（OID）ごとに 1 トランザクション。別のワーカーが先に終えた OID（`55000`）は飛ばし、後処理は 1 回だけ行う。フリーズの解除（`Locks::Release`）・ロックの解除の承認（`Locks::Decide`）のコミットの後に `unlock` のジョブを積む。
- **DB の変更**: `05_subjects.sql` の `edc_entry_context` に `p_system_derived` を足し、経路 `system` が自動計算の項目の `derived` の値だけを書けるようにした（DS-05。DDL のテスト ⑱ 9 件）。
- **MCP**: `release_plan`・`release_apply` の `target: production`（12 章）と `release_status`。
- **画面**: 「リリース」（`Releases/Show`）、申請の内容の「公開の申請」（`PublishRequest`）、署名のダイアログを公開の承認にも使えるようにした（対象の種類は省略でき、コメントを一緒に送る）。
- **開発**: `edc:dev:seed` が DEMO-003 を公開の申請の前提条件を満たす状態にする（`edc:dev:release_ready` で再実行）。`edc:dev:prodsim` が本番環境の DB に試験 DEMO-003 と利用者を作る（最初の公開の後にもう一度流すと施設・CRC・症例も作る）。

RSpec は UAT と本番を同じテストの DB の同じ試験で、`with_edc_env("production")` で環境だけを替えて試す（2 回目の公開を試すときは、UAT 側の結果を「却下・届かなかった」で閉じる。UAT 側に公開版を作ると本番の公開版と二重になるため）。

テストで見つけて直した点: `Locks` の中で `Release::RecomputeJob` と書くと `Locks::Release`（フリーズの解除のサービス）を指して `NameError` になったため、`::Release::RecomputeJob` にした。`spec_reviews` の日時の列は `reviewed_at`（`release_status`）。実ブラウザのテストで、前提条件の試験の状態が `active` のまま出ていたこと（「実施中」などの言葉にした）と、公開前の変更の数を移行の分類で数えて「不可 1」と出ていたこと（公開前は不可の変更も展開でき、分類に意味がないため、公開前は追加・変更・削除で数え、「自動計算・表示条件・チェックの判定が変わる」の注意も公開版があるときだけ出す）を見つけて直した。

守りを外す確かめ（2026-12-11）: 14 か所を 1 つずつ外し、13 か所はテストが失敗した（申請の不可の変更、フリーズ・ロック中を飛ばす、入力の値を書く値に入れない、の 3 か所はテストを足してから）。承認の職務分離のアプリの確かめは、DB の `release_approve` が同じ確かめをするため通る（二重の確かめ。アプリの確かめは再認証の前に断るためのもの）。

本番環境での試行（2026-12-11）で見つけて直した点:

- UAT を http://127.0.0.1:3000、本番環境を http://127.0.0.1:3001 で開くと、Cookie はポートで分かれないため同じ名前のログインの Cookie を取り合い、本番環境が知らないセッションの Cookie を消して UAT もログアウトした（結果の記録が送れなかった）。開発だけ、`EDC_DB_NAME` を指定したサーバの Cookie の名前に DB の名前を付けた（DS-02 7.1）。
- 送付したパッケージの欄が版の番号を「v1.0（u1）」と出しており、それを写した記録が DB に拒まれた（`RELEASE_LABEL_MISMATCH`）。番号と UAT 版を別の行に出し、違う番号はアプリが「本番の申請の画面の「公開版の番号」だけを入力」と示す。

不可の変更は、公開版がある試験では下書きにも入れられない（spec の取り込みが拒む。DS-03 6.2）。このため申請の `RELEASE_NOT_MIGRATABLE`（アプリ）に当たるのは、最初の公開の承認の前に UAT に展開した改訂を、公開の後に申請する場合だけである（RSpec で確かめた）。

**2026-12-13 の追加（本番環境での確かめの続き）:** 本番環境での確かめで、本番の承認の前に UAT の「本番の結果を記録する」を記録してしまうことが 3 回続いた（パッケージ ID は UAT の画面にも出るため打ち込みの照合では止まらず、版の番号も決まった形で推測できる）。そこで、記録の欄に確かめの印を足すと決めた（9 章）: 印は結果（公開・却下）ごとの文で、結果を変えると外れる。印を付けるまでボタンを押せず、`Release::RecordResult` も `confirmed` がなければ `release.errors.not_confirmed` で断る。説明の文は注意の帯（黄）にし、「本番で決まる前には記録しないでください」を足した。RSpec `spec/services/release_spec.rb`（印がない・`false`・`0` は断る）・`spec/requests/releases_spec.rb`（画面から印なしは断る）、vitest `Release.test.tsx`（印を付けるまで押せず送らない、結果を変えると外れる）、実ブラウザ `release.spec.ts`（印を付けるまで押せない）。同じ日に、開発の PC の上の本番の側の呼び方を「本番役」から「本番環境」に変えた（決定事項。README・タスク・設計書）。取り込み（`edc:jobs:release_inbox`）を本番環境の URL（`EDC_BASE_URL`）なしで流すと承認待ちのメールのリンクが UAT を指したため、README とタスクの説明の手順に URL を足した。

**2026-12-13 の追加（本番の結果の知らせ。決定 10 の変更）:** 「申請して送付」の後に UAT で結果（確かめのパッケージ ID と公開版の番号）を写す段を 1 つにするため（最終の確認は本番の側でする）、次のとおりに決めた（9 章）。

- **本番**: `Release::SendResult` が承認・却下のコミットの後に結果の知らせ（`Release::ResultNotice`。`.edcres`）を本番の鍵で署名して結果の受け取り箱（`Release::ResultBox`）に置き、`release_result_sent` で送付を記録する。置けなければ申請の画面の「UAT への結果の知らせ」に送り直しのボタンを出す（`change_requests#publish_result`）。署名と置き場所を確かめたパッケージを取り込めなかったときも、却下の知らせ（`import_failed`）を送る。
- **UAT**: `Release::ReceiveResults` が知らせを確かめて `release_package_receive_result` で記録し、パッケージを送った人にメール（`ReleaseMailer#result_received`）で知らせる。記録できないものは `failed/` と管理者へのメール（`result_failed`）。動かすのは `bin/rails edc:jobs:release_results` と、リリースの画面を開いたとき。結果を待つ間は画面が 15 秒ごとに読み直す（最初は「結果が届いたか確かめる」のボタンを置いたが、押す手間をなくすと決めた）。
- **手での記録**: 「本番から結果が届かないとき（手で記録する）」の中にたたんで残し、確かめの印もそのまま。記録の方法（本番の知らせ・手で）を「結果を記録したパッケージ」に出す。MCP の `release_status` は、本番の知らせで記録したパッケージの本番で承認した人を `approver`・`signed_by` に出す。
- **部品**: 受け渡しのフォルダの形を `Release::Box` にまとめ、`Release::Inbox`（`.edcpkg`）と `Release::ResultBox`（`.edcres`）が使う。`Release::Signer` に署名する側（`uat` / `production`）を足し、本番の鍵は `production_signing.pem`・`trusted_production/`（AWS では本番アカウントの KMS。19 章 No.5）。
- **変更 0 件の申請**: 確かめで、変更のない v1.1 のパッケージを誤って送った。前提条件 `has_changes`（5.1。最初の公開は問わない）を足した。

DDL は `release_packages`・`release_imports` の列、`release_imports` の更新のトリガ、`release_preconditions` の `has_changes`、関数 3 つ（内部の `edc_release_record_result`、`release_package_receive_result`、`release_result_sent`）。DDL のテスト `12_release_test.sql` の ⑭ を足した（13 本すべて合格）。テストは RSpec 646 件（14 件を足した）・vitest 130 件（4 件を足した）・Playwright 25 件で、すべて合格。RuboCop・Brakeman は指摘なし。守りを外す確かめ: 30 か所（受け取り 6・知らせの形 4・鍵 1・取り込み 2・送付 5・画面とサーバ 4・MCP 1・UAT の画面 6・箱 1）を 1 つずつ外し、すべてテストが失敗した。うち 5 か所はテストを足してから: 送付済みのときに何もしないこと、送付の権限、決まった申請だけ、source と result の組、箱の試験 OID の形。送付の権限は DB の `release_result_sent` も確かめるが、置く処理が DB より先なので、アプリが置く前に断らないと UAT が記録してしまう。テストはそのことを確かめる。

**2026-12-12 の追加（Rails の段階 14 の 14-3。決定 5 の変更）:** `release_deploy_uat` が、展開する下書きの改訂に未レビューの AI 支援要素（`spec_element_review_status`）があれば `check_violation` で止める（DDL のテスト `12_release_test.sql` の ②）。`Release::DeployUat` は DB を呼ぶ前に数えて読める文（`release.deploy_uat.unreviewed`）で止め、`Release::PlanUat` は前提条件 `ai_reviewed`（MCP の `release_plan(target: uat)` で `applicable: false`）。画面は版の詳細の版の情報のタブで「UAT に展開」を押せなくし、理由と件数を出す。テストの準備の `deploy_uat!` は展開の前にレビューを済ませる（DS-03 20 章）。公開の申請の前提条件 `ai_reviewed` は、UAT 版のもとの下書きがいつもレビュー済みになるため、ふつうは満たす（RSpec `spec/services/release_spec.rb` の満たさない前提条件の確かめは、試行と原本の 2 つになった）。RSpec `spec/requests/mcp_release_spec.rb` に 1 件（未レビューでは plan が `applicable: false`、レビューすれば展開できる）、`spec/requests/study_build_spec.rb` に画面の展開の止めの 1 件。


**2026-12-19 の追加（Rails の段階 18。本番環境の試験の作成。決定 13）:** 2026-12-16 の検討で残った穴（本番環境で試験の行と最初の DM・LEAD_DM を作れるのが開発用の `edc:dev:prodsim` だけで、取り込みは同じ OID の試験がないと断る）を、本番環境でも試験の作成の画面を使い、本番環境のアカウント（`demo.admin`）で UAT と同じように試験を作れるようにして埋めた。

- 管理者権限: 本番環境だけの「試験の作成（本番環境）」`STUDY_CREATOR`（`study.create` だけ。`web/config/access/standard_global_roles.yml`。DS-01 5.2）。CRF ライブラリ（`library.manage`）は UAT だけのまま。
- 画面: 同じ試験の作成の画面（`StudiesController#new`）が、本番環境では UAT 用の施設の説明の代わりに、試験の枠だけを作り定義は UAT から届くこと・UAT の試験と同じ OID・区分・盲検化にすることを示す（props `production`）。作る処理は `Studies::Create` のまま（本番環境では UAT 用の施設を作らない）。
- 取り込み: `Release::ImportPackage` が、ない試験の理由を「本番環境で作ってから UAT で申請し直す」に直し、`release_import` の後に spec の規制の区分・盲検化を試験と照らす（`check_study!`。違えば同じトランザクションを取り消し、`failed/` と全体の管理者へのメールと UAT への取り込めなかった知らせ）。
- 開発: `edc:dev:prodsim` は、`demo.admin` に `STUDY_CREATOR` を付け、試験 DEMO-003 を `Studies::Create`（`demo.admin` の文脈）で作る（前はシステム利用者で行を直接入れ、DM は閲覧だけ・LEAD_DM は承認だけのロールだった。今は標準のロール）。
- テスト: RSpec `spec/services/release_spec.rb` の「本番環境で作った試験（段階 18）」2 件（ない試験・区分と盲検化）、`spec/requests/study_build_spec.rb` 1 件（本番環境で STUDY_CREATOR が画面で作る）と本番環境の説明、`spec/services/access/global_roles_spec.rb`（本番環境は 6 つ）、vitest `StudiesNew.test.tsx` 1 件。手元で関わる RSpec 79 件・vitest・tsc・RuboCop が合格。守りを 1 つずつ外して 8 件すべてでテストが落ちることを確かめた。使い捨ての DB（環境 production）で `edc:dev:prodsim` を流し、DEMO-003 が gcp・二重盲検・UAT 用の施設なし・標準のロール・DM と LEAD_DM の付与で作られ、2 回目は作り直さないことを確かめた。
- DDL は変えていない。

---

## 19. 残る確認事項

| No | 事項 | 案 |
|---|---|---|
| 1 | UAT と本番で同じ人のログイン ID | **決定（ユーザー、2026-12-22。運用設計書 `design/operations/operations_design.md` 決定 7・3.2）。** 職務分離（決定 2）はログイン ID で照合するため、**同じ人は UAT と本番で同じログイン ID を使う**運用とする（DS-02 の招待の手順に加える）。（続きは表の下） |
| 2 | 移行に時間がかかる試験 | **今の形のまま（2026-12-23）。** 開発の PC で測ると、15 万フォームの種類の付け替え 1 回が 4.6 秒、60 万フォーム全部で約 20 秒だった（DS-14 11.1）。種類の中は区切らない。合否は AWS の性能試験で決める |
| 3 | 本番の承認結果を UAT に戻す方法 | **決定（ユーザー、2026-12-13）。** 本番が署名した結果の知らせを UAT の結果の受け取り箱に置き、UAT のシステムが確かめて記録する（決定 10、9 章）。手での記録は届かないときだけ残す |
| 4 | 変更の一覧のキー | **決定（ユーザー、2026-12-04。OI-A07）。** アプリが MCP の `Change` の `path` を要素のキー（`form:DM`、`item:VS.SYSBP` など。DS-03 5 章の要素の分け方と同じ規則）に直して manifest の `changes` に入れる。MCP の定義（`tools.yaml`）は変えない。変換の規則はアプリの 1 か所に置き、RSpec で DS-03 の要素の分け方と一致することを確かめる |
| 5 | 本番の受け取り箱と署名の鍵 | 今は手元のフォルダと鍵のファイル（開発・テスト・本番環境）。AWS では、UAT の KMS 非対称鍵（`ECC_NIST_P256`）で署名し、本番のアカウントの S3（`release-inbox`、UAT からは書き込みだけ）に置き、本番は KMS の公開鍵を設定に固定して検証する。（続きは表の下） |
| 6 | 公開前の UAT のフリーズ・ロック | 2026-12-11 の実装で、公開前も前の UAT 版との分類を移行の記録に残すため、UAT でフリーズ・ロック中だった `recheck` のフォームも解除の後に自動でやり直す。最初の UAT 展開（前の UAT 版がない）では記録がない |

**表の続き:**

- **No.1 UAT と本番で同じ人のログイン ID**（案の続き）:
  - 違う ID を使う人がいると照合を逃れるため、本番の承認者の招待時に UAT の ID と照合する。
  - メールの変更でログイン ID が変わる（DS-02 決定 8。2026-12-19）ため、メールを変えるときは UAT と本番の両方で同じように変える（同じ環境の前の ID は承認の照合で見る）。
- **No.5 本番の受け取り箱と署名の鍵**（案の続き）:
  - `Release::Signer`・`Release::Inbox` の差し替えで済むよう、鍵 ID・保存キーの形は今と同じにする。
  - 本番の結果の知らせ（9 章。2026-12-13）は逆向きで、本番の KMS 非対称鍵で署名し、UAT のアカウントの S3（結果の受け取り箱、本番からは書き込みだけ）に置き、UAT は本番の KMS の公開鍵を設定に固定して検証する（`Release::Signer` の `production`・`Release::ResultBox`）。
  - 置かれたときに UAT のワーカーを動かす仕組み（S3 のイベント）も同じときに決める。
  - 基盤の構築（DS-13 の後）で決める。

<details>
<summary>改訂履歴（クリックで展開）</summary>

今の版 0.23 はドラフト。日付は、元の文に改訂の日付が書かれているものだけ（ないものは「—」）。

| 版 | 日付 | 内容 |
|---|---|---|
| 0.2 | 2026-12-04 | 2026-12-04 に残る確認事項の決定（`design/open_items.md`）を反映。 |
| 0.3 | — | spec のロールと教育訓練の要件を公開のときに写す処理（決定 12、7.3。OI-A11）を足した。 |
| 0.4 | 2026-12-07 | 2026-12-07 に UAT 展開の画面（Rails の段階 6）を 18 章に記録した。 |
| 0.5 | 2026-12-08 | 2026-12-08 に MCP の UAT 展開（`release_plan`・`release_apply` の `target: uat`。Rails の段階 7）を 18 章に記録した。 |
| 0.6 | — | UAT 展開の直後の `publish_recheck` の依頼（DS-06 段階 8）の実装を 4 章の手順 5 に足した。 |
| 0.7 | 2026-12-11 | 2026-12-11 に公開の申請・送付・取り込み・承認・却下・移行・自動計算のやり直し・UAT の結果の記録・MCP の `target: production` と `release_status`（Rails の段階 13）を 18 章に記録し、フリーズ・ロックの解除の後の自動計算のやり直しをシステムが行うこと（決定 3、8.3）に変えた。 |
| 0.8 | — | 本番環境での試行で見つけた 2 点（ログインが消し合うこと、版の番号の写し間違い）の直しを 18 章に記録した。 |
| 0.9 | 2026-12-12 | 2026-12-12 に、ユーザーの選択で、未レビューの AI 支援要素が残る下書きは UAT に展開できないようにした（決定 5 を変更、4 章の手順 1、18 章。DS-03 決定 14）。 |
| 0.10 | 2026-12-13 | 2026-12-13 に、ユーザーの選択で、本番の結果の記録に本番の申請の画面で確かめた印を足し（9 章・18 章）、開発の PC の上の本番の側を「本番環境」と呼ぶことにした。 |
| 0.11 | 2026-12-13 | 同じ日に、ユーザーの選択で、本番の承認・却下の結果を本番が署名した「結果の知らせ」で UAT に戻し、UAT のシステムが確かめて記録するようにし（決定 10 を変更、9 章。手で記録する欄は届かないときだけ）、公開版と同じ中身の UAT 版では申請できないようにした（決定 6 に ⑦、5.1 の `has_changes`）。 |
| 0.12 | 2026-12-14 | 2026-12-14 に、ユーザーの決定（本番でも MCP の `protocol_get` でプロトコル原本を渡す。DS-03 決定 16）に合わせて、パッケージに本文の原本のファイルを入れ（5.2）、本番の取り込みで本番の原本として登録すること（6 章の 11）、前提条件 `protocol_document` で spec の `study.protocol.sha256` も照らすこと（5.1）を足した。 |
| 0.13 | 2026-12-19 | 2026-12-19 に、メールの変更でログイン ID が変わるようになった（DS-02 決定 8）ため、承認の職務分離（決定 2）で承認者の前のログイン ID とも照合するようにし、19 章 No.1 に両方の環境で同じように変える運用を足した。 |
| 0.14 | 2026-12-19 | 同じ日に、ユーザーの決定（段階 18）で、本番環境の試験は本番環境の管理者権限「試験の作成（本番環境）」（`STUDY_CREATOR`）を持つ人が同じ試験の作成の画面で作ることにし（決定 13、2 章）、本番の取り込みで、試験がないときの理由と、spec の規制の区分・盲検化が試験と違うものを断ることを足した（6 章の 5、15 章、18 章）。 |
| 0.15 | 2026-12-19 | 同じ日に、教育訓練の完了の記録（DS-02 9.3。段階 19 の 19-1）に合わせて 7.3 の案内を直したが、 |
| 0.16 | — | 続けてユーザーの決定で教育訓練を EDC の設計から外した（DS-01 5.2）。公開のときに写すのは spec の `roles` だけにし、`trainings`・影響の `trainings`（効かなくなる付与の数）・監査の操作 `training_requirement.update` をなくした（決定 12、4 章、6 章、7.1、7.3、11 章、14 章、15 章、17 章、18 章）。 |
| 0.17 | 2026-12-22 | 2026-12-22 に、冒頭の対応する要求を URS v0.10 にそろえた（段階 26）。 |
| 0.18 | — | ログイン ID の運用を運用設計書の決定にした（19 章 No.1）。 |
| 0.19 | 2026-12-22 | 2026-12-22 に、止まった移行の拾い直しを 8.3 に足した。 |
| 0.20 | — | フリーズ・ロックの解除の後のやり直しの拾い直しを足した（8.3）。 |
| 0.21 | — | 付け替えの時間を測り、フォームの種類の中は区切らないと決めた（19 章 No.2。OI-B04）。 |
| 0.22 | — | 受け渡しの S3 と KMS の設定を DS-01 10.7 に書いた。 |
| 0.23 | — | UAT の試行の評価が 0 件なら、申請の画面と MCP の計画に注意を出すようにした（5.1）。 |

</details>
