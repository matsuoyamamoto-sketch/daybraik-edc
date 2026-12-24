# DS-13 試験の終了・アーカイブ・廃棄（Archive）詳細設計書

| 項目 | 内容 |
|---|---|
| 文書番号 | EDC-DS-13 |
| 版 | 0.24 |
| 作成日 | 2026-12-04 |
| 上位文書 | 基本設計書（design/basic_design.md）1.3・2.1・4.2・9 章、URS v0.10 の URS-EXP-006・007、URS-REC-001〜006、URS-AUD-001・003、URS-ESG-001〜004、URS-USR-007 |
| 前提 | DS-01 共通基盤（文脈・監査証跡の連鎖と外部保管・アクセスログ・RLS・区画）、DS-02 Identity（権限・署名の再認証）、DS-03 StudyBuild（版・CRF ライブラリ・プロトコル原本）、DS-05 Subjects・DataCapture（症例）、DS-07 Queries（クエリ・逸脱）、DS-09 Randomization（割付・非盲検スキーマ）、DS-10 Signatures（試験のロック・署名）、DS-11 Release（版の展開・移行）、DS-12 Exports（出力の形式・完了の記録） |
| 後続 | DS-14 OQ |
| DDL | `ddl/13_archive.sql`（テスト `ddl/tests/14_archive_test.sql`、独立した検証ツールの試作 `ddl/tests/verify_archive.py`） |

## 目次

- [1. 決定事項](#1-決定事項)
- [2. 範囲](#2-範囲)
- [3. 流れ](#3-流れ)
- [4. 試験の状態](#4-試験の状態)
- [5. 試験の表の登録（edc_archive_tables）](#5-試験の表の登録edc_archive_tables)
- [6. 終了・再開・確定・廃棄・延長の申請と承認](#6-終了再開確定廃棄延長の申請と承認)
- [7. アーカイブ](#7-アーカイブ)
- [8. 権限](#8-権限)
- [9. DB からの削除（決定 2・15）](#9-db-からの削除決定-215)
- [10. 閲覧（archive_download）](#10-閲覧archive_download)
- [11. 保存期間の満了前の通知と廃棄](#11-保存期間の満了前の通知と廃棄)
- [12. 監査証跡とアクセスログ](#12-監査証跡とアクセスログ)
- [13. MCP との対応](#13-mcp-との対応)
- [14. 表と関数](#14-表と関数)
- [15. エラー](#15-エラー)
- [16. テスト](#16-テスト)
- [17. 要求・規制との対応](#17-要求規制との対応)
- [18. 実行結果](#18-実行結果)
- [19. 残る確認事項](#19-残る確認事項)
- [20. 実装の記録（終了・アーカイブ・DB からの削除）](#20-実装の記録終了アーカイブdb-からの削除)

---

## 1. 決定事項

| No | 事項 | 決定 | 決定者・日付 |
|---|---|---|---|
| 1 | 終了の条件 | **試験全体のロックを必須にする。** ほかに、未解決のクエリ・処理待ちのクエリの下書き・ロック解除の申請・本番の申請・版の移行・実行中のチェック・処理中の出力がないこと（6.1 の 9 つ） | ユーザー、2026-12-04 |
| 2 | DB からの削除 | **アーカイブと照合した後に、区画を切り離して DB から削除する。** 削除の前にアーカイブの要約値と DB の行をもう一度照合し、アーカイブの後に書いた監査証跡・アクセスログは追補に入れる（9 章） | ユーザー、2026-12-04 |
| 3 | 症例 PDF | **入れる。施設ごとに分ける**（`casebooks/<施設コード>.zip`。症例のいる施設だけ） | ユーザー、2026-12-04 |
| 4 | 承認 | **申請と、別の人の電子署名による承認。** 終了・再開・確定・廃棄の 4 つとも（保存期間の延長も同じ。決定 20）。申請した人は承認も却下もできない | ユーザー、2026-12-04 |
| 5 | 試験の状態 | `setup → active → closed（⇄ active）→ archived → disposed`。入力に使う版ができたら active。状態は関数だけが変える（4 章） | 本書 |
| 6 | 終了の後の書き込み | data の表（5 章）は書けない。**ロール・付与・出力の依頼も含む**（付与の取り消しだけは書ける。決定 21）。監査証跡・アクセスログは書ける。終了した試験の出力（DS-12）は依頼できず、アーカイブの `data/` を使う（4.3） | 本書 |
| 7 | 保存期間の起算 | 終了の承認日（日本時間）+ `retention_years`。終了の後は保存期間（年数）を変えられない。満了日は延長の手続きで延ばすことだけができる（決定 20） | 本書（URS-REC-002） |
| 8 | 再開 | 終了（closed）の間だけ、申請と承認で再開できる。作りかけ・検証済みのアーカイブは無効（void）にし、再度の終了で作り直す。確定の後は再開できない | 本書 |
| 9 | 確定の承認 | アーカイブの確定の承認は、**DB からの削除の承認を兼ねる。** 署名の内容に manifest と表の要約値の SHA-256 を入れる | 本書（決定 2・4） |
| 10 | ファイルの形式 | 表と監査証跡のファイルは**圧縮しない UTF-8 のテキスト**（1 行 1 レコード、改行 LF）。表は JSON Lines、監査証跡の連鎖は DS-01 7.7 と同じ TSV。保存期間の後でも特別な道具なしで読める | 本書（URS-REC-004） |
| 11 | 区切り | 抽出時点 = `archive_start` の文の開始時刻。監査証跡はその時点の末尾の連番まで、アクセスログは抽出時点の 10 分前まで。その後の分は DB から削除するときに追補に入れる（7.1、9.4） | 本書 |
| 12 | 照合 | 要約値（7.3）を DB が計算し直し、**作成のとき・削除の開始・削除の完了の 3 回**照合する。試験と申請の記録（record）は作成のときだけ（DB に残すため） | 本書 |
| 13 | 独立した検証 | アーカイブの中に検証ツール（`tools/verify_archive.py`、Python の標準ライブラリだけ）を入れ、DB なしでファイル・要約値・連鎖を確かめる。合格の記録がなければ確定を申請できない | 本書（URS-REC-001・006） |
| 14 | 非盲検の部分 | 割付群などは `edc_unblinded` のワーカーが別に作り（`db_unblinded/`）、要約値は `unblinded.archive_parts` だけに残す。監査証跡には表と行の数だけ | 本書（URS-EXP-006） |
| 15 | DB から削除する者 | 管理タスク（`edc_migrator` → `SET ROLE edc_owner`）だけ。**アプリのロールには実行権を与えない** | 本書（DS-01 6.4） |
| 16 | 新しい権限 | 試験の `study.lifecycle`（申請）・`study.lifecycle_approve`（承認）、全体の `archive.manage`（ダウンロード・廃棄と延長の申請）・`archive.approve`（廃棄と延長の承認）（8 章） | 本書 |
| 17 | 通知 | 保存期間の満了の 180 日前と 30 日前に、`archive.manage`・`archive.approve` を持つ人へメール（臨床データなし） | 本書（URS-REC-003） |
| 18 | 完了の記録 | 行を読むトランザクション（REPEATABLE READ）では監査証跡を書かない。完了はコミットの後に READ COMMITTED の別のトランザクションで記録し、DB が照合する（DS-12 で見つけた直列化の失敗と同じ理由。DS-12 7.3） | 本書 |
| 19 | MCP | 終了・アーカイブは**画面とワーカーだけ**。MCP のツールは作らない（13 章） | 本書 |
| 20 | 保存期間の延長 | **延長だけの手続きを設ける**（19 章 No.1 の採用）。確定の後（アーカイブが finalized・purged）に、全体の `archive.manage` が新しい満了日を付けて申請し、別の人が全体の `archive.approve` の電子署名で承認する。新しい満了日は今の満了日と今日より後で、終了の承認日から 25 年（URS-REC-002 の上限）まで。短くはしない。（続きは表の下） | ユーザー、2026-12-04（採否）。延長できる時期・上限・権限は本書 |
| 21 | 終了の後の付与の取り消し | **取り消し（`revoked_at` を入れる更新）だけは終了の後も許す**（No.2 の採用）。アーカイブの作成中（requested）と DB からの削除の途中（purging）は止める。作成の後に変わった付与は、DB から削除するときに最終の状態を追補に入れて照合する（4.3、9.4） | ユーザー、2026-12-04（採否）。止める時期と照合の方法は本書 |
| 22 | 利用者の一覧 | **アーカイブに入れる**（No.3 の採用）。試験の付与の対象者・付与した人・取り消した人と、監査証跡・アクセスログの操作者の ID・種類・ログイン ID・氏名だけ（`db/users.jsonl`。メール・パスワード等は入れない）。追補にも削除の時点の一覧を入れる。検証ツールは操作者と付与の対象者がすべて一覧にあることを確かめる（7.2、7.4） | ユーザー、2026-12-04（採否）。入れる人と列は本書 |
| 23 | 署名の検証の記録 | **アーカイブに入れず DB に残す（keep）。DB からの削除の開始には、アーカイブの作成の後の署名の検証（不一致 0）が要る**（5 章、9.1。DS-10 決定 10） | ユーザー、2026-12-04 |
| 24 | 追補の後の検証の記録 | **DB に記録する**（19 章 No.7 の採用）。追補を置いた後に検証ツールをもう一度実行し、その結果を `archive_purge_finish` の引数に渡す。（続きは表の下） | ユーザー、2026-12-04 |
| 25 | Rails の段階 16 の区切り | **5 つに分け、区切りごとに画面で確かめて 1 コミットにする。** 16-1 終了・再開の申請と承認 → 16-2 アーカイブの作成（ワーカー・独立した検証・作り直し）→ 16-3 症例 PDF（施設ごとの zip）→ 16-4 確定の申請と承認・DB からの削除（管理タスク）→ 16-5 全体のアーカイブの画面（ダウンロード・延長・廃棄・満了前の通知） | ユーザー、2026-12-18 |
| 26 | 画面の入口と名前 | **サイドバーの独立した画面「終了とアーカイブ」（en Close & Archive）。** キーオープンの下に置く。終了の条件・申請・承認・履歴・アーカイブの状態を 1 つの画面に出し、確定の申請（16-4）も同じ画面に足す | ユーザー、2026-12-18 |
| 27 | 終了した試験の画面 | **試験のすべての画面の上に帯と分かる文を出す。ボタンは隠さない。** 押すと DB が断り（決定 6）、画面には表の名前を含む DB の文でなく「試験は終了しています。変えるには、終了とアーカイブの画面で再開の申請と承認が要ります。」を出す。付与の取り消し（決定 21）はできる | ユーザー、2026-12-18 |
| 28 | 知らせ | **メールとホームの数**（キーオープン（DS-09 8.1）と同じ形）。申請で承認できる人（試験全体の `study.lifecycle_approve`）に、承認・却下で申請した人にメール（試験 OID・種類・画面へのリンクだけ。理由は書かない）。ホームの「レビュー待ち」に、承認できる人へ自分以外の承認待ちの数（あるときだけ） | ユーザー、2026-12-18 |
| 29 | 16-2 の症例 PDF | **16-2 は簡易な形。** 症例ごとに、症例の情報と Visit・フォームごとの値（`data/` と同じ行。入力中の値・identifiable の値も）を並べた PDF を作り、施設ごとの zip（`casebooks/<施設>.zip`、中は `<症例番号>.pdf`）にする。変更の履歴・クエリ・署名は 16-3 で足す（決定 3 の完成の形） | ユーザー、2026-12-18 |
| 30 | `data/` の中身 | **すべて入れる。** すべての施設・症例、入力中のフォームの値（`FORMSTAT` の列付き）、identifiable の値（伏せない）。群はデータの出力と同じく、キーオープン（DS-09 8.1）の後だけ入れる | ユーザー、2026-12-18 |
| 31 | アーカイブの言語 | **日本語だけ。** `crf/crf_blank.pdf`・`crf/acrf.pdf`・`data/` の CSV のラベルと README・症例 PDF は日本語 | ユーザー、2026-12-18 |
| 32 | 症例 PDF の形（16-3） | **フォームごとにまとめる。** Visit・フォームごとに、値（決定 29 のまま）→ そのフォームの変更の履歴 → クエリ → フォームへの署名を続けて置き、最後に症例への署名と、フォームに属さない症例の履歴（登録・状態・Visit・割付など）を置く。（続きは表の下） | ユーザー、2026-12-18 |
| 33 | 16-4 の範囲 | **監査証跡の毎日の連鎖の検証（DS-01 7.6）と外部保管（DS-01 7.7）のジョブも 16-4 で作る。** DB からの削除の前提（9.1）に要るため。手元（開発・テスト）の置き場所は `storage/` の下（アーカイブと同じ置き場所）、本番は S3 の Object Lock。全体の区画（試験 0）も含める | ユーザー、2026-12-18 |
| 34 | 削除の管理タスク | **1 つのコマンドで最後まで。** `bin/rails edc:archives:purge[試験 OID]` が、照合と開始 → 区画の切り離し → 追補 → 追補の後の独立した検証 → 照合して削除を順に行い、段ごとに結果を表示する。途中で止まったら同じコマンドで続きから進める。前提（9.1）が足りなければ、揃えるジョブの名前を出して止まる | ユーザー、2026-12-18 |
| 35 | Object Lock の記録 | **確定の承認の後にワーカーが自動で記録する**（承認のコミットの後に積む。定期処理 `edc:jobs:archives` も拾う）。手元は置いたファイルが読むだけのため記録だけ、本番は S3 の保持期限を満了日まで延ばしてから記録する（7.5） | ユーザー、2026-12-18 |
| 36 | 確定の後の画面 | **削除の前提と進み具合を出す。** 「終了とアーカイブ」の画面に、前提の 4 つ（保持期限の記録・連鎖の検証・署名の検証・外部保管）の済み・未と日時、削除の進み具合（開始・切り離した表の数・追補の後の検証・完了と削除した行の数）。削除のコマンドは画面に出さず、管理タスクの手順書に書く。削除の後は試験のロールと付与も消える（9.6）ため、この画面は誰も開けない（全体の画面は 16-5） | ユーザー、2026-12-18 |
| 37 | 全体のアーカイブの権限（16-5） | **2 つに分ける。** 標準の管理者権限（DS-01 5.2）に「アーカイブの管理」`ARCHIVE_MGR`（`archive.manage`。ダウンロードと廃棄・延長の申請）と「アーカイブの承認」`ARCHIVE_APPROVER`（`archive.approve`。承認・却下）を足す（UAT・本番環境）。利用者の管理の画面で付ける（申請と承認を別の人にしやすくする） | ユーザー、2026-12-18 |
| 38 | 全体のアーカイブの画面 | **共通のサイドバーに一覧と詳細。** サイドバーの共通の欄（試験の外）に「アーカイブ」（2 つの権限のどちらかを持つ人だけ）。一覧は試験・番号・状態・満了日・保持期限・満了前の通知・決定を待つ申請、詳細はファイルの一覧とダウンロード・延長と廃棄の申請と承認・履歴。試験のロールがなくても（DB から削除した後も）開ける | ユーザー、2026-12-18 |
| 39 | 廃棄の実行 | **承認の後にワーカーが自動で。** 廃棄の承認のコミットの後にジョブを積む（定期処理 `edc:jobs:archives` も拾う）。Object Lock の保持期限（満了日と記録した保持期限の遅いほう）が過ぎるまで待ち、アーカイブ（追補を含む）とその試験の監査証跡の外部保管のオブジェクトを消して（手元は `storage/` の下、本番は S3 の全バージョン）記録する（11.2） | ユーザー、2026-12-18 |
| 40 | ダウンロード | **ファイルごと。** 盲検の部分・追補・非盲検の部分のファイルを並べ（非盲検には印）、1 ファイルずつダウンロードする。毎回アクセスログに残し、非盲検の部分は監査証跡にも残す（10 章） | ユーザー、2026-12-18 |

**表の続き:**

- **No.20 保存期間の延長**（決定の続き）: 承認で試験とアーカイブの満了日を延ばし、満了前の通知をやり直し、ワーカーが Object Lock の保持期限を延ばし直して記録する（6.4）。
- **No.24 追補の後の検証の記録**（決定の続き）:
  - DB は、合格（問題 0 件・連鎖が正しい・アーカイブと追補の全ファイルを確かめた）で、**このアーカイブと追補の manifest を確かめた結果**（結果の `manifest_sha256`・`addendum_manifest_sha256` が DB の記録と同じ）でなければ削除しない（`ARCHIVE_VERIFY`）。
  - 結果は `study_archives.addendum_verification`（日時は `addendum_verified_at`）と監査証跡 `archive.purge_finish` に残す。
  - 検証ツールは 0.4 で、結果に確かめた manifest の SHA-256 を入れる（7.4）。
  - 作成の後の検証（`archive_record_verification`）も同じ形で、このアーカイブの manifest を確かめたことを求める。
- **No.32 症例 PDF の形（16-3）**（決定の続き）:
  - 変更の履歴は**症例に結び付いた監査証跡のすべて**（値の入力・変更（変更前後と理由）・入力完了・行の削除のほか、SDV・署名・クエリの操作も。identifiable の値も伏せない）。
  - クエリは**すべて**（閉じた・取り消したものも、やりとりの全文）、署名も**すべて**（無効になったものは無効の日時と理由も）。
  - 日時はすべて**日本時間**（表紙に書く）。

---

## 2. 範囲

| 機能 | 画面 | ワーカー（`Audit::Archive`） | 管理タスク | MCP |
|---|---|---|---|---|
| 終了・再開・確定・廃棄の申請・承認・却下・取り下げ、終了の条件の一覧 | ○ | — | — | — |
| アーカイブの作成（盲検の部分） | — | ○（`edc_app`） | — | — |
| 非盲検の部分 | — | ○（`edc_unblinded`） | — | — |
| 独立した検証の記録・Object Lock の保持期限の記録 | — | ○ | — | — |
| 作り直し（失敗の後） | ○ | — | — | — |
| DB からの削除（照合・区画の切り離し・追補・削除） | — | — | ○ | — |
| アーカイブのダウンロード | ○（全体の権限） | — | — | — |
| 満了前の通知・廃棄（S3 からの削除と記録） | — | ○ | — | — |
| 保存期間の延長の申請・承認（6.4）、Object Lock の保持期限の延ばし直しと記録 | ○（全体の権限） | ○（延ばし直し） | — | — |
| 終了の後の付与の取り消し（4.3） | ○（DS-01 の付与の画面） | — | — | — |

対象外: S3 のバケット・KMS・ライフサイクルの定義（運用設計書・IaC）、試験の文書の管理（プロトコル原本は DS-03）、SDTM への変換。

---

## 3. 流れ

```text
画面（申請・承認）                   ワーカー（Audit::Archive、経路 system）              管理タスク（edc_owner、経路 system）
終了の申請 ─▶ 別の人の承認（署名）
  試験 closed・満了日              BEGIN ISOLATION LEVEL REPEATABLE READ
  アーカイブ requested ─────────▶   archive_start(arc)            … 区切り・表・施設・文書の数
                                    archive_table_rows(arc, 表)   … 行を S3 に書く（db/・audit/）
                                    data/・crf/・casebooks/・documents/・rand_simulations/・tools/・manifest.json
                                  COMMIT
                                  archive_finish(arc, …)          … READ COMMITTED。照合 → built、監査証跡
                                  （edc_unblinded）archive_unblinded_rows → archive_unblinded_finish
                                  verify_archive.py（DB なし）→ archive_record_verification → verified
確定の申請 ─▶ 別の人の承認（署名。DB からの削除の承認を兼ねる）
  アーカイブ finalized・試験 archived ─▶ Object Lock を満了日まで延ばす → archive_record_object_lock
                                                                                   archive_purge_begin   … 照合 → purging
                                                                                   archive_purge_steps の文（DETACH … CONCURRENTLY・移動）
                                                                                   追補（archive_purge_tail_rows）を S3 に書く
                                                                                   verify_archive.py（アーカイブ＋追補。DB なし）
                                                                                   archive_purge_finish  … 検証の結果・照合・連鎖・削除 → purged
（要れば）延長の申請（全体）─▶ 別の人の承認（署名）→ 満了日を延ばす ─▶ Object Lock を延ばし直す（archive_object_lock_due）→ archive_record_object_lock
                                  満了の 180・30 日前の通知（archive_due_notices。延長の後は新しい満了日で）
廃棄の申請（全体）─▶ 別の人の承認（署名）→ disposing ─▶ S3 から削除 → archive_record_disposal → disposed（試験も）
```

---

## 4. 試験の状態

### 4.1 状態と移り方

| 状態 | 意味 | 入るとき |
|---|---|---|
| `setup` | 定義を作っている | 試験の作成（作れるのは setup だけ） |
| `active` | 入力・運用している | 入力に使う版（本番は公開版、UAT・開発は UAT 版）ができたとき（トリガ `study_versions_activate_study`、監査証跡 `study.activate`） |
| `closed` | 終了した。書き込みを止め、アーカイブを作る | 終了の承認 |
| `archived` | アーカイブを確定した。DB から削除する（した） | 確定の承認 |
| `disposed` | 保存期間が満了し、アーカイブを廃棄した | 廃棄の記録 |

- 移り方は setup → active、active → closed、closed → active（再開）、closed → archived、archived → disposed だけ（トリガ `studies_lifecycle_guard`）。
- 状態と 4.2 の列は所有者の関数（終了・アーカイブの手続き）だけが変える。アプリが直接変えようとすると `STUDY_LIFECYCLE`。
- 列のつじつまは検査制約 `studies_lifecycle`（closed 以後は終了日時と満了日がある、archived 以後は確定日時がある、など）。
- 確定の後の満了日は、延長（6.4）で延ばすことだけができる（トリガ。所有者の関数でも短くできない。`STUDY_LIFECYCLE`）。
- 移行: 13 を当てる前に手で closed・archived にした試験は、`updated_at` を終了日時とみなして満了日を入れる。

### 4.2 `studies` に足す列

| 列 | 内容 |
|---|---|
| `closed_at` | 終了の承認日時 |
| `retain_until` | 保存期間の満了日 = 終了の承認日（日本時間）+ `retention_years` 年（決定 7）。延長の承認で延ばす（決定 20） |
| `archived_at` | 確定の承認日時 |
| `disposed_at` | 廃棄の記録日時 |

### 4.3 終了の後の書き込みの拒否

- data の表（5 章）のすべてにトリガ `<表>_study_open`（BEFORE INSERT OR UPDATE。出力の依頼 `export_jobs` は INSERT だけにし、完了の記録は書けるようにする）。試験が closed・archived・disposed なら `STUDY_CLOSED`。
- このトリガは試験のロック（DS-10 のフリーズ・ロックと同じ advisory lock）を共有で取る。終了の承認は排他で取るため、承認より前に始まった書き込みは承認の前に終わり、後の書き込みは終了を見て止まる。
- 監査証跡・アクセスログは書ける（申請・ダウンロード・通知の記録のため）。
- 保存期間（`retention_years`）は終了の後に変えられない（`STUDY_CLOSED`）。満了日は延長（6.4）で延ばすことだけができる。
- ロール・付与（`roles`・`role_assignments`）も data の表のため、終了の後は変えられない。**ただし付与の取り消しだけは許す**（決定 21）:
  - 許すのは、`revoked_at` が空の付与に `revoked_by`・`revoked_at`・`revoke_reason`（と `lock_version`）だけを入れる更新。ほかの列の変更・付与の追加・取り消した付与の書き換えは `STUDY_CLOSED`。
  - アーカイブの作成中（`requested`）と DB からの削除の途中（`purging`）は `STUDY_CLOSED`（終わった後に取り消す）。作成の照合（7.1 の 4）と、追補の照合（9.5）を変えないため。作り直し（`archive_retry`）と削除の開始（`archive_purge_begin`）は試験のロックを排他で取り、進行中の取り消しが終わるのを待つ。
  - 取り消しの監査証跡（`role_assignment.revoke`）とアクセスログ（`permission_change`）は DS-01 のとおり書く（終了の後も書ける）。
  - アーカイブの `db/role_assignments.jsonl` は作成のときの状態。作成の後の取り消しは、DB から削除するときに付与の最終の状態として追補に入れる（9.4）。

---

## 5. 試験の表の登録（`edc_archive_tables`）

試験に属する表（`study_id` を持つ表）は、すべて次のどれかに登録する。`archive_registry_problems()` は登録の漏れ・ない表・順の誤り・主キーのない表を返す。**新しい表を足すモジュールは登録し、マイグレーションの後に 0 行であることを確かめる**（テスト ⑬）。

| 分類 | 扱い | 表 |
|---|---|---|
| data | アーカイブに入れ、照合し、DB から削除する。終了の後は書けない | 区画の表: `sdv_records`・`item_data`・`item_group_rows`・`query_messages`・`queries`・`check_results`・`spec_elements`。（続きは表の下） |
| log | 区切りまでをアーカイブ、その後を追補に入れる。区画を切り離し、新しい空の区画で続ける | `audit_events`・`access_logs` |
| record | 写しをアーカイブに入れ（作成のときに照合）、DB に残す | `studies`・`study_lifecycle_requests`・`study_lifecycle_approvals` |
| counter | 件数の集計（ほかの表から作り直せる）と、短い間だけ使う作業の表。アーカイブに入れず、DB から削除する | `subject_counters`・`mcp_daily_reads`・`mcp_daily_read_totals`・`protocol_download_tokens`（プロトコル原本を MCP で渡す 5 分・1 回かぎりの URL。取り出しの記録はアクセスログ。DS-03 決定 16。2026-12-14 に足した）・`export_passwords`（出力の zip のパスワード。DS-12 7.7。2026-12-22 に足した） |
| keep | アーカイブに入れず、DB に残す | `audit_heads`・`audit_verifications`・`sig_verifications`（署名の検証の記録。DS-10 4.3）・`audit_exports`・`study_archives`・`unblinded.archive_parts` |

<details>
<summary>表の続き（data）</summary>

- **data**（表の続き）:
  - 区画でない表: `deviations`、割付（`allocations`・`unblinding_events`・`rand_verifications`・`rand_simulations`、非盲検の `allocation_arms`・`allocation_list_entries`・`allocation_lists`）、リリース（`release_approvals`・`release_imports`・`release_migrations`・`release_packages`）。
  - `pending_invitations`・`change_requests`・`check_trial_results`・`check_runs`・`data_lock_releases`・`data_locks`・`signatures`・`query_drafts`・`form_instances`・`event_instances`・`subjects`・`role_assignments`・`roles`・`study_sites`・`spec_review_items`・`spec_reviews`・`mcp_plans`・`export_jobs`・`key_open_signatures`・`key_opens`・`protocol_documents`・`study_versions`。

</details>

- 区画の表には切り離す順（`detach_order`）、区画でない表には削除の順（`purge_order`）を付ける。どちらも参照する側が先。
- `deviations` は区画の表（クエリ・判定）を参照するため、切り離しの前（削除の開始。`purge_order` 0）に消す。
- 試験に属さない共有の表（`users`・`sites`・`library_forms` など）は登録しない。`library_forms` の元の版の参照は削除のときに外す（9.5）。利用者の一覧は登録とは別に、アーカイブと追補に入れる（7.2、決定 22）。
- 付与（`role_assignments`）は data の表だが、作成の後の取り消し（決定 21）で変わりうるため、削除の開始では照合せず、削除の完了で最終の状態（追補）と照合する（9.2、9.5）。

---

## 6. 終了・再開・確定・廃棄・延長の申請と承認

### 6.1 終了の条件（`study_close_preconditions`、決定 1）

画面は 9 つの条件を一覧で示す。すべて満たさなければ終了を申請・承認できない（`LIFECYCLE_PRECONDITION`）。

| 名前 | 条件 |
|---|---|
| `study_active` | 試験が active |
| `study_locked` | 試験全体のロック（DS-10。`scope = study`・`level = lock`、解除されていない）がある |
| `no_open_query` | 未解決のクエリ（open・answered）がない |
| `no_pending_query_draft` | 処理待ちの AI のクエリの下書きがない |
| `no_pending_lock_release` | 決定を待つロック解除の申請がない |
| `no_pending_change_request` | 決定を待つ本番の申請（DS-04）がない |
| `no_pending_migration` | 未処理の版の移行（DS-11）がない |
| `no_running_check` | 処理待ち・実行中のチェック（DS-06）がない |
| `exports_settled` | 処理待ち・実行中の出力と、完了の記録（DS-12 7.3）を待つ出力がない |

### 6.2 申請（`study_lifecycle_request`）

1. 種類は `close`・`reopen`・`finalize`・`dispose`・`extend`（`LIFECYCLE_KIND`）。新しい満了日は `extend` だけに付け、`extend` には必ず付ける（`RETENTION_EXTEND`）。
2. 文脈: 画面・人。廃棄・延長は全体の読み取りの文脈（全体の権限のため）。
3. 権限（8 章）。
4. 理由 5〜1000 文字（`LIFECYCLE_REASON`）。番号は `lcr_` + ULID（アプリが付ける。`LIFECYCLE_NUMBER`）。
5. 決定を待つ申請は試験ごとに 1 件（`LIFECYCLE_PENDING`）。
6. 状態の条件（`LIFECYCLE_STATE`）: close は active で 6.1 をすべて満たす、reopen は closed、finalize は closed で今のアーカイブが verified、dispose は archived でアーカイブが purged、かつ満了日（日本時間）以後（`RETENTION_NOT_REACHED`）、extend は archived でアーカイブが finalized・purged（6.4）。
7. 申請に残す内容（`payload`）: close は条件の結果、finalize・dispose・extend はアーカイブの番号・manifest の SHA-256・満了日（extend は新しい満了日 `retain_until_new` も）。監査証跡 `study.lifecycle_request`。

### 6.3 承認（`study_lifecycle_approve`）・却下・取り下げ

1. 画面・人・承認の権限（8 章）。申請した人は承認できない（`SOD_VIOLATION`）。
2. 試験のロックを排他で取ってから、状態の条件をもう一度確かめる。finalize・dispose・extend は、アーカイブが申請のときと同じであること（違えば申請し直す）。extend は満了日も申請のときと同じで、新しい満了日が 6.4 の 2 を満たすこと。
3. 署名の再認証（DS-02 8 章・DS-10 4.2。そのセッションで最初の署名は ID とパスワード）を使い、承認した内容（下表）の JSON の SHA-256 を `study_lifecycle_approvals` に残す。署名者の ID・ログイン ID・署名時の氏名・再認証の種類も写す（§11.50・§11.70・§11.200）。
4. 種類ごとの効果を同じトランザクションで行い、監査証跡に承認した内容・署名の ID・署名者の氏名・内容の SHA-256 を残す。

| 種類 | 意味の文言（署名に表示） | 承認した内容 | 効果 | 監査証跡 |
|---|---|---|---|---|
| close | 試験を終了し、アーカイブを作る | 試験 OID・申請番号・理由・保存期間・満了日・アーカイブ番号・条件の結果 | 試験を closed（終了日時・満了日）。アーカイブを `requested` で依頼（番号 = `arc_` + 申請の ULID、`requested_audit_seq` = この監査証跡の連番、保存先 `archive/<試験 OID>/<番号>`） | `study.close` |
| reopen | 終了した試験を再開する（作ったアーカイブは無効にする） | 試験・申請・理由・アーカイブ番号 | 作りかけ・検証済みのアーカイブを `void`、試験を active（終了日時・満了日を消す） | `study.reopen` |
| finalize | アーカイブを確定し、照合の後に試験のデータを DB から削除する | 試験・申請・理由・アーカイブ・manifest の SHA-256・表の要約値の SHA-256・抽出時点・満了日 | アーカイブを `finalized`、試験を archived | `archive.finalize` |
| dispose | 保存期間が満了したアーカイブを廃棄する | 試験・申請・理由・アーカイブ・manifest の SHA-256・満了日 | アーカイブを `disposing` | `archive.dispose_approve` |
| extend | 保存期間を延長する（アーカイブと監査証跡の保持期限も延ばす。短くはしない） | 試験・申請・理由・アーカイブ・manifest の SHA-256・今の満了日・新しい満了日 | 試験とアーカイブの満了日を延ばし、満了前の通知の記録を空にする（6.4） | `archive.retention_extend` |

- 却下（`study_lifecycle_reject`）: 承認の権限・申請した人でない・理由 5〜1000 文字。状態は変えない（監査証跡 `study.lifecycle_reject`）。
- 取り下げ（`study_lifecycle_withdraw`）: 申請した本人だけ（監査証跡 `study.lifecycle_withdraw`）。
- 申請の記録は決定の列を 1 回だけ書ける（トリガ）。申請・署名は消せない（署名は追記のみ）。

### 6.4 保存期間の延長（決定 20）

治験では、保存期間の終わりが「承認の日又は終了の 3 年後のいずれか遅い日」などで、終了の時点では決まらないことがある。終了の承認で決めた満了日を、後から延ばすための手続き。

1. 申請: 全体の `archive.manage`、全体の読み取りの文脈、新しい満了日。試験が archived でアーカイブが `finalized`・`purged`（確定の前は再開で無効になりうるため延長しない。削除の途中・廃棄の承認の後もできない。`LIFECYCLE_STATE`）。
2. 新しい満了日は、今の満了日と今日（日本時間）より後で、終了の承認日（日本時間）+ 25 年（URS-REC-002 の上限）まで（`RETENTION_EXTEND`）。短くはしない。
3. 承認: 全体の `archive.approve`、申請した人でない、電子署名（6.3）。承認のときに満了日が申請のときと違えば申請し直す。
4. 効果: `studies.retain_until` と `study_archives.retain_until` を延ばし、満了前の通知の記録（`notified_180_at`・`notified_30_at`）を空にする。新しい満了日の 180・30 日前に改めて通知する（前の通知は監査証跡に残る）。`retention_years` は変えない。前後の満了日は承認した内容（署名の SHA-256）と監査証跡 `archive.retention_extend` に残る。
5. Object Lock: ワーカーは毎日 `archive_object_lock_due()` で保持期限が満了日より前のアーカイブを探し、アーカイブ（追補を含む）の全オブジェクトと、その試験の監査証跡の外部保管（DS-01 7.7）のオブジェクトの保持期限を新しい満了日以後へ延ばして、`archive_record_object_lock` で記録し直す（7.5）。
6. 確定の後の満了日は延長でしか変えられない（4.1）。DB からの削除は、保持期限が満了日以後であることを前提にする（9.1）。
7. アーカイブの manifest に書いた満了日は作成のときの値のまま。延長は DB の記録（申請・承認・監査証跡。DB から削除した後の監査証跡は DB に残る）と Object Lock の保持期限に残る。

---

## 7. アーカイブ

### 7.1 作成（ワーカー）

1. REPEATABLE READ のトランザクションの最初の文で `archive_start(arc)` を呼ぶ（経路 system、状態 requested）。書き込みはしない。返す値: アーカイブ番号・保存先・満了日・区切り（`markers`: 抽出時点・アクセスログの区切り・監査証跡の末尾の連番・入力に使う版）・盲検の部分の表（利用者の一覧 `users` を含む）・症例のいる施設・文書の数。
2. 同じトランザクションで、表ごと・利用者の一覧（`users`）・監査証跡の連鎖（`audit_chain`）について `archive_table_rows(arc, 表, markers)` を呼ぶ。DB は行を主キー順に、`row_to_json` の文字列で返す（日時は UTC、バイト列は 16 進。セッションの設定によらず同じ文字列）。**ワーカーはその文字列をそのまま 1 行ずつ書く。**
3. 同じスナップショットで、データの出力（`data/`）、CRF 見本・aCRF（`crf/`）、症例 PDF（`casebooks/`）、文書（`documents/`）、割付のシミュレーションの報告（`rand_simulations/`）を作り、検証ツール（`tools/`）と `manifest.json` を置く。`data/` は DS-12 の形式で、行は `archive_data_subject_rows(arc)`・`archive_data_item_rows(arc, フォーム)`・`archive_data_key_open_rows(arc)` から読み（DS-12 の出力と同じ問い合わせ `edc_data_subject_rows`・`edc_data_item_rows`・`edc_data_key_open_rows` を共有する。すべての施設・入力中の値・identifiable の値。群はキーオープンの後だけ。決定 30）、Rails の Exports の書き出し部品で書く（19 章 No.10 を 2026-12-18 に変えた）。3 つの関数は REPEATABLE READ・経路 system・状態 requested のときだけ（`ARCHIVE_SNAPSHOT`・`LIFECYCLE_CHANNEL`・`ARCHIVE_STATE`）。群の行は承認済みのキーオープンがなければ断る（`ARCHIVE_KEY_OPEN`）。CRF と症例 PDF の材料はこのトランザクションで読み、PDF はコミットの後に描く。
4. コミットし、**READ COMMITTED の別のトランザクション**で `archive_finish(arc, markers, files, manifest_sha256, digests)` を呼ぶ（決定 18）。DB は区切りをもう一度確かめ（`ARCHIVE_MARKERS`）、要るファイル（7.2）・表のファイルの行数を確かめ、全表と連鎖の要約値を計算し直して報告と照合する（`ARCHIVE_DIGEST_MISMATCH`）。データの表は終了の後に変わらず、監査証跡・アクセスログは区切りまでのため一致する。一致すれば `built`、監査証跡 `archive.build`（区切り・表と行の数・ファイルの数・manifest の SHA-256）。利用者の一覧は共有の表（`users`）から作るため、作成の途中で該当する利用者の氏名・ログイン ID が変わると一致せず失敗になる（作り直す。まれ）。
5. 失敗はワーカーが `archive_fail(arc, 内容)` で記録する（requested・built → failed、監査証跡 `archive.fail`）。作り直しは画面の `archive_retry(試験, 番号)`（`study.lifecycle`。同じ終了の申請・満了日で新しいアーカイブを依頼。監査証跡 `archive.retry`）。

区切りの検査（`edc_archive_markers`）: 抽出時点が依頼の後で現在より前、アクセスログの区切り = 抽出時点 − 10 分、監査証跡の末尾の連番が依頼の時点の連番以上で今の末尾以下、入力に使う版が今の版。

アクセスログを 10 分前で区切る理由: アクセスログには連番がなく、記録時刻（`occurred_at`）の後にコミットされる行がありうる。10 分の余裕を置き、区切りの後の行は追補に入れる。区切りの前に遅れてコミットされた行があれば、削除の開始の照合（9.2）で不一致になり、削除は進まない。

### 7.2 ファイルの構成

S3 の `archive` バケット（Object Lock・コンプライアンスモード、SSE-KMS）の `archive/<試験 OID>/<アーカイブ番号>/` に置く。

| フォルダ | ファイル | 内容 | 作るとき |
|---|---|---|---|
| `/` | `manifest.json` | 形式 `edc-archive/1`。アーカイブ番号・試験・区切り・表ごとの `{rows, sha256, file}`・監査証跡の連鎖の `{rows, sha256, file, last_hash}`・ファイルの一覧 `{name, rows, bytes, sha256}`（manifest 自身と非盲検の部分・追補を除く）。（続きは表の下） | 作成 |
| `tools/` | `verify_archive.py` | 独立した検証ツール（7.4） | 作成 |
| `db/` | `<表>.jsonl`・`users.jsonl` | data・log・record の表（盲検の部分）。1 行 = 1 レコード。`users.jsonl` は利用者の一覧（決定 22。`id`・`kind`・`login`・`name_ja`・`name_en`。区切りまでの監査証跡・アクセスログの操作者と、付与の対象者・付与した人・取り消した人） | 作成 |
| `audit/` | `audit_chain.tsv` | 監査証跡の連鎖。1 行 = hash の 16 進 TAB canonical（DS-01 7.7 と同じ） | 作成 |
| `data/` | DS-12 の `data` の出力（CSV の横持ち、SAS の読込プログラム。縦持ち・ODM-XML・XPORT は 2026-12-14 にやめた） | 人が読める形と解析用の形 | 作成 |
| `crf/` | `crf_blank.pdf`・`acrf.pdf` | CRF 見本・aCRF（DS-12 11 章） | 作成 |
| `casebooks/` | `<施設コード>.zip` | 症例ごとの PDF（フォームの値・変更の履歴・クエリ・署名）を施設ごとに zip（決定 3）。並べ方・中身・日時は決定 32（16-3。16-2 はフォームの値だけの簡易な形だった。決定 29）。変更の履歴・クエリ・署名の行は `archive_casebook_*_rows`（作成と同じトランザクション） | 作成 |
| `documents/` | プロトコル原本など | `protocol_documents` の件数以上。名前は `<ID>_<種類>_<プロトコルの版>.<拡張子>`（ASCII。原本の名前・SHA-256・取り下げの有無は manifest の `documents`） | 作成 |
| `rand_simulations/` | `<番号>_<割付>.html` | 割付のシミュレーションの報告（DS-09 11.3。完了したものすべて。実際の群を含まないため盲検の部分）。保存した SHA-256 と照合して置く。番号・割付・版・SHA-256 は manifest の `rand_simulations` | 作成 |
| `db_unblinded/` | `manifest.json`・`<表>.jsonl` | 非盲検の部分（7.6）。形式 `edc-archive-unblinded/1` | 非盲検の部分 |
| `addendum/` | `manifest.json`・`audit_events.jsonl`・`access_logs.jsonl`・`audit_chain.tsv`・`role_assignments.jsonl`・`users.jsonl` | 区切りの後の監査証跡・アクセスログ、付与の最終の状態、削除の時点の利用者の一覧（9.4）。形式 `edc-archive-addendum/1` | DB からの削除 |

<details>
<summary>表の続き（/）</summary>

- **`/`**（内容の続き）: 製品のワーカー（20.2）は、試験名・満了日・文書の一覧（`documents`: ファイル・原本の名前・種類・版・SHA-256・取り下げ）・`data/` の条件（`data`）・症例 PDF の中身と日時のタイムゾーン（`casebooks`）・作った日時・ツールの版も入れる。

</details>

- `archive_finish` が求めるファイル: `manifest.json`・`tools/verify_archive.py`・`crf/crf_blank.pdf`・`crf/acrf.pdf`・`audit/audit_chain.tsv`・盲検の部分の全表の `db/<表>.jsonl`・`db/users.jsonl`・症例のいる施設の `casebooks/<施設>.zip`、`data/` のファイルが 1 つ以上、`documents/` が文書の件数以上（`ARCHIVE_FILES`）。
- ファイルの名前はフォルダを `/` で区切り、`..` を使えない。一覧の名前は重複しない。
- manifest の SHA-256 は `study_archives` と監査証跡に残し、確定の署名の内容にも入れる。

### 7.3 要約値

- 表の要約値 `{rows, sha256}`: 行の文字列（7.1 の 2）を主キー順に並べ、**10,000 行ずつの塊**ごとに「行 + LF」をつないだ UTF-8 の SHA-256 を求め、塊の SHA-256（32 バイト）を順につないだバイト列の SHA-256。行がなければ空のバイト列の SHA-256。
- 監査証跡の連鎖の要約値も、`audit_chain.tsv` の行について同じ計算をする。
- DB の関数（`edc_archive_digest`）と検証ツールが同じ規則で計算する。塊に分けるのは、DB が大きな表をメモリを抑えて計算するため。
- 照合するとき（決定 12）: 作成（`archive_finish`。全表・利用者の一覧・連鎖）、削除の開始（`archive_purge_begin`。data（付与を除く）・log の区切りまで・非盲検の表）、削除の完了（`archive_purge_finish`。切り離した表・区画でない表・非盲検の表、log の区切りの後と付与の最終の状態と利用者の一覧は追補と）。

### 7.4 独立した検証（`tools/verify_archive.py`）

`python verify_archive.py <フォルダ> [--report <結果の JSON>] [--manifest-sha256 <DB の記録>] [--addendum-sha256 <DB に渡す追補の記録>]`。Python の標準ライブラリだけで動き、DB を使わない。

1. manifest のファイルの一覧の各ファイルがあり、バイト数・SHA-256・行数（`.jsonl`・`.tsv`）が一致する。一覧にないファイルがフォルダにない（正確かつ完全なコピー。URS-REC-006）。
2. 表ごとの要約値をファイルから計算し直し、manifest と一致する。
3. 監査証跡の連鎖を 32 バイトの 0 から計算し直し、連番が 1 から抜けなく続き、件数が区切りの連番と、最後の hash が manifest と一致する。
4. 非盲検の部分（`db_unblinded/manifest.json`）があれば 1・2 を同じように。
5. 追補（`addendum/manifest.json`）があれば 1・2 と、連鎖がアーカイブの最後の hash から続き、連番が区切りの次から続き、最後の連番・hash が追補の manifest と一致する。
6. 利用者の一覧（決定 22）: アーカイブ・追補のそれぞれで、監査証跡・アクセスログの操作者と付与の対象者がすべて `users` にある（ログイン ID と氏名をアーカイブだけで結び付けられる）。
7. 1 文字の書き換えを要約値で検出できる（自己検査）。

- 結果 `{tool, tool_version, files_checked, tables_checked, chain_ok, problems, manifest_sha256, addendum_manifest_sha256}`（確かめた `manifest.json`・`addendum/manifest.json` のバイト列の SHA-256。なければ null。決定 24）をワーカーが `archive_record_verification(arc, ok, 結果)` で記録する。合格にできるのは、問題 0 件・連鎖が正しい・全ファイルを確かめたときだけ（`ARCHIVE_VERIFY`）。合格は `verified`、不合格は `failed`（問題を `error` に残す）。監査証跡 `archive.verify`。
- 検証は盲検・非盲検の両方の部分ができた後（`unblinded_at` がある）。ワーカーは S3 からファイルを読み、DB とは別のコンテナで実行する。
- 本書の試作は `ddl/tests/verify_archive.py`（版 0.4。0.2 で 0.1 に 6 を足し、0.3 で標準出力を UTF-8 に固定した（DS-14 8.1。検査の中身は 0.2 と同じ）。0.4 で結果に確かめた manifest の SHA-256 を入れ、`--addendum-sha256` を足した（決定 24））。製品版は `web/lib/archive/verify_archive.py`（版 1.0。2026-12-18、16-2）で、検査の中身は 0.4 と同じ。行の区切りは LF だけにした（行末の CR を除かない。製品のワーカーは LF で書く）。版 1.1（2026-12-23）はファイルを少しずつ読む形で、検査の中身と結果は 1.0 と同じ。ワーカーがアーカイブの `tools/` に置き、置いたフォルダでその写しを `python3 -I` で実行する（20.2）。

### 7.5 Object Lock の保持期限

承認の後のジョブと定期処理が重なったら、先に始めた方だけが行い、後の方は何もせずに終わる（トランザクションの間のロック。廃棄（11.2）も同じ。2026-12-23）。

- 作成のときの保持期限は短くし（19 章 No.5）、確定の後に、アーカイブの全オブジェクトと、その試験の監査証跡の外部保管（DS-01 7.7）のオブジェクトの保持期限を満了日以後へ延ばす。
- ワーカーは延ばした後に `archive_record_object_lock(arc, 保持期限, オブジェクト数, 外部保管のオブジェクト数)` で記録する。保持期限は満了日以後、オブジェクト数はアーカイブ（追補を含む）のファイル数以上（`ARCHIVE_LOCK`）。記録できるのは、確定の後に 1 回と、保存期間の延長（6.4）で満了日が保持期限を越えた後（`ARCHIVE_STATE`）。対象は `archive_object_lock_due()` が返す。監査証跡 `archive.object_lock`（延ばし直しは前の保持期限も）。
- 確定の前に延ばさないのは、再開で無効になるアーカイブを長く残さないため。
- 実装（16-4。決定 35）: 確定の承認のコミットの後に `Archives::ObjectLockJob` を積み、定期処理 `edc:jobs:archives` も `archive_object_lock_due()` から拾う（20.4）。

### 7.6 非盲検の部分（決定 14）

- 盲検の部分が `built` になった後、`edc_unblinded` で接続したワーカーが REPEATABLE READ で `unblinded.archive_unblinded_rows(arc, 表)` を読み（`allocation_arms`・`allocation_list_entries`・`allocation_lists`）、`db_unblinded/` に書く。
- READ COMMITTED の別のトランザクションで `unblinded.archive_unblinded_finish(arc, files, manifest_sha256, digests)` を呼ぶ。ファイルは `db_unblinded/` だけに置き、`db_unblinded/manifest.json` が要る。DB が要約値を計算し直して照合し、`unblinded.archive_parts`（追記のみ）に残し、`study_archives.unblinded_at` を入れる。1 回だけ。
- 監査証跡 `archive.build_unblinded` には表・行・ファイルの数だけを書く（群・要約値を書かない）。
- `edc_app` は `unblinded` スキーマを使えないため、非盲検の部分の行・記録を読めない。
- 盲検の部分とは抽出時点が違うが、終了の後は非盲検の表も書けない（4.3）ため同じ内容になる。

---

## 8. 権限

| 権限 | 範囲 | 内容 |
|---|---|---|
| `study.lifecycle` | 試験（施設を限らない付与） | 終了・再開・確定の申請、アーカイブの作り直し |
| `study.lifecycle_approve` | 試験（同上） | 終了・再開・確定の承認・却下 |
| `archive.manage` | 全体 | アーカイブのダウンロード（非盲検の部分・追補を含む）、廃棄・保存期間の延長の申請、満了前の通知の宛先 |
| `archive.approve` | 全体 | 廃棄・保存期間の延長の承認・却下、満了前の通知の宛先 |

- 申請と承認は別の人（DB が確かめる）。同じ人が両方の権限を持っていても、自分の申請は承認できない。
- 廃棄・延長・ダウンロードを全体の権限にするのは、DB から削除した後は試験のロールと付与が残らない（9.6）ため。
- DS-01 5.1 の権限の一覧に追加する（`config/access/permissions.yml`）。MCP の権限には入れない。

---

## 9. DB からの削除（決定 2・15）

管理タスク（`edc_migrator` で接続し `SET ROLE edc_owner`、経路 system、要求 ID を付ける）だけが行う。`archive_purge_*` はどのアプリのロールにも実行権を与えない。手順は管理タスクの手順書（運用設計書）に定め、実行の記録を残す。管理タスクは `bin/rails edc:archives:purge[試験 OID]`（決定 34。20.4）。

### 9.1 前提（`archive_purge_begin` が確かめる）

- アーカイブが `finalized` で、Object Lock の記録（7.5）があり、保持期限が満了日以後（延長の後は記録し直した後）。
- アーカイブの作成の後に、アーカイブの範囲（区切りの連番）までの監査証跡の連鎖の検証（DS-01 7.6、`audit_verifications`）が合格しており、作成の後に不合格の検証がない（`ARCHIVE_PRECONDITION`）。
- アーカイブの作成の後に、署名の検証（DS-10 4.3、`sig_verifications`）があり、作成の後の検証に不一致がない（`ARCHIVE_PRECONDITION`）。検証の記録は終了の後も毎晩書くため、ふつうは待たずに満たす。不一致があれば QA が調べ、アーカイブを作り直す（`archive_retry`）まで削除しない。
- 監査証跡の外部保管（DS-01 7.7、`audit_exports`）がアーカイブの範囲まで済んでいる。
- 決定を待つ申請がない。

### 9.2 開始（`archive_purge_begin`）

1. 試験のロックを排他で取り、進行中の付与の取り消しが終わるのを待つ（purging の後の取り消しは止まる。4.3）。
2. 照合: 盲検の data の表（全行。付与は完了で追補と照合するため除く）と log の表（区切りまで）をアーカイブの要約値と、非盲検の表を `unblinded.archive_parts` の要約値と照合する。
3. 区画の表を参照する `deviations` を消す（9.7）。
4. `purging` にし、監査証跡 `archive.purge_begin`（照合した表の数・消した件数）。
5. `purging` の間はダウンロードと付与の取り消しができない。

### 9.3 区画の切り離し（`archive_purge_steps`・`archive_purge_detached`）

- `archive_purge_steps(arc)` は、区画の表ごとに切り離す順で 2 つの文を返す: `ALTER TABLE … DETACH PARTITION … CONCURRENTLY`（前回の切り離しが途中で止まっていれば `FINALIZE`）と `SELECT archive_purge_detached(arc, 表)`。監査証跡・アクセスログは `archive_purge_detached` の 1 文だけ（下）。区画の表 9 つで 16 文。
- 管理タスクは 1 文ずつ、トランザクションの外で実行する（`CONCURRENTLY` はトランザクションの中では使えない）。途中で止まったら、もう一度 `archive_purge_steps` を呼べば残りの文だけが返る。
- `archive_purge_detached` は、前の表を切り離し終えていること（参照する側が先）と、区画が切り離されていることを確かめ、区画を `archive` スキーマに移して `<表>_s<試験>_a<アーカイブ>` に名前を変え、外部キーを外す。連鎖は `audit_heads` から続く。
- **監査証跡・アクセスログは、切り離しと新しい空の区画（`edc_attach_partition`）を `archive_purge_detached` の 1 つのトランザクションで行う**（2026-12-23）。書ける区画のない時間がないので、削除の途中も、その試験の記録を書ける。このときだけ、表全体の強いロックを短く取る。待ちは 1 秒までにし（待つ間はほかの試験の書き込みも並ぶ）、取れなければ管理タスクが 5 秒おきに約 10 分やり直す。それでも取れなければ止まり、同じコマンドで続きから進める。

### 9.4 追補

- 管理タスクは、監査証跡・アクセスログを切り離した後に `archive_purge_tail_rows(arc, 種類)` で次の行を読み、`addendum/` に書く。行の形・要約値はアーカイブと同じ。
  - `audit_events`・`access_logs`: 切り離した表のうち区切りの後の行。`audit_chain`: その連鎖。
  - `role_assignments`: 付与の最終の状態（作成の後の取り消しを含む。決定 21）。アーカイブの `db/role_assignments.jsonl` は作成のときの状態のまま。
  - `users`: 削除の時点で試験が参照する利用者の全員（アーカイブの一覧の人と、作成の後に操作した人。氏名はその時点。決定 22）。
- `addendum/manifest.json`（形式 `edc-archive-addendum/1`）: 表ごとの `{rows, sha256, file}`（`audit_events`・`access_logs`・`role_assignments`・`users`）、連鎖の `{rows, sha256, file, first_seq, last_seq, last_hash}`、ファイルの一覧。アーカイブと同じ保存先に、満了日以後の保持期限で置く。
- 追補を置いた後に検証ツールをもう一度実行し（`--manifest-sha256`・`--addendum-sha256`）、アーカイブと追補が続いていることを確かめる。結果は `archive_purge_finish` に渡し、合格でなければ削除しない（9.5。決定 24）。

### 9.5 完了（`archive_purge_finish`）

1 つのトランザクションで次を行う。どれかが合わなければ何も消さない。

1. 区画をすべて切り離して移したこと。
2. 追補の形 `{files, manifest_sha256, digests}`、要るファイル（`addendum/` の 6 つ）、要約値のキー（`audit_events`・`access_logs`・`audit_chain`・`role_assignments`・`users`）（`ARCHIVE_ADDENDUM`・`ARCHIVE_FILES`・`ARCHIVE_DIGESTS`）。
   追補を置いた後の独立した検証の結果（7.4 の形）が合格で、アーカイブと追補の全ファイルを確かめ、このアーカイブと追補の manifest を確かめたもの（`ARCHIVE_VERIFY`。決定 24）。
3. 照合: 切り離した data の表（全行）をアーカイブと、切り離した log の表を区切りまではアーカイブ・その後は追補と、連鎖の区切りの後を追補と、区画でない data の表をアーカイブと（付与は最終の状態を追補と）、利用者の一覧を追補と、非盲検の表を `archive_parts` と。利用者の一覧は共有の表のため、追補を読んだ後に氏名・ログイン ID が変わると一致しない（追補を読み直す。まれ）。
4. 連鎖のつながり: 切り離した監査証跡の最後の連番・hash の次が、DB に残る監査証跡の最初の行（連番が 1 つ後で `prev_hash` が一致）。DB に残る行がなければ `audit_heads` と一致（`ARCHIVE_CHAIN`）。
5. 削除: 切り離した表を消し、`library_forms` のうちこの試験の版を元にしたものの参照を外して元を文字で残し（`source_archived` = `<試験 OID> <版>（<アーカイブ番号>）`）、区画でない表（data・counter）を削除の順に消す。
6. `purged` にし、件数・切れ目の連番と hash・追補・検証の結果（`addendum_verification`・`addendum_verified_at`）を記録し、監査証跡 `archive.purge_finish`。

### 9.6 DB に残るもの

| 残る | 消える |
|---|---|
| 試験（`studies`）、終了等の申請と承認、アーカイブの記録（`study_archives`・`unblinded.archive_parts`）、連鎖の先頭・検証（監査証跡・署名）・外部保管の記録、削除の後の監査証跡・アクセスログ（新しい区画）、共有の表（利用者・ライブラリ。施設は 2026-12-16 から試験ごとに持つ（DS-04 3.1）ため、試験の施設として消える） | 症例・値・クエリ・逸脱・署名・ロック・割付・版・定義のレビュー・リリース・MCP の plan・出力の依頼・文書の記録・**試験のロールと付与**・件数の集計 |

- 削除の後は試験の権限を持つ人がいない。アーカイブの閲覧・廃棄は全体の権限で行う（8 章）。

### 9.7 追記のみの表の削除

追記のみの表（署名・申請など）の削除は、`edc_reject_change` を置き換えて、次のすべてを満たすときだけ許す: 操作者が `edc_owner`、トランザクションの設定 `edc.purge_study` が行の試験と同じ、表が監査証跡・アクセスログ・署名の検証の記録（`audit_*`・`access_logs`・`sig_verifications`）でない。`edc.purge_study` は削除の関数がトランザクションの中でだけ入れ、終わったら空にする。監査証跡・アクセスログは区画ごと切り離すか DB に残すため、行の削除は常に拒否する。

---

## 10. 閲覧（`archive_download`）

1. 画面・人・全体の読み取りの文脈・全体の `archive.manage`（`ARCHIVE_PERMISSION`）。MCP からは読めない。
2. アーカイブの状態が `built`・`verified`・`finalized`・`purged`・`disposing`（`requested`・`failed`・`void`・`purging`・`disposed` は不可。`ARCHIVE_STATE`）。
3. ファイルがアーカイブ・追補・非盲検の部分の一覧にある（`ARCHIVE_FILES`）。
4. アクセスログ `archive_download`（アーカイブ番号・状態・ファイル・非盲検か）を残し、S3 のキー `<保存先>/<ファイル>` を返す。アプリは 5 分の署名付き URL にしてリダイレクトする（DS-12 7.4 と同じ）。
5. 非盲検の部分のファイルは、監査証跡 `archive.download_unblinded` にも残す（19 章 No.4）。

- 全体のアーカイブの画面（16-5、決定 38・40）は、盲検の部分と追補のファイルの一覧（`study_archives.files`・`addendum`）と、非盲検の部分の一覧（`unblinded.archive_parts.files`。非盲検の接続 `edc_unblinded` でアーカイブの ID から読む）を並べ、非盲検には印を付ける。ダウンロードのリンクは `archive.manage` を持つ人に、上の 2 の状態のときだけ出す。

---

## 11. 保存期間の満了前の通知と廃棄

### 11.1 通知（決定 17、URS-REC-003）

- ワーカーが毎日 `archive_due_notices()` を呼ぶ。対象は `finalized`・`purging`・`purged` のアーカイブで、満了日の 180 日前を過ぎて 180 日前の通知をしていないもの（`180`）、30 日前を過ぎて 30 日前の通知をしていないもの（`30`。30 が先に来たら 180 は送らない）。
- `archive.manage`・`archive.approve` を持つ人にメールを送り（本文は試験 OID・アーカイブ番号・満了日と画面へのリンクだけ）、`archive_record_notice(arc, '180' | '30')` で記録する（監査証跡 `archive.retention_notice`）。同じ通知は繰り返さない（`ARCHIVE_NOTICE`）。
- 延長（6.4）の承認で通知の記録を空にし、新しい満了日の 180・30 日前に改めて通知する。
- 通知の記録（監査証跡）は外部保管（DS-01 7.7）にも書く。満了日を過ぎた後に書くオブジェクト（30 日前の通知を満了日の後に送ったとき、廃棄の申請・承認・記録）の保持期限は、今日 + 保存期間にする（過ぎた満了日のままにすると、保持期限のないオブジェクトになるため。2026-12-18、16-5）。

### 11.2 廃棄

1. 申請: 全体の `archive.manage`、全体の読み取りの文脈。試験が archived でアーカイブが `purged`、満了日（日本時間）以後（`RETENTION_NOT_REACHED`）。
2. 承認: 全体の `archive.approve`、申請した人でない、電子署名（6.3）。アーカイブは `disposing`。
3. ワーカーは Object Lock の保持期限（満了日と記録した保持期限の遅いほう）が過ぎたことを確かめ、アーカイブの全オブジェクト（全バージョン）とその試験の監査証跡の外部保管のオブジェクトを S3 から消す。
4. `archive_record_disposal(arc, 消したオブジェクト数, 外部保管のオブジェクト数, 注記)` で記録する。アーカイブと試験は `disposed`。監査証跡 `archive.dispose`。
5. 廃棄の後もDB には試験の記録・申請・承認（署名）・アーカイブの記録（ファイルの一覧とハッシュ）・監査証跡が残り、廃棄の記録になる（URS-REC-003）。ダウンロードと新しい申請はできない。

---

## 12. 監査証跡とアクセスログ

| 操作（`action`） | とき | 主な内容 |
|---|---|---|
| `study.activate` | 入力に使う版ができて active | 版の ID・種類 |
| `study.lifecycle_request` | 申請 | 種類・`payload`・理由 |
| `study.close`・`study.reopen`・`archive.finalize`・`archive.dispose_approve`・`archive.retention_extend` | 承認 | 承認した内容（6.3。延長は前後の満了日）・署名の ID・署名者の氏名・内容の SHA-256・再認証の種類・コメント |
| `study.lifecycle_reject`・`study.lifecycle_withdraw` | 却下・取り下げ | 種類・理由 |
| `archive.retry` | 作り直し | 新しい番号 |
| `archive.build` | 作成の完了 | 区切り・表と行の数・ファイルの数・manifest の SHA-256 |
| `archive.build_unblinded` | 非盲検の部分 | 表・行・ファイルの数だけ |
| `archive.fail` | 失敗 | 元の状態・内容 |
| `archive.verify` | 検証の結果 | 合否・ツールと版・確かめたファイルの数・問題の数 |
| `archive.object_lock` | 保持期限の記録 | 保持期限（延ばし直しは前の保持期限も）・満了日・オブジェクト数 |
| `archive.purge_begin`・`archive.purge_finish` | DB からの削除 | 照合した表の数・消した件数・切り離した表・連鎖の切れ目（連番・hash）・追補の manifest の SHA-256・追補の後の検証（ツール・版・確かめた数）・ライブラリの件数 |
| `archive.download_unblinded` | 非盲検のファイルのダウンロード | ファイル |
| `archive.retention_notice` | 満了前の通知 | 何日前か・満了日 |
| `archive.dispose` | 廃棄の記録 | オブジェクト数・満了日 |

- アクセスログに出来事 `archive_download`（試験の区画）を足す（DS-01 8 章）。
- 管理タスクの切り離しの文（`DETACH`・移動）は監査証跡に書かない（切り離しの間は書けないため）。開始と完了の記録と、`study_archives.purge_detached` に残る。
- 終了の後の付与の取り消し（決定 21）は、DS-01 のとおり監査証跡 `role_assignment.revoke` とアクセスログ `permission_change` に残る。

---

## 13. MCP との対応

- 終了・アーカイブの MCP のツールは作らない（決定 19）。
- 終了の後は、MCP の変更系のツール（plan の適用）も 4.3 のトリガで `STUDY_CLOSED` になる。読み取りは DB から削除するまで、今までの権限のとおりに使える。
- DB から削除した後は、MCP で読める試験のデータはない（試験の付与も残らない）。

---

## 14. 表と関数

`13_archive.sql` で追加・変更します。

| 表・列 | 内容 | RLS | 変更 |
|---|---|---|---|
| `studies` の列（4.2）・状態 `disposed` | 試験の状態と期日 | 既存 | 状態と期日は所有者の関数だけ（トリガ） |
| `edc_archive_tables` | 試験の表の登録（5 章） | なし | マイグレーションだけ |
| `study_lifecycle_requests` | 申請（6 章。種類に `extend` を含む） | 試験 | 関数だけ。決定は 1 回、削除・TRUNCATE は拒否。決定を待つ申請は試験ごとに 1 件（部分一意索引） |
| `study_lifecycle_approvals` | 承認の電子署名 | 試験 | 関数だけ。追記のみ |
| `study_archives` | アーカイブの依頼・作成・検証・確定・削除・通知・延長・廃棄の記録（7〜11 章） | 試験。全体の `archive.manage`・`archive.approve` を持つ人は試験スコープの外の行も読める（ポリシー `archive_global_read`。読むだけ。2026-12-18、16-5） | 所有者の関数だけ。状態の移り方と依頼の列はトリガ、段階ごとの列は検査制約。今のアーカイブは試験ごとに 1 つ。削除・TRUNCATE は拒否 |
| `unblinded.archive_parts` | 非盲検の部分のファイルと要約値 | 試験 | 関数だけ。追記のみ。`edc_unblinded` だけが読める |
| `library_forms.source_archived` | 元の版を DB から削除したときの元の表記（9.5） | 既存 | 削除の関数だけ |
| `access_logs` の出来事 `archive_download` | ダウンロード（10 章） | 既存 | — |

関数:

| 関数 | 経路 | 権限 | 内容 |
|---|---|---|---|
| `study_close_preconditions(試験)` | 画面 | — | 6.1 |
| `study_lifecycle_request(試験, 番号, 種類, 理由[, 新しい満了日])` | 画面 | 8 章 | 6.2・6.4。新しい満了日は延長だけ。申請の ID を返す |
| `study_lifecycle_approve(試験, 申請, 再認証, コメント)` | 画面 | 8 章・別の人 | 6.3。署名の ID を返す |
| `study_lifecycle_reject(試験, 申請, 理由)`・`study_lifecycle_withdraw(試験, 申請)` | 画面 | 8 章・別の人／本人 | 6.3 |
| `archive_retry(試験, 番号)` | 画面 | `study.lifecycle` | 7.1 の 5 |
| `archive_start(アーカイブ)`・`archive_table_rows(アーカイブ, 表, 区切り)` | system・REPEATABLE READ | — | 7.1 |
| `archive_data_subject_rows(アーカイブ)`・`archive_data_item_rows(アーカイブ, フォーム)`・`archive_data_key_open_rows(アーカイブ)` | system・REPEATABLE READ・requested | — | 7.1 の 3（2026-12-18）。`data/` の行。群の行はキーオープンの後だけ |
| `archive_casebook_audit_rows(アーカイブ)`・`archive_casebook_query_rows(アーカイブ)`・`archive_casebook_signature_rows(アーカイブ)` | system・REPEATABLE READ・requested | — | 7.2 の `casebooks/`（決定 32、16-3）。（続きは表の下） |
| `archive_finish(アーカイブ, 区切り, ファイル, manifest の SHA-256, 要約値)` | system・READ COMMITTED | — | 7.1 の 4 |
| `archive_fail(アーカイブ, 内容)` | system | — | 7.1 の 5 |
| `unblinded.archive_unblinded_rows`・`unblinded.archive_unblinded_finish` | system | — | 7.6。`edc_unblinded` だけ |
| `archive_record_verification(アーカイブ, 合否, 結果)` | system | — | 7.4 |
| `archive_record_object_lock(アーカイブ, 保持期限, オブジェクト数, 外部保管の数)` | system | — | 7.5。確定の後に 1 回と、延長の後 |
| `archive_object_lock_due()` | system | — | 7.5・6.4。保持期限を延ばす（記録する）対象 |
| `archive_purge_begin`・`archive_purge_steps`・`archive_purge_detached`・`archive_purge_tail_rows`・`archive_purge_finish` | system | 管理タスク（`edc_owner`）だけ | 9 章。追補の行は監査証跡・アクセスログ・連鎖・付与・利用者の一覧 |
| `archive_download(アーカイブ, ファイル)` | 画面・全体の読み取り | `archive.manage` | 10 章。S3 のキーを返す |
| `archive_due_notices(日付)`・`archive_record_notice(アーカイブ, '180' \| '30')` | system | — | 11.1 |
| `archive_record_disposal(アーカイブ, オブジェクト数, 外部保管の数, 注記)` | system | — | 11.2 |
| `archive_registry_problems()` | — | — | 5 章（0 行であること） |
| `edc_archive_digest` ほか `edc_archive_*`、`edc_retention_extend_problem` | — | — | 部品（要約値・行の文字列・利用者の一覧の行・ファイルの一覧の検査・延長の満了日の検査）。アプリには与えない（`edc_archive_data` は `archive_data_*` の確かめで、アプリに与える） |
| `edc_data_subject_rows`・`edc_data_item_rows`・`edc_data_key_open_rows`（`12_exports.sql`） | — | — | DS-12 の出力と `data/` が共有する行の問い合わせ（2026-12-18）。アプリは症例・値の 2 つを呼べる（RLS の下で読む）。群の行はアプリに与えない（`export_key_open_rows`・`archive_data_key_open_rows` だけが確かめた後に呼ぶ） |
| `edc_query_rows`・`edc_signature_rows`（`12_exports.sql`） | — | — | DS-12 のクエリ・署名の記録の出力と症例 PDF が共有する行の問い合わせ（2026-12-18、16-3）。署名の行はフォームへの署名の Visit・回・フォームも返す（出力の列には入れない） |

<details>
<summary>表の続き（archive_casebook_audit_rows(アーカイブ)）</summary>

- **`archive_casebook_audit_rows(アーカイブ)`**（内容の続き）: 症例に結び付いた監査証跡のすべて（フォームの記録（値・行・フォーム・クエリ・クエリの案・SDV・フォームへの署名）に結び付く行には Visit・回・フォームを付ける。identifiable の値も伏せない）、クエリのすべて（やりとりを含む）、署名のすべて（無効も。フォームへの署名は Visit・回・フォームも）。

</details>

- アプリ（`edc_app`）には新しい表の SELECT と、`archive_purge_*` を除く上の関数の実行を与える。
- 置き換える既存の関数: `edc_reject_change`（9.7）、`library_forms_before_write`（9.5）。足すトリガ: `studies_lifecycle_guard`（確定の後の満了日は延ばすことだけ）、`study_versions_activate_study`、data の表の `<表>_study_open`（4.3。付与の取り消しだけは終了の後も通す）。

---

## 15. エラー

| コード（SQLSTATE） | 意味 | 画面の扱い |
|---|---|---|
| `STUDY_LIFECYCLE`（23514・42501・55000） | setup 以外で作ろうとした、状態を直接変えようとした、ない移り方、確定の後に満了日を短くしようとした | 開発・運用の誤り |
| `STUDY_CLOSED`（55000） | 終了した試験への書き込み・保存期間の変更、アーカイブの作成中・削除の途中の付与の取り消し | 「試験は終了しています」。再開の申請へ（取り消しは「アーカイブの作成中・削除の途中です」。終わった後に取り消す） |
| `LIFECYCLE_KIND`・`LIFECYCLE_REASON`・`LIFECYCLE_NUMBER`（23514） | 種類・理由（コメント）・番号の形 | 入力を直す |
| `LIFECYCLE_NOT_FOUND`（23514） | 申請がない | 一覧を開き直す |
| `LIFECYCLE_CHANNEL`（42501） | 経路が違う（申請・承認・ダウンロードは画面、作成・記録はワーカー） | 通常の権限エラー |
| `LIFECYCLE_PERMISSION`（42501） | 申請・承認の権限がない、取り下げが本人でない | 要る権限を表示 |
| `SOD_VIOLATION`（42501） | 申請した人が承認・却下しようとした | 別の人へ |
| `LIFECYCLE_PENDING`（55000） | 決定を待つ申請がある | その申請を開く |
| `LIFECYCLE_STATE`（55000） | 試験・アーカイブ・申請の状態が合わない | 状態を表示 |
| `LIFECYCLE_PRECONDITION`（55000） | 終了の条件（6.1）を満たさない | 条件の一覧を表示 |
| `RETENTION_NOT_REACHED`（55000） | 満了日・保持期限の前の廃棄 | 満了日を表示 |
| `RETENTION_EXTEND`（23514） | 延長の新しい満了日がない・延長でない申請に付けた・今の満了日か今日より前・終了の承認日から 25 年を超える | 入力を直す（今の満了日と上限を表示） |
| `ARCHIVE_NOT_FOUND`・`ARCHIVE_NUMBER`（23514） | アーカイブがない・番号の形 | — |
| `ARCHIVE_STATE`（55000） | アーカイブの状態が合わない（作り直し・ダウンロード・記録・削除の段階、保持期限が満了日以後なのに記録し直す） | 状態を表示 |
| `ARCHIVE_PERMISSION`（42501） | 全体の `archive.manage` がない | 要る権限を表示 |
| `ARCHIVE_SNAPSHOT`（55000） | 分離レベルが違う（行は REPEATABLE READ、完了は READ COMMITTED） | ワーカーの誤り。運用通知 |
| `ARCHIVE_MARKERS`・`ARCHIVE_TABLE`・`ARCHIVE_FILES`・`ARCHIVE_DIGESTS`・`ARCHIVE_ADDENDUM`（23514） | 区切り・表・ファイルの一覧・要約値・追補の形の誤り、要るファイルがない | ワーカー・管理タスクの誤り。運用通知 |
| `ARCHIVE_DIGEST_MISMATCH`（55000） | 要約値が DB と違う | 失敗として記録し、原因を調べる（削除は進めない） |
| `ARCHIVE_CHAIN`（55000） | 監査証跡の行数・連鎖のつながりが合わない | 同上。連鎖の検証（DS-01 7.6）を行う |
| `ARCHIVE_PRECONDITION`（55000） | 削除の前提（連鎖の検証・署名の検証・外部保管・決定を待つ申請） | 前提を済ませる |
| `ARCHIVE_FAIL`・`ARCHIVE_VERIFY`・`ARCHIVE_LOCK`・`ARCHIVE_DISPOSAL`（23514） | 失敗の内容・検証の結果・保持期限・廃棄の記録の形 | ワーカーの誤り |
| `ARCHIVE_NOTICE`（23514・55000） | 通知の種類が違う・今は対象でない | ワーカーの誤り |

---

## 16. テスト

| 種類 | 内容 | 要求 |
|---|---|---|
| DDL のテスト（`14_archive_test.sql`） | ① 試験の状態（setup で作る、版の展開で active、直接の変更の拒否）② 終了の条件・申請の検査（種類・理由・番号・全体の文脈・経路・権限）・決定を待つ申請・別の人・承認の効果と署名 ③ 終了の後の書き込みの拒否…（全文は表の下） | URS-EXP-007、URS-REC-001〜006、URS-AUD-001・003、URS-EXP-006、URS-ESG-001〜004 |
| 独立した検証（`verify_archive.py`） | テストが書いたアーカイブを、テストの途中（⑦）、追補を置いた後（⑨。結果を `archive_purge_finish` に渡す）、DB から削除した後（追補を含む）の 3 回、DB なしで検証する。利用者の一覧の検査、1 文字の書き換えの検出（自己検査） | URS-REC-001・006 |
| RSpec（ワーカー） | ファイルの書き出し（LF・UTF-8・行の文字列をそのまま）、`data/`（すべての症例・入力中の値・identifiable の値・キーオープンの後の群）、CRF・症例 PDF（施設ごと・全症例。中身はフォームごとの値・変更の履歴・クエリ・署名（無効も）、症例への署名と症例の履歴、日本時間（20.3））・文書、manifest、製品版の検証ツールでの合格と書き換えの検出、失敗と再試行・作り直し（20.2）。S3 のキーと SSE-KMS は AWS の構成のとき | URS-EXP-007、URS-REC-002、URS-REC-006 |
| RSpec（16-4） | 確定の申請の拒否（検証済みのアーカイブがない）と申請できる種類、監査証跡の連鎖の検証（初回の全件・続き・30 日の全件・全体の区画・不一致の記録とメール・削除の途中は飛ばす）、外部保管（続き・書かないとき・オブジェクトと manifest・保持期限・全体の区画・連鎖の確かめ）と独立した検証ツール（合格・書き換え・差し替え・一覧にないファイル）、削除の前提の判定と追補の manifest（20.4） | URS-AUD-003、URS-REC-002・005 |
| 通しのテスト（Playwright） | 終了の承認の後に定期処理（`edc:jobs:archives`）で盲検の部分・非盲検の部分・独立した検証まで進み、画面に検証済みと結果が出る。検証ツールが動かなければ失敗し、作り直せる（20.2）。（続きは表の下） | URS-EXP-007、URS-REC-002・005 |
| RSpec（16-5） | 全体のアーカイブの画面（権限ごとのサイドバーと 403・一覧と詳細の props・試験スコープ（`archives: true`）・入力と状態の断り・作成待ちのダウンロードの拒否・試験の申請を全体の画面で決めないこと）、標準の管理者権限の 2 つ、申請の前の確かめ（DB と同じ規則）と延長の満了日の範囲、申請できる種類と読み直し、廃棄のワーカー（待ち・飛ばす・消して記録・消した後の再実行）と置き場所の削除、満了前の通知の記録とメール（宛先・言語）、外部保管の満了日の後の保持期限（20.5） | URS-REC-002・003・005、URS-USR-009 |
| 結合（UAT の AWS） | Object Lock（コンプライアンスモード）の保持期限の延長、期限の前は消せないこと、廃棄の全バージョンの削除 | URS-REC-005 |
| OQ（DS-14） | 管理タスクの手順書どおりの削除（大きな試験の時間を含む）、通知のメール | URS-REC-003 |

<details>
<summary>表の続き（DDL のテスト（14_archive_test.sql）・通しのテスト（Playwright））</summary>

- **DDL のテスト（`14_archive_test.sql`）**（内容の全文）: ① 試験の状態（setup で作る、版の展開で active、直接の変更の拒否）② 終了の条件・申請の検査（種類・理由・番号・全体の文脈・経路・権限）・決定を待つ申請・別の人・承認の効果と署名 ③ 終了の後の書き込みの拒否（出力の依頼・保存期間・ロール・付与の追加と変更、作成中の取り消し）とアクセスログ ④ 再開・取り下げ・却下・再度の終了・失敗・作り直し ⑤ 作成（分離レベル・経路・開始の戻り値・表・利用者の一覧・区切り・行のファイル・`data/` の行（2026-12-18）・症例 PDF の変更の履歴・クエリ・署名の行（16-3）・完了の検査と照合・記録、作成の後の付与の取り消し）⑥ 非盲検の部分 ⑦ 独立した検証（psql から `verify_archive.py` を実行して結果を記録）⑧ 確定と Object Lock の記録 ⑨ DB からの削除（アプリのロールの拒否・前提・開始の照合・削除の途中の取り消しの拒否・切り離しの順と再開・移動・追補（付与の最終の状態・利用者の一覧を含む）・完了の照合・削除・残るもの・ライブラリ・連鎖）⑩ ダウンロード・全体の権限での読み取り（試験スコープの外のアーカイブの記録だけ読め、申請など他の表と書き込みはできない。2026-12-18）⑪ 満了前の通知と保存期間の延長（申請・承認・Object Lock の延ばし直し・通知のやり直し・短くできない）⑫ 廃棄（廃棄の後の延長の拒否）⑬ 登録の漏れ・要約値の塊・ほかの試験への影響。
- **通しのテスト（Playwright）**（内容の続き）:
  - 確定の申請（種類を選ぶ）と署名の承認、保持期限の記録の後に前提がそろうまで管理タスクが止まること、定期処理の後に管理タスクが削除まで進み、追補が置かれ、もう一度実行しても何もせず、削除の後の検証と外部保管が切れ目の次から続き、画面が開けなくなること（20.4）。
  - 全体のアーカイブの画面で、ファイルのダウンロード（盲検・追補・非盲検。置いたファイルと同じ中身）、延長の申請と承認と保持期限の延ばし直し、満了日を過ぎた後の 30 日前の通知、廃棄の申請と承認とワーカーによる削除と記録（20.5）。

</details>

---

## 17. 要求・規制との対応

| 要求 | この文書 |
|---|---|
| URS-EXP-007（試験終了時のアーカイブ） | 3 章、7 章、決定 3・10 |
| URS-REC-001（真正性・見読性・保存性） | 7.2〜7.4、9.5（照合してから削除）、決定 10・12・13 |
| URS-REC-002（試験ごとの保存期間・最長 25 年） | 4.2、6.4、決定 7・20 |
| URS-REC-003（満了前の通知・承認を経た廃棄・廃棄の記録） | 11 章 |
| URS-REC-004（移行の後も読める） | 決定 10（テキスト）・決定 13（DB なしで検証）・決定 22（ログイン ID と氏名の対応をアーカイブに入れる） |
| URS-USR-007（付与・取り消しの記録） | 4.3、決定 21 |
| URS-REC-005（改ざん防止の領域） | 7.5、11.2 |
| URS-REC-006（正確かつ完全なコピー） | 7.2、7.4 |
| URS-AUD-001・003（監査証跡の保持と改ざん検出） | 7.3、9.4、9.5 の 4、12 章 |
| URS-EXP-006（盲検） | 7.6、10 章 |
| URS-ESG-001〜004（電子署名） | 6.3 |
| Part 11 §11.10(b)（正確かつ完全なコピー） | 7.2、7.4 |
| Part 11 §11.10(c)（記録の保護） | 4.3、7.5、9 章 |
| Part 11 §11.10(e)（監査証跡の保持） | 9.4、9.5、11.2 の 5 |
| Part 11 §11.50・§11.70・§11.200 | 6.3 |
| ER/ES 指針（真正性・見読性・保存性） | 決定 10・12・13 |

---

## 18. 実行結果

2026-12-04、PostgreSQL 17.12（Windows x64、EDB の zip を一時フォルダに展開）で `ddl/tests/run_tests.ps1` を実行し、すべて合格した。決定 20〜22 を反映した後（版 0.2）にもう一度実行し、すべて合格した（下表は版 0.2 の結果）。

| 対象 | 結果 |
|---|---|
| DS-01〜DS-12 のテスト（13_archive.sql を当てる前） | 1,114 件合格（DS-12 の修正で 7 件増。DS-12 18 章） |
| `14_archive_test.sql`（① 〜 ⑬） | 171 件合格（版 0.1 は 139 件。決定 20〜22 で 32 件増） |
| `verify_archive.py`（版 0.2） | テストの途中（⑦）: ファイル 53、表と連鎖 46、利用者の一覧に操作者と付与の対象者 5 人。DB から削除した後（追補を含む）: ファイル 59、表と連鎖 51、追補の利用者の一覧に 6 人。自己検査も合格 |
| 全体 | 1,295 件（検証ツールの出力を含む。版 0.1 は 1,260 件） |
| 監査証跡の連鎖 | 試験 24: アーカイブの 31 件を 0 から、追補の 7 件（32〜38）をアーカイブの最後の hash から計算し直して一致し、DB に残る連鎖は 38 の hash から続く。試験 23 も正しい |
| 並行性（DS-01 11 章） | 合格 |

決定 24（0.4）の後（2026-12-04）: `14_archive_test.sql` は 197 件合格（検証ツールの出力を含む。追補の後の検証の記録で 6 件、検証ツールの 3 回目の実行で 7 件増えた）。`verify_archive.py` 0.4 は、追補を置いた後（⑨）と DB から削除した後の両方でファイル 59、表と連鎖 51。DB のテスト全体は 1,371 件合格（並行性 29 件を含む。施設の移動と Visit ごとの使用終了のテストを含む）。

確かめた主な点:

- ① 試験は setup でだけ作れ、定義の下書きの間は setup、UAT 版の展開で active になり監査証跡に残る。アプリは状態・満了日を直接変えられない。
- ② 未解決のクエリと試験全体のロックが欠けていれば終了を申請できない。active は再開できず、アーカイブがなければ確定できない。種類・理由・番号・全体の文脈・MCP・権限を検査する。クエリを閉じて試験全体をロックすると 9 つの条件を満たし、条件の結果を申請に残す。決定を待つ申請は 1 件。申請した人は承認できず、`study.lifecycle_approve` が要る。承認で closed、満了日 = 承認日（日本時間）+ 保存期間、アーカイブを申請と同じ ULID で依頼し、署名（氏名・意味・内容の SHA-256・再認証）が残る。
- ③ 終了の後は出力の依頼・保存期間の変更・ロールの追加・付与の追加と取り消し以外の変更を拒否し、アクセスログは書ける。アーカイブの作成中（requested）は付与の取り消しも拒否する。
- ④ 再開で active に戻り、作りかけのアーカイブは void、書ける。取り下げは本人だけ、却下は申請した人以外で理由 5 文字以上、状態は変わらない。申請の記録は書き換えられない。再度の終了で新しいアーカイブ。今のアーカイブがあれば作り直せない。失敗の記録はワーカーだけで内容が要る。失敗の後に作り直せる。
- ⑤ 行は REPEATABLE READ・ワーカーだけ。開始は症例のいる施設（01 だけ）と文書の数を返す。盲検の部分の表は data・log・record（件数の集計・連鎖の先頭・非盲検の表は入らない）。区切り（監査証跡は抽出時点の末尾、アクセスログは 10 分前）。完了は READ COMMITTED だけ。区切りの違い・症例 PDF・検証ツール・利用者の一覧の欠け・要約値の欠けと違い（利用者の一覧を含む）・連鎖の違い・行数の違いを拒否し、一致すれば built で区切り・要約値・manifest の SHA-256 を記録する。利用者の一覧は付与の対象者と操作者（arc.dm・arc.pm・arc.crc・arc.none など 5 人）で、ID・種類・ログイン ID・氏名だけ（メールなし）、試験に関わっていない管理者権限だけの人は入らない。作成の後は終了した試験でも付与を取り消せ（有効な権限から消える）、取り消した付与は書き換えられない。
- ⑥ `edc_app` は非盲検の部分の行・記録を読めない。非盲検の部分の前は検証を記録できず、検証の前は確定を申請できない。割付群 2 行。要約値の違い・`db_unblinded/` 以外の置き場所を拒否し、要約値は `archive_parts` に残り、1 回だけ、監査証跡は数だけ。
- ⑦ psql からアーカイブの中の `verify_archive.py` を実行して合格し、結果を記録して verified。結果の形の違い・問題あり・全ファイルを確かめていない結果は合格にできない。
- ⑧ 確定の申請はアーカイブと manifest の SHA-256 を指し、承認で finalized・archived。確定の後は再開できない。保持期限は満了日以後・全ファイル以上で、記録は 1 回（記録の後は延ばし直す対象にならない）。確定の後もダウンロードでき、そのアクセスログは追補に入る。
- ⑨ アプリのロールは削除も切り離しの文の取得もできない。連鎖の検証・署名の検証（2026-12-04 に追加。終了の後も記録できる）・外部保管がなければ始められない。開始で data（付与を除く）・log・非盲検の表を照合し、逸脱 1 件を先に消して purging、その間はダウンロードも付与の取り消しもできない。順の違い・切り離していない区画は移せない。18 文を 1 文だけ実行して止めても残りの 17 文から続けられる。区画 9 つを archive スキーマに移し、監査証跡・アクセスログは空の新しい区画で続く。追補には付与の最終の状態（作成の後に取り消した arc.none の付与を含む）と、削除の時点の利用者の一覧（作成の後にダウンロードした arc.mgr を含む 6 人）が入る。追補の要約値の違い・ファイルの欠け、付与を作成のときの要約値で照合したとき、利用者の一覧をアーカイブの一覧で照合したときは削除しない。完了で照合して削除し、症例・値・クエリ・版・ロールと付与・割付が消え、試験・申請・承認・削除の後の監査証跡が残る。ライブラリは元の版の参照を外して元を文字で残す。DB に残る連鎖は切り離した末尾の hash から続き、非盲検の表からも消え、切り離した表は残らない。
- ⑩ ダウンロードは全体の読み取りの文脈・全体の `archive.manage`・画面だけ。キーを返し、追補・非盲検のファイルも読め、非盲検は監査証跡にも残る。ないファイルは拒否。アクセスログ 3 件。
- ⑪ 満了の 180 日前から `180`、30 日前から `30` が対象。対象でない・値の違う通知は記録できず、同じ通知は繰り返さない。保存期間の延長は、全体の読み取りの文脈・全体の `archive.manage`・新しい満了日（延長だけに付ける）が要り、今の満了日より前・終了の承認日から 25 年を超える日にはできない。申請した人と試験の承認の権限だけの人は承認できず、全体の `archive.approve` の人の承認（署名）で試験とアーカイブの満了日が延び、通知の記録が空になり、前後の満了日が監査証跡に残る。延長の後は Object Lock の延ばし直しの対象になり、保持期限は新しい満了日以後・追補を含む全ファイル以上で記録し直し、前後の保持期限が監査証跡に残る。新しい満了日の 180 日前に改めて通知の対象になる。確定の後の満了日は所有者でも短くできない。
- ⑫ 満了日の前と全体の `archive.manage` がない人は廃棄を申請できない。申請した人と試験の承認の権限だけの人は承認できない。消したオブジェクトの数が要る。廃棄の記録でアーカイブと試験は disposed、試験の記録・申請・承認・監査証跡は DB に残る。廃棄の後はダウンロード・申請（延長を含む）ができず、試験の権限も残っていない。
- ⑬ `study_id` を持つ表はすべて登録にある（漏れ 0）。25,000 行の要約値（3 塊）がテストの別の計算と一致し、行がない表は空のバイト列の SHA-256。ほかの試験（23）は影響を受けない。

テストを書く中で直した点:

- plpgsql で `IF x = CASE … END THEN` が構文の誤りになるため、CASE を括弧で囲んだ。
- 試験の規制区分を `gcp` にすると施設を登録中にする条件（契約の確認・責任医師）が要るため、テストの試験は `non_gcp` にした（2026-12-16 から `non_gcp` も責任医師と実施医療機関の長の許可の確認が要るため、テストに責任医師を足した。DS-04 4.2）。
- そのセッションで最初の署名は ID とパスワード（`REAUTH_REQUIRED`）のため、テストの補助関数で再認証の種類を切り替えた。
- `edc_app` は `audit_heads` を読めないため、区切りの連番は `audit_events` の最大の連番で確かめた。
- 確定の後の 1 回目の保持期限の記録（監査証跡）は DB から削除するときに追補に入るため、延長の後に DB に残る `archive.object_lock` は延ばし直した 1 件だけになる。テストの期待値を 2 件から 1 件に直した。
- 関数が書いた行は同じ文の中からは見えない（文のスナップショット）ため、ダウンロードと監査証跡の確認を別の文に分けた。非盲検の部分の時刻と監査証跡の確認は `edc_app` の別のトランザクションで行った。
- Windows の psql の `\o` は改行を CRLF で書くため、試作の検証ツールは行末の CR を除いてから要約値を計算する（ファイルの SHA-256 は保存したバイト列のまま）。製品のワーカーは LF で書く。
- 時間の経過（満了日）はテストの中で所有者が `retain_until` を書き換えて試した（満了日を短くさせない検査のトリガ `studies_lifecycle_guard` をその間だけ止める）。区切りより前の時刻のアクセスログは `session_replication_role = replica` で入れた（どちらもテストだけ）。

---

## 19. 残る確認事項

| No | 事項 | 案 |
|---|---|---|
| 1 | 保存期間の起算と延長 | **解決（2026-12-04、決定 20）。** 延長だけの手続きを足した（6.4） |
| 2 | 終了の後の付与の取り消し | **解決（2026-12-04、決定 21）。** 取り消しだけは終了の後も許す（4.3） |
| 3 | アーカイブに利用者の一覧を入れるか | **解決（2026-12-04、決定 22）。** `db/users.jsonl` と追補の `users.jsonl` に入れる（7.2、9.4） |
| 4 | 非盲検のファイルのダウンロードの権限 | **決定（ユーザー、2026-12-04。OI-A05）。** 今のまま、全体の `archive.manage` だけで非盲検の部分もダウンロードできる（監査証跡に残す）。試験の終了は最終解析の後で、盲検を守る理由が薄いため |
| 5 | 作成のときの Object Lock の保持期限 | 確定の前（再開で無効になりうる）は短い保持期限で置き、確定の後に延ばす（7.5）。**決定（ユーザー、2026-12-22。運用設計書 `design/operations/operations_design.md` 決定 3・7.2）:** 90 日。無効にしたアーカイブは、期限の後にシステム管理者が消す（手順書 OP-07） |
| 6 | 切り離しの間の監査証跡 | **解決（2026-12-23。OI-B09）。** 切り離しと新しい区画を 1 つのトランザクションで行い、書けない時間をなくした（9.3・20.10）。既定の区画は、あると `DETACH … CONCURRENTLY` が使えないので採らない |
| 7 | 追補の後の検証の記録 | **決定（ユーザー、2026-12-04。OI-A06。決定 24）。** DB に記録する。`archive_purge_finish` の 3 つ目の引数に検証の結果を渡し、合格でこのアーカイブと追補を確かめたものでなければ削除しない。`addendum_verification` と監査証跡に残す（9.4、9.5）。テスト ⑦・⑨ に 6 件足した |
| 8 | 大きな試験の時間 | 要約値の計算は作成・削除の開始・削除の完了で全行を 3 回読む。1 試験 2 億行の目安（基本設計 9 章）では時間がかかる。DS-14 の性能試験で測り、必要なら表ごとに分けて照合する |
| 9 | 13 を当てた後の既存のテスト | `run_tests.ps1` は DS-01〜DS-12 のテストを 13 を当てる前に流す（既存のテストは試験を active で直接作るため）。13 を当てた後の全体の振る舞い（試験を setup で作り、版の展開で active）は OQ（DS-14）で通しで確かめる。**作成済み（2026-12-19、段階 19 の 19-2）。** OQ-SYS-09 を実ブラウザの自動テスト `web/spec/e2e/oq_sys09.spec.ts` にした（試験の作成から検証済みのアーカイブまで。DS-14 4.4） |
| 10 | `data/` の作り方 | **変更（2026-12-18、16-2）。** DS-12 の行の関数の問い合わせを、出力の依頼に結ばない共通の関数（`edc_data_*`）に移し、出力（`export_*_rows`）とアーカイブ（`archive_data_*_rows`）の両方がそれを呼ぶ（7.1 の 3）。`db/` の行から作り直さないので、DS-12 の出力と同じ行・値になる。書き出しは Rails の Exports の部品のまま |

---

## 20. 実装の記録（終了・アーカイブ・DB からの削除）

### 20.1 16-1 終了・再開の申請と承認（2026-12-18）

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 6.1 終了の条件 | `StudyLifecycle::View`（`app/lib/study_lifecycle/view.rb`）が `study_close_preconditions` の 9 行（名前・可否・件数）を画面に渡す。満たさない `study_locked` にはフリーズとロックの画面へ、`no_open_query` にはクエリの画面へのリンク（その画面を見られる人だけ） | — |
| 6.2 申請 | `StudyLifecycle::Requests.request`（`app/services/study_lifecycle/requests.rb`）: 種類は close・reopen だけ（確定は 16-4、廃棄・延長は 16-5）。理由 5〜1000 文字、試験全体の `study.lifecycle`。DB の前に、決定を待つ申請（`LIFECYCLE_PENDING`）・状態（`LIFECYCLE_STATE`）・条件（`LIFECYCLE_PRECONDITION`）を確かめて分かる文を出す。（続きは表の下） | — |
| 6.3 承認・却下・取り下げ | `approve` は試験全体の `study.lifecycle_approve` と、申請した人でないこと・条件（close は 6.1 をすべて）を再認証の前に確かめ、`Identity::Reauthenticate.sign` の中で `study_lifecycle_approve` を呼ぶ。コメントは任意（1000 文字まで）。（続きは表の下） | 申請の後に条件が崩れたら（例: ロックの解除の申請）、承認のボタンを出さずに知らせる。却下と取り下げはできる |
| 8 章 権限 | 申請・承認とも試験全体の付与だけ（`Sites::Visibility.all_sites?`。施設に限った付与では画面も出さない）。サイドバーの「終了とアーカイブ」はどちらかの権限がある人だけ（キーオープンの下） | 決定 26 |
| 決定 27 帯 | `InertiaPages#study_closed_props` が試験の状態（closed・archived・disposed）と日時を共有の props `study_closed` で渡し、`AppLayout` が試験のすべての画面の上に灰色の帯（`study-closed-banner`）を出す。「終了とアーカイブ」の画面を開ける人にはその画面へのリンク（その画面の中では出さない）。非盲検の画面には出さない | — |
| 4.3 終了の後の書き込みの拒否 | `Db::Errors`: 13 のトリガの `STUDY_CLOSED:` に加え、前からの守り（施設・版の下書き・クエリの下書き・クエリ）の「<表>: 試験の状態が closed のため…」も `STUDY_CLOSED` にまとめ、画面に決定 27 の文を出す。アーカイブの作成中・削除の途中の付与の取り消しの拒否は「アーカイブの作成中・DB からの削除の途中は付与を取り消せません。終わった後に取り消してください。」 | — |
| 決定 28 知らせ | `StudyLifecycle::Notice`（`app/lib/study_lifecycle/notice.rb`）と `StudyLifecycleMailer`: 申請で承認できる人（申請した本人を除く）へ、承認・却下で申請した人へ。トランザクションのコミットの後に送る。ホームは `Signatures::HomeCounts` の `lifecycle`（承認待ちの close・reopen・finalize で自分の申請でないもの） | — |
| 画面 | `StudyLifecyclesController`（`/studies/:id/lifecycle`。申請・却下・取り下げは画面の送信、承認は JSON（署名の窓））。画面 `Lifecycle/Index`: 状態の印、条件の一覧（実施中だけ）、決定を待つ申請（理由・コメント・承認・却下・取り下げ）、申請の欄（終了・再開。確かめの窓）、アーカイブの状態（16-1 では「作成待ち」のまま。作るのは 16-2 のワーカー）、履歴（決定した申請 20 件と承認の署名） | — |

<details>
<summary>表の続き（6.2 申請、6.3 承認・却下・取り下げ）</summary>

- **6.2 申請**（実装の続き）:
  - 番号は `lcr_` + ULID。
  - 署名は求めない（6.2 のとおり）。
- **6.3 承認・却下・取り下げ**（実装の続き）:
  - 署名の窓に意味の文（6.3 の表）・保存期間と満了日（承認の日から数えた見込み）・申請の理由を出す。
  - `reject` は理由 5〜1000 文字、`withdraw` は本人だけ。

</details>

- RSpec: `spec/requests/study_lifecycle_spec.rb` 4 件（条件・申請の誤り・権限（施設に限った付与・承認だけの人・両方の権限を持つ人の自分の申請）・メールの宛先とホームの数・却下・取り下げ・誤ったパスワード・承認で終了（満了日・アーカイブの行・メール・署名・監査証跡）・終了の後の施設の追加とロックの解除の申請の拒否の文・付与の取り消しの拒否の文（作成待ち）・再開（アーカイブは無効）、申請の後に条件が崩れたら承認できず取り下げはできる、サイドバーと 403、画面の送信・承認の JSON・帯の props）。
- 画面の部品のテスト（vitest）: `spec/javascript/Lifecycle.test.tsx` 5 件（条件の一覧とリンク、申請の理由の長さと確かめの窓、承認（署名の窓の内容・コメントなし）と却下の理由、自分の申請と条件が崩れたとき、終了した試験の再開・アーカイブ・履歴・誤りの表示）。
- 実ブラウザのテスト（Playwright）: `spec/e2e/lifecycle.spec.ts` 1 件（試験 E2L で、DM がサイドバーから開いて終了を申請し、LEAD_DM が署名して承認 → 帯、施設の追加が「試験は終了しています」で断られる → 再開の申請と承認で帯が消え、アーカイブは無効）。準備は `edc:e2e:prepare` の試験 E2L（施設 41 と試験全体のロック）。
- 守りを 1 つずつわざと外すとテストが失敗すること（48 か所: 申請の状態・種類・理由の長さ・コメントの長さ・承認の権限・試験全体の付与・条件・本人の承認の禁止・決定を待つ申請・取り下げの本人・メールの 3 か所・画面の申請の可否・承認と却下の可否・条件が崩れたときの印・履歴・サイドバー・帯・DB の文の変換・ホームの数・画面の理由の長さ・ボタン・送る種類）を確かめた。

### 20.2 16-2 アーカイブの作成（2026-12-18）

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 7.1 作成（ワーカー） | `Archives::Build`（`app/lib/archives/build.rb`）: 1 件のアーカイブを 3 つの段で進める。（続きは表の下） | 作成のトランザクションに上限 30 分（`statement_timeout`・`idle_in_transaction_session_timeout`。出力と同じ） |
| 7.1 積むとき | `StudyLifecycle::Requests.approve`（終了の承認。DB が作ったアーカイブの行）と `retry_archive`（作り直し）のコミットの後に `Archives::BuildJob`（キュー archives）を積む。取りこぼしは定期処理 `bin/rails edc:jobs:archives`（作成中の requested・built を進める） | — |
| 7.1 の 3 `data/` | `Archives::DataPackage`（`Exports::Package` の子）: DS-12 のデータの出力と同じ形（`csv/wide`・`csv/meta`・SAS の読込プログラム・`README_ja.txt`。zip にしない）を、行を `archive_data_*_rows` から読んで書く。（続きは表の下） | 出力の `Exports::Package` は行の読み方だけをメソッドに分けた（振る舞いは同じ） |
| 7.2 `crf/` | `Archives::CrfPdfs`: 版の詳細の「出力」と同じ画面（`StudyVersions/CrfSample`）の値を作成のトランザクションで読み、コミットの後に `Documents::InertiaDocument`（コントローラの外で Inertia の画面の HTML を作る）と `Documents::Pdf` で `crf_blank.pdf`…（全文は表の下） | `Documents::Pdf.render_each` を足した（1 つのブラウザで順に描く。`render` はそれを 1 件で呼ぶ形にし、振る舞いは同じ） |
| 7.2 `casebooks/` | `Archives::Casebooks`: 決定 29 の簡易な形。症例の情報（状態・登録日・割付日など）と、Visit・フォームごとの値（項目のラベル・OID・値。削除した行は取り消し線、入力中のフォームは状態を見出しに）を並べた A4 の PDF を、症例のいる施設ごとの zip に入れる | 変更の履歴・クエリ・署名は 16-3 |
| 7.2 `documents/` | 試験の文書（`protocol_documents`。取り下げたものも）を原本の置き場所（`FileStore`）から読み、DB の SHA-256 と照合して（違えば失敗）`documents/<ID>_<種類>_<版>.<拡張子>` に置く。原本の名前は manifest の `documents` | — |
| 7.2 置き場所 | `Archives::Store`: `EDC_ARCHIVE_ROOT` か `config.x.archive_root`（開発 `storage/`、テスト `tmp/archive_test`）の下の `archive/<試験 OID>/<番号>/`。置いたファイルは読むだけ（0440） | 本番の S3（Object Lock・SSE-KMS）は AWS の構成で差し替える |
| 7.3 要約値 | `Archives::Digest`（10,000 行ずつの塊。DB・検証ツールと同じ規則） | — |
| 7.4 独立した検証 | 製品版の `web/lib/archive/verify_archive.py`（1.0。試作 0.4 と同じ検査で、行の区切りは LF だけ）をアーカイブの `tools/` に写し、置いたフォルダでその写しを `python3 -I`（`EDC_PYTHON` で変えられる）で実行し、結果を `archive_record_verification` で記録する。Python がない・結果がないときは例外（3 回の後に失敗） | DB とは別のコンテナでの実行は AWS の構成で |
| 7.6 非盲検の部分 | `Archives::Unblinded`: 表の一覧は主の接続で `edc_archive_tables` から読み、非盲検の接続の REPEATABLE READ で行を `db_unblinded/<表>.jsonl` に書き、`db_unblinded/manifest.json`（`edc-archive-unblinded/1`）を置いて、READ COMMITTED で `archive_unblinded_finish` | — |
| 画面 | 「終了とアーカイブ」のアーカイブの欄: 番号・状態・依頼の日時・抽出時点・作成・非盲検の部分・検証の日時・中身（ファイル数と表の行数）・置き場所・manifest の SHA-256・独立した検証（ツールの版と確かめた数）・失敗の内容。作成中（requested・built）は 5 秒ごとに読み直す。失敗・無効のアーカイブは、終了した試験で試験全体の `study.lifecycle` を持つ人に「作り直す」（確かめの窓 → `archive_retry`。番号は `arc_` + ULID） | 完了・失敗のメールは送らない（出力と同じく画面で知らせる） |

<details>
<summary>表の続き（7.1 作成（ワーカー）・7.1 の 3 data/・7.2 crf/）</summary>

- **7.1 作成（ワーカー）**（実装の続き）:
  - requested → 盲検の部分（`Db::Scope.write` の REPEATABLE READ で `archive_start` → 表の行・利用者の一覧・監査証跡の連鎖・`data/`・文書を書き、CRF と症例 PDF の材料を読む → コミット → PDF を描き、検証ツールと manifest を置く → READ COMMITTED の別のトランザクションで `archive_finish`）、built（`unblinded_at` なし）→ 非盲検の部分（`Archives::Unblinded`）、built（両方の後）→ 独立した検証（`Archives::Verify`）。
  - 経路は system、操作者はシステム（`RequestContext.system`）。
  - 段ごとに 3 回までやり直し（盲検の部分は前の試みの残りを消してから）、だめなら `archive_fail`（内容は「作成・非盲検の部分・検証: 例外の名前: 文」）。
  - ほかの処理が先に状態を変えたらやめる。
- **7.1 の 3 `data/`**（実装の続き）:
  - 条件は決定 30・31（すべての施設・入力中の値（`FORMSTAT`）・identifiable の値・UTF-8・日本語のラベル）。
  - 群はキーオープンの後だけ（承認済みの `key_opens` があるとき）。
- **7.2 `crf/`**（実装の全文）:
  - `Archives::CrfPdfs`: 版の詳細の「出力」と同じ画面（`StudyVersions/CrfSample`）の値を作成のトランザクションで読み、コミットの後に `Documents::InertiaDocument`（コントローラの外で Inertia の画面の HTML を作る）と `Documents::Pdf` で `crf_blank.pdf`（CRF 見本）・`acrf.pdf`（CDASH の注釈）を描く。
  - 日本語だけ（決定 31）。

</details>

- DB（`12_exports.sql`・`13_archive.sql`）: データの出力の行の問い合わせを共通の関数 `edc_data_subject_rows`・`edc_data_item_rows`・`edc_data_key_open_rows` に移し（出力の関数はそれを呼ぶ。振る舞いは同じ）、アーカイブの `archive_data_subject_rows`・`archive_data_item_rows`・`archive_data_key_open_rows`（確かめは `edc_archive_data`: REPEATABLE READ・経路 system・requested）を足した。DDL のテスト ⑤ に 8 件（分離レベル・経路・すべての症例・値（identifiable を伏せない・フォームで絞る）・キーオープンの前の群の拒否・共通の群の部品をアプリが呼べない・作成の後は読めない）を足し、DB のテスト全体が合格した。
- RSpec: `spec/requests/archive_build_spec.rb` 5 件（終了の承認でワーカーを積み、盲検の部分のファイル（要るファイル・表・manifest・`data/` のすべての症例と入力中の値と identifiable の値・群なし・症例 PDF・文書の名前と中身・CRF の PDF）を書き、製品版の検証ツールが DB なしで合格とし、書き換え・一覧にないファイル・違う manifest を見つける／キーオープンの後は `data/` に群／作成の失敗を 3 回やり直して記録し、作り直しの権限・新しい番号・ジョブ・作成中の拒否／検証ツールが動かない・文書の SHA-256 の違いは例外／要約値の塊）。完了（READ COMMITTED）は 1 つのトランザクションのテストでは呼べないため、通しのテストで確かめる。`spec/requests/study_lifecycle_spec.rb` に承認でワーカーを積むことを足した（テストのメールの送信ではワーカーを動かさない）。
- 画面の部品のテスト（vitest）: `spec/javascript/Lifecycle.test.tsx` に 2 件（作成中の 5 秒ごとの読み直しと検証済みの結果、失敗の内容と作り直しの確かめの窓）を足して 7 件。
- 実ブラウザのテスト（Playwright）: `spec/e2e/lifecycle.spec.ts` に、承認の後に定期処理（`edc:jobs:archives`、置き場所 `tmp/e2e/archive`）で検証ツールが動かず（`EDC_PYTHON` に無い場所）3 回で失敗 → LEAD_DM には「作り直す」が出ない → DM が作り直す → 定期処理の後に画面が自動で読み直して検証済み、置いたファイル（manifest・検証ツール・CRF・連鎖・利用者の一覧・症例 PDF・`data/`・非盲検の部分）を足して合格。準備の試験 E2L に、患者背景が入力中の症例を 1 例足した。
- 守りを 1 つずつわざと外すとテストが失敗すること（36 か所: 段ごとのやり直しの回数・失敗の内容・作成中だけ進める・ほかの処理が先に進めたらやめる・承認と作り直しでジョブを積む・作り直しの可否（権限・状態）と知らせの文・文書の SHA-256 の照合・行数・連鎖の最後の hash・検証ツールの写し・manifest の SHA-256・入力中の値・キーオープンの群・施設ごとの症例・要約値の塊と行の区切り・検証ツールの例外の 2 つ・検証ツールの SHA-256 と一覧にないファイルと manifest の照合と版・画面の読み直しの状態と間隔と範囲・作り直しのボタンと送り先と確かめの窓・manifest の表示・作成中の文）。を確かめた。初めに外しても通った 7 か所は、3 か所はテストを足して失敗するようにし（ほかの処理が先に進めたとき・検証ツールが結果を書かないとき・バイト数が同じ書き換え）、2 か所は二重の確かめ（作り直しの状態と権限は DB の `archive_retry` が同じ文で拒む）、1 か所は同じ振る舞い（承認でジョブを積むのを終了に限る条件。再開はアーカイブを無効にするので積むものがない）、1 か所は使われない処理だったので外した（ファイルの一覧から manifest を除く処理。一覧を作るときに manifest はまだない。代わりに manifest の SHA-256 の守りを確かめた）。

### 20.3 16-3 症例 PDF の仕上げ（2026-12-18）

2026-12-18 に、決定 32 のとおり作った（フォームごとにまとめる・症例の監査証跡のすべて・クエリと署名もすべて・日本時間）。

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 7.2 `casebooks/` | `Archives::Casebooks`（`app/lib/archives/casebooks.rb`）: 症例ごとに、表紙（試験・アーカイブ番号・抽出時点・「日時はすべて日本時間」の断り）と症例の情報の後、Visit・回・フォームの順…（全文は表の下） | フォームのない Visit（開いただけの割付の Visit など）は見出しを作らず、開いた記録は症例の履歴に出る。表は列の幅を % で決める（長い JSON・SHA-256 で日時の列が潰れないように） |
| 7.2 行 | 作成のトランザクション（REPEATABLE READ）で `archive_casebook_audit_rows`・`archive_casebook_query_rows`・`archive_casebook_signature_rows`（14 章）を読む。（続きは表の下） | 監査証跡は開始（`archive_start`）と同じトランザクションのため、区切り（`audit_through_seq`）までの行（`audit/audit_chain.tsv`）と同じ |
| 7.2 manifest | `casebooks` を `{contents: [values, audit_trail, queries, signatures], time_zone: "Asia/Tokyo", sites}` にした（16-2 の `form: simple` に代えて） | — |

<details>
<summary>表の続き（7.2 casebooks/・7.2 行）</summary>

- **7.2 `casebooks/`**（実装の全文）:
  - `Archives::Casebooks`（`app/lib/archives/casebooks.rb`）: 症例ごとに、表紙（試験・アーカイブ番号・抽出時点・「日時はすべて日本時間」の断り）と症例の情報の後、Visit・回・フォームの順（spec の Visit の順と Visit の中のフォームの順。spec にないものは後ろ）に、値 → 変更の履歴 → クエリ → 署名を続けて置き、最後に「症例への署名」と「症例の履歴（フォームに属さない操作）」を置く。
  - 変更の履歴の列は、番号・日時・操作者（氏名とログイン ID、テスト用の役）・操作（表示の名前と操作のコード。発生源が人でなければ「システム」「AI 支援」、MCP の経路なら「MCP」）・項目（繰り返しのグループは行の番号を前に。症例の履歴では Visit）・変更前・変更後・理由。
  - 値の記録の変更前後は値だけ（未実施・値なしは言葉で）、ほかの操作は JSON のまま。
  - クエリは番号・項目・発生源・状態と閉じ方・チェックの見出しの下に、発行とやりとり（日時・書いた人・種類・本文）の表。
  - 署名は日時・署名者・意味と対象・内容の SHA-256・無効（日時と理由。無効の行は灰色）。
- **7.2 行**（実装の続き）:
  - 変更の履歴は症例に結び付いた監査証跡のすべてで、フォームの記録（値・行・フォーム・クエリ・クエリの案・SDV・フォームへの署名）に結び付く行に Visit・回・フォームを DB が付ける。
  - クエリ・署名の行は DS-12 の出力と同じ問い合わせ（`edc_query_rows`・`edc_signature_rows`）。

</details>

- DB（`12_exports.sql`・`13_archive.sql`）: クエリ・署名の記録の出力の行の問い合わせを共通の関数 `edc_query_rows`・`edc_signature_rows` に移し（出力の関数はそれを呼ぶ。振る舞いは同じ。署名の行はフォームへの署名の Visit・回・フォームも返すが、出力の列には入れない）、`archive_casebook_audit_rows`・`archive_casebook_query_rows`・`archive_casebook_signature_rows` を足した（system・REPEATABLE READ・作成中だけ。`edc_archive_data` で確かめる）。DDL のテスト ⑤ に 6 件（分離レベル・経路、症例に結び付いた監査証跡のすべてと identifiable の値、フォームの記録に結び付く行の Visit・回・フォームと割付の行のフォームなし、閉じたクエリとやりとり、署名のすべて）。
- RSpec: `spec/requests/archive_build_spec.rb` に 1 件（署名の単位がフォーム（DM）の試験で、署名 → クエリの発行と回答 → 理由付きの値の変更（署名が無効になる）→ クエリのクローズ → 署名し直し → 未実施の値と値を消す変更 → 終了の後に、症例 PDF の HTML の Visit・フォームの順、値の変更の行（番号・変更前・変更後・理由）と日本時間の日時、未実施・値なしの言葉、発生源（システム）、クエリのやりとりの表、署名（無効の行と SHA-256）、症例への署名なし、フォームに属さない履歴（登録・割付）、入力中の症例の identifiable の値）を足して 6 件。manifest の `casebooks` の確かめを直した。
- 通しのテスト（Playwright）: `lifecycle.spec.ts`（症例 PDF を含むアーカイブが検証済みまで）と `exports.spec.ts`（クエリ・署名の出力を含む）が変更なしで通る。
- 守りを 1 つずつわざと外すとテストが失敗すること（23 か所: 変更の履歴・クエリ・署名の行を読むこと・Visit とフォームの順（spec の順と Visit の中のフォームの順）・Visit ごとの見出し・症例への署名とフォームに属さない履歴の振り分け・日本時間・値の記録の変更前後（値だけ・未実施・値なし）・無効の署名の印と内容・クエリのやりとりと発行の行・閉じ方・発生源・繰り返しのグループの行の番号・manifest の casebooks・DB の値とフォームの記録と署名の結び付け・署名の行のフォーム）。初めに外しても通った 2 か所（未実施・値なしの言葉）は、未実施の値と値を消す変更をテストに足して失敗するようにした。

### 20.4 16-4 確定の申請と承認・DB からの削除（2026-12-18）

2026-12-18 に、決定 33〜36 のとおり作った。DDL は変えていない（9 章の関数は DS-13 の版 0.1〜0.4 で作り、DDL のテスト ⑧・⑨ で確かめた）。

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 6.2・6.3 確定の申請と承認 | `StudyLifecycle::Requests` の種類に `finalize` を足した。申請は、終了した試験でアーカイブが検証済みのときだけ（`FINALIZE_STATE`。DB の `study_lifecycle_request` も同じことを確かめる）。承認のコミットの後に、確定したアーカイブの `Archives::ObjectLockJob` を積む。（続きは表の下） | 申請できる種類は画面の props `can_request` を種類の配列にした（16-1 は 1 つの文字列） |
| 7.5 Object Lock | `Archives::ObjectLock`（`run`・`run_pending!`）: `archive_object_lock_due()` が返すアーカイブについて、アーカイブの置き場所（`Archives::Store.extend_lock`）とその試験の監査証跡の外部保管…（全文は表の下） | 手元では置いたファイルが読むだけ（0440）のため延ばすものがなく、数えたオブジェクトの数と満了日を記録だけする。S3 の保持期限の延長は AWS の構成のとき |
| 9 章 削除 | `Archives::Purge`（`app/lib/archives/purge.rb`）と `bin/rails edc:archives:purge[試験 OID]`（`lib/tasks/edc_archives.rake`）。（続きは表の下） | 途中で止まったら同じコマンドで続きから（`purging` なら ② を飛ばし残りの切り離しの文から。追補は置き直す）。削除済みなら「削除済みです」と出して何もしない。前提を Ruby でも先に確かめるのは、DB の拒否の文（`ARCHIVE_PRECONDITION`）では揃えるジョブが分からないため |
| 9.1 前提の表示（決定 36） | `Archives::PurgeReadiness.check`（画面と管理タスクで同じ）: 保持期限の記録（満了日以後）、作成の後の連鎖の検証の合格（区切りの連番まで。作成の後の不合格なし）、作成の後の署名の検証（不一致なし）、外部保管（区切りの連番まで）。「終了とアーカイブ」の画面は、確定の後（確定・削除中・削除済み）に、4 つの済み・未と日時（保持期限・外部保管の末尾の連番）、削除の進み具合（開始・切り離した表の数 / 区画の表の数・追補の後の検証・完了・削除した行の数）と状態の文を出す。（続きは表の下） | — |
| DS-01 7.6・7.7 | 監査証跡の毎日の連鎖の検証（`Audit::ChainVerify`、`edc:jobs:audit_verify`）と外部保管（`Audit::ExternalExport`・`Audit::ExternalStore`、`edc:jobs:audit_export`）、製品版の独立した検証ツール `web/lib/audit/audit_verify.py`…（全文は表の下） | 外部保管はその時点の末尾まで書く（前日までに限らない）、`audit.export` と合格の `audit.verify` は書かない（DS-01 7.6・7.7） |

<details>
<summary>表の続き（6.2・6.3 確定の申請と承認、7.5 Object Lock、9 章 削除、9.1 前提の表示（決定 36）、DS-01 7.6・7.7）</summary>

- **6.2・6.3 確定の申請と承認**（実装の続き）:
  - 画面は、終了した試験では申請の欄で「確定」と「再開」から種類を選ぶ（既定なし。選ぶまで送れない。種類ごとの説明を出す）。
  - 承認の署名の窓に、意味・対象（試験・アーカイブ番号）・申請の理由に加えて、抽出時点・manifest の SHA-256・表の要約値の SHA-256・満了日と、DB からの削除の承認を兼ねる旨の注意を出す。
- **7.5 Object Lock**（実装の全文）:
  - `Archives::ObjectLock`（`run`・`run_pending!`）: `archive_object_lock_due()` が返すアーカイブについて、アーカイブの置き場所（`Archives::Store.extend_lock`）とその試験の監査証跡の外部保管（`Audit::ExternalStore.extend_lock`）の保持期限を延ばし、`archive_record_object_lock` で記録する。
  - 定期処理 `edc:jobs:archives` は「保持期限の記録 n 件」も表示する。
- **9 章 削除**（実装の続き）:
  - 接続は `config/database.yml` の `migrator`（edc_migrator。接続の後に `SET ROLE edc_owner`）で、アプリの接続とは別の接続（`Archives::Purge::Connection`）。
  - 文脈（操作者はシステム・経路 system・要求 ID・試験）はセッションの設定にする（切り離しの文はトランザクションの外で 1 文ずつ実行するため）。
  - 段: ① 前提（`Archives::PurgeReadiness` の 4 つと決定を待つ申請。足りなければ「- 前提の名前: bin/rails <ジョブ> の後にもう一度」を出して終了コード 1）② `archive_purge_begin`（照合と開始）③ `archive_purge_steps` の文を 1 文ずつ ④ 追補（`archive_purge_tail_rows` の 5 つを REPEATABLE READ で一時フォルダに書き、`addendum/manifest.json`（`edc-archive-addendum/1`、JCS）を足してアーカイブの置き場所の `addendum/` に置く）⑤ アーカイブの中の検証ツールで `--addendum-sha256` を付けて検証（不合格なら止まる）⑥ `archive_purge_finish`（照合して削除）。
  - 最後に「試験 X（ID n）のデータを DB から削除しました。」。
- **9.1 前提の表示（決定 36）**（実装の続き）: 保持期限の記録を待つ間と削除中は 5 秒ごとに読み直す（検証と外部保管は毎日の処理なので待たない）。
- **DS-01 7.6・7.7**（実装の全文）:
  - 監査証跡の毎日の連鎖の検証（`Audit::ChainVerify`、`edc:jobs:audit_verify`）と外部保管（`Audit::ExternalExport`・`Audit::ExternalStore`、`edc:jobs:audit_export`）、製品版の独立した検証ツール `web/lib/audit/audit_verify.py`（版 1.0）。
  - 詳しくは DS-01 7.6・7.7 の実装の記録。

</details>

- RSpec: `spec/lib/audit_jobs_spec.rb`（8 件。連鎖の検証の初回の全件・続き・30 日の全件・全体の区画とまとめて回すこと・不一致の記録と監査証跡とメール（QA とシステム管理者）・削除の途中の試験を飛ばすこと、外部保管のオブジェクトと manifest と記録・続き・保持期限・独立した検証ツールの合格と、末尾の行の削除・書き換え・差し替え・一覧にないファイルの検出・全体の区画・連鎖が続かない行）、`spec/lib/archives_purge_spec.rb`（3 件。前提の判定と追補の manifest）、`spec/requests/study_lifecycle_spec.rb`（確定の申請の拒否と申請できる種類を 1 件足し、既存の確かめを種類の配列に直した）。アーカイブを検証済みにすること（`archive_finish` は READ COMMITTED の別のトランザクション）と削除（`DETACH … CONCURRENTLY`・別の接続）は、1 つのトランザクションのテストでは動かせないため、確定の承認から先は通しのテストで確かめる。
- 画面のテスト（vitest）: `spec/javascript/Lifecycle.test.tsx` に 3 件（種類を選んでからの確定の申請、確定の署名の窓、確定の後の前提と進み具合と読み直し）。
- 通しのテスト（Playwright）: `lifecycle.spec.ts` に 1 件。別の試験 E2P（`edc:e2e:prepare` で E2L と同じ準備）で、終了 → アーカイブ（検証済み）→ DM が「確定」を選んで申請 → LEAD_DM が署名の窓の manifest と表の要約値の SHA-256 を見て承認（アーカイブ済み・確定・帯）→ 前提がそろう前の管理タスクは揃えるジョブの名前を出して止まる → `edc:jobs:archives`（画面が保持期限の記録を読み直す）・`edc:jobs:audit_verify`・署名の検証・`edc:jobs:audit_export` の後に前提が 4 つそろう → 管理タスクが 5 段を進めて削除し、`addendum/manifest.json`（`edc-archive-addendum/1`）が置かれる → もう一度実行しても「削除済み」→ 削除の後の連鎖の検証と外部保管が切れ目の次から続く（不一致・失敗 0）→ 付与が消えたため画面は 404。既存の 1 件は、再開の申請で種類（再開）を選ぶように直した。
- 確定の承認の後にジョブを積むこと（承認のコミットの後の `perform_later`）は、自動のテストでは確かめていない（RSpec は検証済みのアーカイブに届かず、通しのテストのサーバはジョブを動かさない）。同じ記録は定期処理 `edc:jobs:archives` も拾い、通しのテストはそれで確かめる。画面での確かめ（開発の環境はジョブをすぐ動かす）で確かめる。
- 守りを 1 つずつわざと外すとテストが失敗すること（42 か所: 連鎖の検証の全件の間隔と条件・続きの位置・不一致の記録と QA とシステム管理者へのメール・削除の途中を飛ばすこと・全体の区画、外部保管の書くものがないとき・連鎖の確かめ・全体の区画と試験の保持期限・削除の途中を飛ばすこと・manifest の prev_hash、削除の前提の 4 つの判定、追補の manifest（監査証跡の続きの最初の連番・manifest の一覧・表の要約値）、画面の props（確定の後だけ前提を出す・確定は検証済みのときだけ・終了した試験の種類）と申請の状態の確かめ、画面の読み直し（保持期限の記録待ち・削除中）・種類を選ぶまで送れないこと・確定の署名の窓・前提の文と済みの表示、独立した検証ツール（行のハッシュ・オブジェクトの SHA-256・一覧にないファイル・オブジェクトのつながり・行数と最後の連番と最後の hash）、通しのテストで管理タスクの前提の確かめ・削除の後の連鎖の検証と外部保管の切れ目・保持期限の記録）。初めに外しても通った 1 か所（検証ツールの行数・最後の連番・最後の hash の照合）は、末尾の行を消してオブジェクトの SHA-256 だけ合わせ直す書き換え（残った行の連鎖は正しい）をテストに足して失敗するようにした。

### 20.5 16-5 全体のアーカイブの画面（2026-12-18）

2026-12-18 に、決定 37〜40 のとおり作った。延長・廃棄・ダウンロード・通知の DB の関数（6.4・10・11 章）は DS-13 の版 0.1〜0.4 で作り、DDL のテスト ⑩〜⑫ で確かめた。DDL の変更は、全体の権限でアーカイブの記録を読むポリシー 1 つだけ。

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 8 章 権限（決定 37） | `config/access/standard_global_roles.yml` に `ARCHIVE_MGR`（アーカイブの管理。`archive.manage`）と `ARCHIVE_APPROVER`（アーカイブの承認。`archive.approve`）を足した（UAT・本番環境）。開発・本番環境の準備（`edc:dev:seed`・`edc:prodsim:seed`）は `demo.admin` に管理、`demo.lead` に承認を付ける | — |
| 14 章 読み取り | ポリシー `archive_global_read`（`study_archives` の SELECT。全体の `archive.manage` か `archive.approve` を持つ人は試験スコープの外の行も読める）。（続きは表の下） | DB から削除した後は試験のロールと付与が残らない（9.6）ため、試験スコープは付与ではなくアーカイブの記録から求める。申請・承認の記録（`study_lifecycle_requests`）は、試験スコープに入れた試験の分だけ読める |
| 6.4・11.2 申請と承認（決定 38） | `Archives::Requests`（`app/services/archives/requests.rb`）: 延長・廃棄の申請（`study_lifecycle_request` に新しい満了日を渡す）、承認（電子署名。`study_lifecycle_approve`）・却下・取り下げ。（続きは表の下） | 延長の満了日の範囲の断りは、範囲（今の満了日と今日の遅いほうの翌日〜終了の承認日 + 25 年）を文に入れる。（続きは表の下） |
| 全体のアーカイブの画面（決定 38） | `Admin::ArchivesController`・`Archives::GlobalView`・`pages/Admin/Archives/Index.tsx`・`Show.tsx`。サイドバーの共通の欄の「アーカイブ」（2 つの権限のどちらかを持つ人だけ）。（続きは表の下） | 廃棄の申請は、満了日（日本時間）以後で DB から削除した後だけ種類に出す |
| 10 章 ダウンロード（決定 40） | `GET /admin/archives/:番号/files/*名前`。`archive_download` が状態・権限・ファイルの一覧を確かめてキーを返し（アクセスログ。非盲検は監査証跡も）、手元は `Archives::Store.path` が形を確かめたファイルを返す | 本番は 5 分の署名付き URL へのリダイレクト（AWS の構成のとき） |
| 11.1 通知 | `Archives::Notices.run!`（定期処理 `edc:jobs:archives` で毎日）: `archive_due_notices()` のアーカイブごとに `archive_record_notice` で記録し、`ArchiveMailer.due` を両方の権限を持つ人に送る。定期処理は「満了前の通知 n 通」を表示する | 外部保管の満了日の後の保持期限を直した（11.1 の最後） |
| 11.2 廃棄（決定 39） | `Archives::Dispose`（`run`・`run_pending!`）と `Archives::DisposeJob`。保持期限の前は待ち（定期処理が翌日以後に拾う）、同じアーカイブを 2 つの処理が同時に消さないよう advisory lock を取る。（続きは表の下） | 消した後に記録できず再実行したとき（消すものが残っていない）は、記録のファイルの数を消した数として注記を付けて記録する。手元は置いたファイルを消すだけ、本番は S3 の全バージョンの削除（AWS の構成のとき） |

<details>
<summary>表の続き（14 章 読み取り、6.4・11.2 申請と承認（決定 38）、全体のアーカイブの画面（決定 38）、11.2 廃棄（決定 39））</summary>

- **14 章 読み取り**（実装の続き）: アプリは `Db::Scope` の `archives: true`（この画面だけ）で、全体の権限を持つ人の試験スコープにアーカイブのある試験を足し、全体の読み取りを入れる（DB の関数が全体の文脈と試験スコープを求めるため）。
- **6.4・11.2 申請と承認（決定 38）**（実装の続き）:
  - 申請の前に DB と同じ規則（今のアーカイブ・決定を待つ申請・状態・満了日・延長の満了日の範囲）を確かめ、画面の文で断る。
  - 承認のコミットの後に、延長は `Archives::ObjectLockJob`（保持期限の延ばし直し。7.5）、廃棄は `Archives::DisposeJob` を積む。
  - メールは、申請で承認の権限を持つ人（申請した人を除く）に、決定で申請した人に送る（本文は試験・番号・種類と画面へのリンクだけ）。
- **6.4・11.2 申請と承認（決定 38）**（設計との違い・補足の続き）:
  - 試験の「終了とアーカイブ」の画面は、決定を待つ延長・廃棄の申請を見せるだけで決めない（「全体のアーカイブの画面で決めます」）。
  - 全体の画面も、試験の種類（終了・再開・確定）の申請は決めない。
- **全体のアーカイブの画面（決定 38）**（実装の続き）:
  - 一覧: 試験（OID・名前・状態）・番号（前のアーカイブには印）・状態・満了日・保持期限・満了前の通知（180・30 日前の日時）・決定を待つ申請。
  - 詳細: 試験とアーカイブの要約、ファイル、申請の欄（延長は新しい満了日（日付の欄に範囲）と理由、廃棄は理由。確かめの窓）、決定の欄（署名の窓に意味・対象・満了日の変更・manifest の SHA-256・申請の理由）、履歴（延長は前後の満了日）。
  - 廃棄中で保持期限が過ぎた後と、延長の承認の後に保持期限が満了日より前の間は 5 秒ごとに読み直す。
- **11.2 廃棄（決定 39）**（実装の続き）:
  - アーカイブの置き場所（`Archives::Store.dispose`）と外部保管（`Audit::ExternalStore.dispose`。全体の区画は消さない）を消し、`archive_record_disposal` で記録する。
  - 定期処理は「廃棄 n 件（保持期限の前 m 件）」を表示する。

</details>

- RSpec: `spec/requests/global_archives_spec.rb`（3 件。権限ごとのサイドバーと 403・試験スコープ・一覧と詳細の props・ない番号、申請の入力と状態の断り・作成待ちのダウンロードの拒否・ない申請・権限の断り・試験の申請を全体の画面で決めないこと、試験の画面が全体の申請を決めないこと）、`spec/lib/archives_retention_spec.rb`（9 件。申請の前の確かめ・延長の満了日の範囲、申請できる種類と読み直し、廃棄のワーカーと置き場所の削除、満了前の通知の記録、メールの宛先と言語、外部保管の保持期限）。標準の管理者権限の数を確かめる 3 つの spec を 7 つ（本番環境は 5 つ）に直した。確定・DB からの削除はこのテストの 1 つのトランザクションでは動かせない（20.4）ため、確定より後の通しは通しのテストで確かめる。
- 画面のテスト（vitest）: `spec/javascript/Archives.test.tsx`（7 件。一覧、ファイルとダウンロードのリンク、延長と廃棄の申請、承認・却下・取り下げと試験の申請、廃棄中・廃棄済み・延ばし直しの読み直し、誤りの表示、試験の画面の全体の申請）。
- 通しのテスト（Playwright）: `lifecycle.spec.ts` の確定から削除までの 1 件に続けて、アーカイブの管理（`e2e.armgr`）がサイドバーの「アーカイブ」から一覧と詳細を開き、3 つの部分のファイルを確かめて manifest と非盲検の manifest をダウンロード（置いたファイルと同じ中身）→ 1 年延ばす申請 → アーカイブの承認（`e2e.arapr`。ダウンロードのリンクなし）が署名して承認 → 保持期限の延ばし直しを待つ表示 → 定期処理の後に満了日と保持期限がそろう → 管理タスク `edc:e2e:expire_archive`（テストの DB だけ。満了日と保持期限を昨日にする）の後の定期処理で 30 日前の通知 → 廃棄の申請と承認 → 廃棄中 → 定期処理の後に廃棄済み（消したオブジェクトの数）・ダウンロードのリンクなし・置き場所と外部保管のフォルダがない。通しのテストのサーバと定期処理のアーカイブの置き場所をそろえた（`playwright.config.ts` の `EDC_ARCHIVE_ROOT`）。
- 延長・廃棄の承認の後にジョブを積むこと（承認のコミットの後の `perform_later`）は、自動のテストでは確かめていない（20.4 と同じ。RSpec は確定したアーカイブに届かず、通しのテストのサーバはジョブを動かさない）。同じ記録は定期処理 `edc:jobs:archives` も拾い、通しのテストはそれで確かめる。
- 守りを 1 つずつわざと外すとテストが失敗すること（40 か所: 試験スコープ（全体の読み取り・アーカイブの試験を足すこと・この画面だけ・権限の判定）とサイドバー、申請の前の確かめ（今のアーカイブ・決定を待つ申請・試験とアーカイブの状態・満了日の当日・延長の満了日の範囲の 3 つ・種類ごとの状態）、画面の値（申請できる種類・読み直し・ダウンロードのリンクの権限と状態・非盲検の部分）、廃棄のワーカー（保持期限の当日と待つこと・鍵・外部保管・消した後の再実行の数と注記）と置き場所（全体の区画・名前の形）、通知（記録・宛先の 2 つ）、外部保管の保持期限、試験の画面が全体の申請を決めないこと、画面（延長の満了日・非盲検の印・読み直し・試験の申請・一覧の申請の印・試験の画面の文））。初めに外しても通った 2 か所（申請と種類で試験の状態を見ること）は、アーカイブの状態は合うが試験が終了のままの例をテストに足して失敗するようにした。

### 20.6 症例 PDF の署名の意味の文言（2026-12-19。OQ-SIG-03 で見つけた）

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 7.2 `casebooks/` | 署名の表の「意味」を、画面・署名のダイアログと同じ DB の文言（`edc_sig_meaning_text` の日本語。`Signatures::Settings.meaning_text`）にした。前は症例 PDF だけの短い言い方（`responsibility` は「責任（内容を確認した）」）で、画面の文言（「責任: 記録の内容を確認し、責任を持ちます」）と違っていた（§11.50 は、署名の意味を表示・印刷に同じように出すことを求める） | — |

- RSpec: `spec/requests/archive_build_spec.rb` の症例 PDF の例で、署名の行ごとに日時（日本時間）・署名者（氏名とログイン ID）・意味（DB の文言）を確かめる（OQ-SIG-03。DS-14 4.4）。

### 20.7 割付のシミュレーションの報告（2026-12-21。DS-09 決定 24）

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 5 章 | `rand_simulations` を data の表に登録した（`13_archive.sql`。削除の順 37。ほかの表から参照されない）。削除は `edc_reject_change`（削除の処理のときだけ通す） | — |
| 7.2 `rand_simulations/` | `Archives::Package#write_simulations`: 完了したシミュレーションの報告を `FileStore` から読み、DB の SHA-256 と照合して（違えば失敗）`rand_simulations/<番号>_<割付>.html` に置き、manifest の `rand_simulations`…（全文は表の下） | `archive_finish` の求めるファイルには入れていない（件数は manifest と `db/rand_simulations.jsonl` で分かる） |

<details>
<summary>表の続き（7.2 rand_simulations/）</summary>

- **7.2 `rand_simulations/`**（実装の全文）:
  - `Archives::Package#write_simulations`: 完了したシミュレーションの報告を `FileStore` から読み、DB の SHA-256 と照合して（違えば失敗）`rand_simulations/<番号>_<割付>.html` に置き、manifest の `rand_simulations`（ファイル・番号・割付・版・SHA-256）に載せる。
  - 検証ツールはファイルの一覧で確かめる（変えていない）。

</details>

- RSpec: `spec/requests/archive_build_spec.rb` の盲検の部分の例で、報告がファイルと manifest に入り、SHA-256 が DB と同じで、`db/rand_simulations.jsonl` が 1 行であることを確かめる。

### 20.8 少しずつ読んで書く形（2026-12-23。OI-B38）

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 7.1・7.2 表と `data/` | `Archives::LineFile`（表の行・監査証跡の連鎖）と `Archives::DataPackage` が、`Db::Cursor`（DS-12 20.21）で読みながら書く。要約値も書きながら計算する | 非盲検の部分と追補も同じ |
| 7.2 `casebooks/` | 症例 PDF の材料（値・変更の履歴・クエリ・署名）を、作成のトランザクションの中で読みながら、症例ごとに一時のファイル（`Archives::Spool`。圧縮、作ったプロセスの利用者だけが読める）に書く。PDF は 1 症例ずつ取り出して描き、描き終わったら一時のファイルを消す | ワーカーの一時の場所には、アーカイブのファイルと材料の分の空きが要る（DS-14 11.1） |
| 7.3 完了 | 完了のとき DB が要約値を計算し直す文も、上限時間を 30 分に延ばす（盲検・非盲検） | 前は接続の既定の 30 秒で、大きな試験では止まる作りだった |
| 7.4 検証ツール | 1.1。ファイルを少しずつ読む。検査の中身と結果の形は同じ | 前に作ったアーカイブに入っている 1.0 はそのまま使える |

- RSpec: `spec/lib/archives_spool_spec.rb`（2 件）、`archive_build_spec.rb` に完了の上限時間の 1 件。完了と検証までの全体は、通しのテスト（`lifecycle.spec.ts`・`oq_sys09.spec.ts`）。

### 20.9 症例 PDF を並べて描く（2026-12-23。OI-B38）

2026-12-23 の決定で作った。

| 章 | 実装 | 設計との違い・補足 |
|---|---|---|
| 7.2 `casebooks/` | `Documents::PdfPool`（新しい部品）: 症例の HTML を順に作り、複数の Chromium で並べて PDF にする。zip に入れる順は症例の順のまま。先に作るのは並べる数の 2 倍まで | HTML を作る・zip に書くのは 1 つのスレッドだけ |
| 並べる数 | 環境変数 `EDC_ARCHIVE_PDF_WORKERS`（1〜16）。なければ CPU の数（4 まで） | 1 つ増やすごとに Chromium のメモリが約 0.4〜0.5 GB 増える。ワーカーのコンテナの大きさに合わせて決める（AWS の構成のとき） |
| フォント | 1 つのブラウザの中ではページを開いたまま文書をまるごと入れ替え、9.6 MB のフォントを症例ごとに読み直さない。これだけで約 1.7 倍速い | 外につながない・スクリプトを動かさない守りは `Documents::Pdf` と同じ |
| 失敗 | 200 件ごとにブラウザを新しくする。描けなければ新しいブラウザで 1 回だけ描き直し、だめなら段の失敗（7.1 の 5） | 段をやり直すときは、症例 PDF も初めから描く |
| 圧縮 | zip と一時のファイルの圧縮を `Edc::SignalSafeZlib` で守る（DS-12 20.21）。一時のファイルは MessagePack（決まった型の値しか復元しない）で書く | 長い計測で、たまに `buffer error` で落ちて見つけた |

- 前の描き方との比べ: 架空の 300 例で、作成日時とタグの内部の番号のほかは、300 件とも PDF が同じ。
- RSpec: `spec/lib/documents/pdf_pool_spec.rb`（4 件）、`spec/lib/archives_settings_spec.rb`（1 件）。

### 20.10 削除の途中も監査証跡を書けるようにする（2026-12-23。OI-B09）

2026-12-23 の決定で作った。

- 前の形の失敗を手元で再現した: 3 秒の読み取りが 1 つ動いているだけで `DETACH … CONCURRENTLY` がその終わりを待ち、その間のその試験のアクセスログの書き込みは、60 回のうち 34 回が「区画がない」の誤りになった。出力のような長い処理が動いていれば、その間ずっと書けない。
- 新しい形で同じことをすると、60 回とも書けた。待たされた時間は最大 1.0 秒（ロックの待ちの上限）。
- `archive_purge_steps`・`archive_purge_detached`（`13_archive.sql`）と `Archives::Purge.execute_step`。前の版の切り離しが途中（`FINALIZE` 待ち）で止まっていたときは、前と同じ 2 文で続ける。
- テスト: `14_archive_test.sql` の ⑨（16 文、監査証跡・アクセスログの `DETACH` の文がない）、`archives_purge_spec.rb`（やり直しと、止まるときの文）、Playwright の `lifecycle.spec.ts`（確定から削除まで）。

<details>
<summary>改訂履歴（クリックで展開）</summary>

今の版 0.24 はドラフト。日付は、元の文に改訂の日付が書かれているものだけ（ないものは「—」）。

| 版 | 日付 | 内容 |
|---|---|---|
| 0.2 | 2026-12-04 | 2026-12-04 に 19 章 No.1〜3 の採用（決定 20〜22）を反映。 |
| 0.3 | — | 署名の検証の記録 `sig_verifications`（DS-10 決定 9、10）を keep に登録し、DB からの削除の前提に足した（決定 23）。 |
| 0.4 | — | 19 章 No.4・No.7 の決定を反映（決定 24）。 |
| 0.5 | 2026-12-14 | 2026-12-14 に、DS-12 のデータの出力の形式の変更（縦持ち・ODM-XML・XPORT をやめ、SAS の読込プログラムにした）を 7 章のアーカイブの中身に反映した。 |
| 0.6 | 2026-12-15 | 2026-12-15 に、キーオープン（DS-09 決定 21・8.1）の表 `key_opens`・`key_open_signatures` を data の表に足した（`13_archive.sql` の削除の順 36・37。`export_jobs`（33）が参照するため後に消す。先に消す `data_locks`（15）への `key_opens.lock_id` は外部キーにしていない）。 |
| 0.7 | 2026-12-16 | 2026-12-16 に、施設マスタをなくした（DS-04 3.1）ことを 9.6 の表に反映。 |
| 0.8 | 2026-12-18 | 2026-12-18 に、Rails の段階 16 の進め方と画面の決定（決定 25〜28）と、16-1 終了・再開の申請と承認の画面の実装の記録（20.1）を足した。 |
| 0.9 | 2026-12-18 | 同じ日に、16-2 アーカイブの作成の決定（決定 29〜31）・`data/` の行を DB の関数（DS-12 の出力と同じ問い合わせ）から読む変更（7.1 の 3・14 章・19 章 No.10）と、ワーカー・独立した検証ツールの製品版・作り直しの実装の記録（20.2）を足した。 |
| 0.10 | 2026-12-18 | 同じ日に、16-3 症例 PDF の仕上げの決定（決定 32）と、変更の履歴・クエリ・署名の行を DB の関数から読む変更（7.2・14 章）と実装の記録（20.3）を足した。 |
| 0.11 | 2026-12-18 | 同じ日に、16-4 確定の申請と承認・DB からの削除の決定（決定 33〜36）と、確定の承認の後の Object Lock の記録・削除の管理タスク・監査証跡の毎日の検証と外部保管のジョブ（DS-01 7.6・7.7）の実装の記録（20.4）を足した。 |
| 0.12 | 2026-12-18 | 同じ日に、16-5 全体のアーカイブの画面の決定（決定 37〜40）と、全体の権限でアーカイブの記録を読む RLS のポリシー（14 章）・外部保管の満了日の後の保持期限（11.1）・実装の記録（20.5）を足した。 |
| 0.13 | 2026-12-19 | 2026-12-19 に、本人確認待ちの招待（`pending_invitations`。DS-02 9.2）を data の表に足した（削除の順は `change_requests` の前。5 章）。 |
| 0.14 | 2026-12-19 | 同じ日に、教育訓練を EDC の外にした（DS-01 5.2）ため、`training_requirements`・`trainings` を data の表から外した（5 章）。 |
| 0.15 | 2026-12-19 | 同じ日に、19 章 No.9 の通しの確かめを OQ-SYS-09 の実ブラウザの自動テストにした。 |
| 0.16 | — | 症例 PDF の署名の意味を、独自の短い言い方（「責任（内容を確認した）」）から画面と同じ DB の文言にした（OQ-SIG-03 で見つけた。20.6）。 |
| 0.17 | 2026-12-21 | 2026-12-21 に、割付のシミュレーション（DS-09 決定 24・11 章）の表 `rand_simulations` を data の表に足し（`13_archive.sql` の削除の順 37）、報告を盲検の部分の `rand_simulations/` に入れた（5 章・7.2・20.7）。 |
| 0.18 | 2026-12-22 | 2026-12-22 に、冒頭の対応する要求を URS v0.10 にそろえた（段階 26）。 |
| 0.19 | — | 作成のときの Object Lock の保持期限を 90 日と決めた（19 章 No.5）。 |
| 0.20 | — | `export_passwords`（出力の zip のパスワード）を counter の表に足した（5 章）。 |
| 0.21 | — | 作成と削除を、行を少しずつ読んで書く形にした。検証ツールは 1.1（7.4・20.8）。 |
| 0.22 | — | 症例 PDF を複数のブラウザで並べて描く形にした（20.9）。 |
| 0.23 | — | DB からの削除の途中も監査証跡・アクセスログを書けるようにした（9.3・20.10。19 章 No.6 の解決）。 |
| 0.24 | — | 保持期限の記録と廃棄が重なったら、先に始めた方だけが行うようにした（7.5・11.2）。 |

</details>
