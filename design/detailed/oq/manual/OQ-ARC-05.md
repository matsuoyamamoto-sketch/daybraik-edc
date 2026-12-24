# OQ-ARC-05 管理タスクによる DB からの削除（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-ARC-05 確定したアーカイブと照合して、試験のデータを DB から削除する |
| 内容（DS-14 4.4） | 管理タスクの手順書どおりに DB から削除する（照合、区画の切り離し、追補、削除。管理タスクは `bin/rails edc:archives:purge[試験 OID]`。DS-13 決定 34） |
| 合格基準 | 手順書のとおりにでき、照合が 3 回とも一致する（作成のとき・削除の開始・削除の完了。DS-13 7.3）。手順 1〜11 の期待結果をすべて満たす |
| 要求 | URS-REC-001、URS-PRF-003 |
| 対象の版 | リリース候補のタグ〈 〉、イメージのダイジェスト〈 〉、DDL の版〈 〉、環境 UAT、管理タスクの手順書〈文書番号・版〉 |
| 実施者・日時 | 氏名〈 〉（システム管理者）、開始〈 〉、終了〈 〉 |

## 前提

- UAT の架空の試験〈試験 OID〉を終了し、アーカイブが検証済みになり、確定の申請と承認が済んだ（「終了とアーカイブ」の画面で、試験の状態がアーカイブ済み、アーカイブが確定）。OQ-ARC の前のケース（OQ-ARC-01〜03・08 など）で使った試験でよい。
- 実施者が、管理タスクを〈管理タスクの流し方（ECS のタスク・ECS Exec など）〉で流せ、IQ-07 と同じ管理の接続（`edc_migrator`）で `psql` を使える。
- 確認のために、全体のアーカイブの管理（ARCHIVE_MGR）を持つ人〈氏名〉が画面を見る。
- 下の「SQL」を `OQ-ARC-05.sql` として保存した。`psql -X -h 〈エンドポイント〉 -U edc_migrator -d edc -v oid='〈試験 OID〉' -x -f OQ-ARC-05.sql` で流す。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | `OQ-ARC-05.sql` を流す（削除の前） | (1) アーカイブの `status` が `finalized`、`verified_at` があり `build_problems` が 0（1 回目の照合: 作成のとき）。`purge_started_at` が空。(2) 症例・版・ロール・付与の数が 0 でない。(3) 0 | | | |
| 2 | 「終了とアーカイブ」の画面で、DB からの削除の前提を見る | 4 つ（保持期限（Object Lock）の記録、アーカイブの後の監査証跡の連鎖の検証（合格）、アーカイブの後の署名の検証（不一致 0）、アーカイブの範囲までの監査証跡の外部保管）が済みか未かで出る | | | |
| 3 | 前提に未があれば、`bin/rails "edc:archives:purge[〈試験 OID〉]"` を流す（すべて済みなら手順 5 へ） | 「DB からの削除の前提がそろっていません。」と、未の前提ごとに「  - 〈前提の名前〉: bin/rails 〈ジョブ〉 の後にもう一度」が出て、終了コード 1。`OQ-ARC-05.sql` の結果が手順 1 と同じ（何も変わらない） | | | |
| 4 | 出たジョブ（`edc:jobs:archives`・`edc:jobs:audit_verify`・`edc:jobs:sig_verify`・`edc:jobs:audit_export` のうち出たもの）を流し、画面を開き直す | 前提が 4 つとも済みになる | | | |
| 5 | `bin/rails "edc:archives:purge[〈試験 OID〉]"` を流す | 「手順 5 で出る 6 行」（表の下）が順に出て、終了コード 0 | | | |
| 6 | `OQ-ARC-05.sql` を流す | (1) `status` が `purged`、`purge_started_at`・`addendum_verified_at`・`purged_at` がある、`detached_tables` が 9、`addendum_problems` が 0、`addendum_files_checked` が手順 5 の 4 のファイルの数。(2) すべて 0。(3) 0 | | | |
| 7 | 同じコマンドをもう一度流す | 「アーカイブ 〈番号〉 は DB から削除済みです（〈日時〉）。何もしません。」で、終了コード 0 | | | |
| 8 | 確認する人が、全体の「アーカイブ」の画面でそのアーカイブを開く（削除の後は試験の付与が消えるため、「終了とアーカイブ」の画面は開けない） | 「DB から削除した日時」が出て、ファイルの一覧に追補（`addendum/`）のファイルが出る | | | |
| 9 | `bin/rails edc:jobs:audit_verify` を流す | 「監査証跡の連鎖の検証 〈 〉 区画（合格 〈 〉・不一致 0・失敗 0）」（削除の後の連鎖が切れ目の次から続く） | | | |
| 10 | `bin/rails edc:jobs:audit_export` を流す | 「監査証跡の外部保管 〈 〉 区画（書き出したオブジェクト 〈 〉 個・失敗 0。…）」 | | | |
| 11 | 確認する人が、全体のアーカイブの画面で、アーカイブの `manifest.json` と追補の `addendum/manifest.json` をダウンロードする | ダウンロードでき、追補の manifest の形式が `edc-archive-addendum/1` | | | |

**手順 5 で出る 6 行**（1 行目は 2 回目の照合、5 行目は 3 回目の照合）:

```text
1. 照合して開始しました（照合した表 〈 〉 個、先に消した行 〈 〉 件）。
2. 区画を切り離しました（〈 〉 文）。
3. 追補を置きました（監査証跡 〈 〉 行・アクセスログ 〈 〉 行・付与 〈 〉 行・利用者 〈 〉 人）。
4. 追補を置いた後の独立した検証に合格しました（〈ツール〉 〈版〉、ファイル 〈 〉 個）。
5. 照合して削除しました（削除した行 〈 〉 件、監査証跡の切れ目 〈 〉、ライブラリの参照を外したフォーム 〈 〉 個）。
試験 〈試験 OID〉（ID 〈 〉）のデータを DB から削除しました。
```

## SQL（`OQ-ARC-05.sql`）

```sql
-- OQ-ARC-05（DS-14 4.4）。読み取りだけ。psql -X -h 〈エンドポイント〉 -U edc_migrator -d edc -v oid='〈試験 OID〉' -x -f OQ-ARC-05.sql
\set ON_ERROR_STOP on
BEGIN READ ONLY;
SET LOCAL ROLE edc_owner;
-- 管理タスク（edc:archives:purge）と同じく、すべての試験を文脈に入れる（試験の ID を知らなくても OID で引けるように）
SELECT set_config('app.study_ids', '{' || coalesce(string_agg(g::text, ','), '') || '}', true) IS NOT NULL AS context
  FROM generate_series(1, coalesce(pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass), 0)) AS g;

-- (1) 試験とアーカイブ（確定・削除の進み具合と、追補の後の独立した検証）
SELECT s.id AS study_id, s.oid, s.status AS study_status, a.id AS archive_id, a.number, a.status,
       a.verified_at, jsonb_array_length(coalesce(a.verification -> 'problems', '[]')) AS build_problems,
       a.purge_started_at, cardinality(a.purge_detached) AS detached_tables,
       a.addendum_verified_at, jsonb_array_length(coalesce(a.addendum_verification -> 'problems', '[]')) AS addendum_problems,
       a.addendum_verification ->> 'files_checked' AS addendum_files_checked, a.purged_at
  FROM studies s
  JOIN study_archives a ON a.study_id = s.id
 WHERE s.oid = :'oid' AND a.status NOT IN ('failed', 'void')
 ORDER BY a.id DESC
 LIMIT 1;

-- (2) DB に残る試験のデータ（削除の後はすべて 0）
SELECT (SELECT count(*) FROM subjects x JOIN studies s ON s.id = x.study_id WHERE s.oid = :'oid') AS subjects,
       (SELECT count(*) FROM study_versions x JOIN studies s ON s.id = x.study_id WHERE s.oid = :'oid') AS study_versions,
       (SELECT count(*) FROM roles x JOIN studies s ON s.id = x.study_id WHERE s.oid = :'oid') AS roles,
       (SELECT count(*) FROM role_assignments x JOIN studies s ON s.id = x.study_id WHERE s.oid = :'oid') AS role_assignments;

-- (3) archive スキーマに残る切り離した区画（削除の後は 0）
SELECT count(*) AS detached_partitions_left
  FROM pg_tables t, studies s
  JOIN study_archives a ON a.study_id = s.id AND a.status NOT IN ('failed', 'void')
 WHERE s.oid = :'oid' AND t.schemaname = 'archive' AND t.tablename ~ ('_s' || s.id || '_a' || a.id || '$');
ROLLBACK;
```

## 試行（開発の PC。OQ の記録ではない）

- 2026-12-22 に、通しのテストの DB（`edc_e2e`）で SQL を `edc_migrator` から流した。削除の後に廃棄まで進んだ試験 E2P-062158 で (1) `verified_at`・`purge_started_at`・`addendum_verified_at`・`purged_at` があり、`detached_tables` 9・`addendum_problems` 0・`addendum_files_checked` 78、(2) すべて 0、(3) 0。削除の前の試験 E2O-062158（アーカイブは検証済み）で (1) `purge_started_at` が空、(2) 症例 1・版 2・ロール 10・付与 4、(3) 0。
- 終了 → アーカイブ → 確定 → 前提が足りないと止まること → 前提のジョブ → 5 段の削除 → もう一度流すと削除済み → 削除の後の連鎖の検証と外部保管、の通しは、Playwright `lifecycle.spec.ts`（試験 E2P）で確かめている（DS-13 20.4）。UAT では、手元の置き場所の代わりに S3（Object Lock）を使う。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| | `OQ-ARC-05.sql` | | 流した SQL |
| 1 | `OQ-ARC-05_01_sql.txt` | | 削除の前の SQL の出力 |
| 2 | `OQ-ARC-05_02_readiness.png` | | 削除の前提の画面 |
| 3 | `OQ-ARC-05_03_purge.txt` | | 前提が足りないときの出力と終了コード |
| 4 | `OQ-ARC-05_04_jobs.txt` | | 前提のジョブの出力 |
| 5 | `OQ-ARC-05_05_purge.txt` | | 削除の出力と終了コード |
| 6 | `OQ-ARC-05_06_sql.txt` | | 削除の後の SQL の出力 |
| 7 | `OQ-ARC-05_07_purge.txt` | | 2 回目の出力 |
| 8 | `OQ-ARC-05_08_archives.png` | | 全体のアーカイブの画面 |
| 9 | `OQ-ARC-05_09_audit_verify.txt` | | 連鎖の検証の出力 |
| 10 | `OQ-ARC-05_10_audit_export.txt` | | 外部保管の出力 |
| 11 | `OQ-ARC-05_11_manifest.json`・`OQ-ARC-05_11_addendum_manifest.json` | | ダウンロードした manifest |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
