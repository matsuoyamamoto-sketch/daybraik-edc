# OQ-SYS-04 RDS でのロールの権限・RLS・パラメータ（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-SYS-04 UAT の RDS で、アプリのロールに RLS が強制され、ロールの権限とパラメータが設計どおりで、試験間の分離と監査証跡の変更の拒否が効く |
| 内容（DS-14 4.4） | UAT の RDS で、アプリのロールに RLS が強制される（スーパーユーザーでも所有者でもない）。ロールの権限とパラメータが設計どおり。試験間の分離と監査証跡の変更の拒否を、RDS でも確かめる（決定 12） |
| 合格基準 | 手順 1〜8 の期待結果をすべて満たす（設計どおり） |
| 要求 | URS-SEC-006、URS-AUD-003、URS-REG-002 |
| 対象の版 | リリース候補のタグ〈 〉、DDL の版〈 〉（IQ-05）、環境 UAT、RDS のインスタンス〈 〉、パラメータグループ〈 〉 |
| 実施者・日時 | 氏名〈 〉、開始〈 〉、終了〈 〉 |

## 前提

- IQ-05 と IQ-07 が合格した。
- UAT に、行のある架空の試験が 2 つある: 試験 A〈試験 OID・ID〉、試験 B〈試験 OID・ID〉（ID は「試験の設定」か `SELECT id, oid FROM studies` で調べる）。
- 実施者が、管理の接続（`edc_migrator`。IQ-07 と同じ）と、アプリの接続（`edc_app`。資格情報は〈Secrets Manager のシークレットの名前〉）で `psql` を使える（`sslmode=verify-full`、RDS の CA の証明書〈 〉）。
- 下の 2 つの SQL を `OQ-SYS-04_a.sql`・`OQ-SYS-04_b.sql` として保存した。その 2 は書き込みが拒否されることを確かめる文を含み、どれも `ROLLBACK` で終える（DB を変えない）。
- 設計の要点（DS-01 4.1・5 章・7 章）: `edc_owner`（ログインなし。表の所有者）、`edc_migrator`（`edc_owner` のメンバー）、`edc_app`・`edc_unblinded`（アプリ）、`edc_queue`（ジョブのキューだけ。2026-12-23 に足した）。5 つとも NOSUPERUSER・NOBYPASSRLS。`rds_superuser` の操作は pgaudit で CloudWatch Logs に残る。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | `psql "host=〈エンドポイント〉 dbname=edc user=edc_migrator sslmode=verify-full sslrootcert=〈 〉" -X -f OQ-SYS-04_a.sql > OQ-SYS-04_01_a.txt 2>&1` | 下の (1)〜(5) のとおり | | | |
| 2 | (1) ロールの属性を見る | 5 つとも `rolsuper` f・`rolbypassrls` f・`rolcreaterole` f・`rolcreatedb` f。`edc_owner` の `rolcanlogin` が f、ほかの 4 つが t | | | |
| 3 | (2) ロールの付与を見る | `edc_migrator` が `edc_owner` のメンバー（`set_option` t）。そのほかは、ロールを作った利用者〈RDS のマスターユーザー〉が各ロールの admin（`inherit_option` f・`set_option` f・`admin_option` t。PostgreSQL 16 からの自動の付与）だけ。`edc_app`・`edc_unblinded` がメンバーの行がない（開発の PC にある `edc_unblinded`→`edc_app` などの付与がない） | | | |
| 4 | (3) RLS の例外を見る | 出る表は `public.audit_heads`・`public.export_passwords`・`public.protocol_download_tokens`・`public.subject_counters` の 4 つだけで、どれも `app_privileges` が空（関数からだけ使う表。DS-01 5 章） | | | |
| 5 | (4)・(5) 監査証跡と非盲検の表の権限、パラメータを見る | 「手順 5 の期待結果」（表の下）のとおり | | | |
| 6 | 「手順 6 のコマンド」（表の下）を流し、(6)・(7) を見る | (6) `study_b`・`roles_b`・`audit_b` が 0、`study_a` が 1、`audit_a` が 1 以上（試験 A の文脈で B が見えない）。(7) `studies_without_context` が 0 | | | |
| 7 | (8) を見る | UPDATE と DELETE がどちらも `ERROR:  permission denied for table audit_events` | | | |
| 8 | (9) を見る | `ERROR:  permission denied for schema unblinded` | | | |

**手順 5 の期待結果:**

- `audit_events` は `edc_app`・`edc_unblinded` とも SELECT だけ（INSERT・UPDATE・DELETE が f）
- `unblinded.allocation_arms` は `edc_app` がすべて f、`edc_unblinded` が SELECT だけ
- `rds.force_ssl` が 1、`ssl_min_protocol_version` が TLSv1.2
- `shared_preload_libraries` に `pgaudit`、`pgaudit.log`・`pgaudit.role` が〈パラメータグループの値〉
- `TimeZone` が UTC

**手順 6 のコマンド:**

```sh
psql "host=〈エンドポイント〉 dbname=edc user=edc_app sslmode=verify-full sslrootcert=〈 〉" -X -v a=〈A の ID〉 -v b=〈B の ID〉 -f OQ-SYS-04_b.sql > OQ-SYS-04_06_b.txt 2>&1
```

## SQL その 1（`OQ-SYS-04_a.sql`）

```sql
-- OQ-SYS-04（DS-14 4.4）その 1。管理の接続（edc_migrator）で流す。読み取りだけ
\set ON_ERROR_STOP on
BEGIN READ ONLY;
SET LOCAL ROLE edc_owner;
SELECT current_database() AS db, session_user AS who, version();
-- (1) ロールの属性（5 つとも NOSUPERUSER・NOBYPASSRLS。edc_owner はログインできない）
SELECT rolname, rolsuper, rolbypassrls, rolcanlogin, rolcreaterole, rolcreatedb
  FROM pg_roles WHERE rolname IN ('edc_owner', 'edc_migrator', 'edc_app', 'edc_unblinded', 'edc_queue') ORDER BY 1;
-- (2) ロールの付与（edc で始まるロールが関わるもの）
SELECT r.rolname AS granted_role, m.rolname AS member, am.inherit_option, am.set_option, am.admin_option
  FROM pg_auth_members am JOIN pg_roles r ON r.oid = am.roleid JOIN pg_roles m ON m.oid = am.member
 WHERE r.rolname LIKE 'edc%' OR m.rolname LIKE 'edc%' ORDER BY 1, 2;
-- (3) 試験の列（study_id）を持つ表のうち、RLS が有効・強制でない・ポリシーがない・所有者が edc_owner でないもの。
--     アプリのロール（edc_app・edc_unblinded）の権限も出す
SELECT n.nspname || '.' || c.relname AS tbl, c.relrowsecurity AS rls, c.relforcerowsecurity AS forced,
       pg_get_userbyid(c.relowner) AS owner,
       (SELECT count(*) FROM pg_policies p WHERE p.schemaname = n.nspname AND p.tablename = c.relname) AS policies,
       (SELECT string_agg(r || ':' || x, ' ' ORDER BY r, x) FROM unnest(ARRAY['edc_app', 'edc_unblinded']) r,
               unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) x WHERE has_table_privilege(r, c.oid, x)) AS app_privileges
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind IN ('r', 'p') AND n.nspname IN ('public', 'unblinded') AND NOT c.relispartition
   AND EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attname = 'study_id' AND NOT a.attisdropped)
   AND (NOT c.relrowsecurity OR NOT c.relforcerowsecurity OR pg_get_userbyid(c.relowner) <> 'edc_owner'
        OR NOT EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = n.nspname AND p.tablename = c.relname))
 ORDER BY 1;
-- (4) 監査証跡と非盲検の表へのアプリのロールの権限
SELECT t AS tbl, r AS role, has_table_privilege(r, t, 'SELECT') AS sel, has_table_privilege(r, t, 'INSERT') AS ins,
       has_table_privilege(r, t, 'UPDATE') AS upd, has_table_privilege(r, t, 'DELETE') AS del
  FROM unnest(ARRAY['public.audit_events', 'unblinded.allocation_arms']) t, unnest(ARRAY['edc_app', 'edc_unblinded']) r
 ORDER BY 1, 2;
-- (5) パラメータ（その環境にない名前は出ない）
SELECT name, setting FROM pg_settings
 WHERE name IN ('ssl', 'ssl_min_protocol_version', 'rds.force_ssl', 'shared_preload_libraries', 'pgaudit.log', 'pgaudit.role', 'TimeZone')
 ORDER BY 1;
ROLLBACK;
```

## SQL その 2（`OQ-SYS-04_b.sql`）

```sql
-- OQ-SYS-04（DS-14 4.4）その 2。アプリのロール（edc_app）で流す。-v a=〈試験 A の ID〉 -v b=〈試験 B の ID〉。書き込みは拒否されることだけを確かめ、ROLLBACK で終える
\set ON_ERROR_STOP off
-- (6) 試験 A の文脈で、試験 B の行が見えない（B の行は 0、A の行は 1 以上）
BEGIN READ ONLY;
SELECT set_config('app.study_ids', '{' || :a || '}', true) IS NOT NULL AS ctx;
SELECT (SELECT count(*) FROM studies WHERE id = :b) AS study_b, (SELECT count(*) FROM roles WHERE study_id = :b) AS roles_b,
       (SELECT count(*) FROM audit_events WHERE study_id = :b) AS audit_b,
       (SELECT count(*) FROM studies WHERE id = :a) AS study_a, (SELECT count(*) FROM audit_events WHERE study_id = :a) AS audit_a;
ROLLBACK;
-- (7) 文脈がないと、どの試験の行も見えない
BEGIN READ ONLY;
SELECT count(*) AS studies_without_context FROM studies;
ROLLBACK;
-- (8) 監査証跡の変更・削除は拒否される（permission denied）
BEGIN;
SELECT set_config('app.study_ids', '{' || :a || '}', true) IS NOT NULL AS ctx;
UPDATE audit_events SET action = action WHERE study_id = :a;
ROLLBACK;
BEGIN;
SELECT set_config('app.study_ids', '{' || :a || '}', true) IS NOT NULL AS ctx;
DELETE FROM audit_events WHERE study_id = :a;
ROLLBACK;
-- (9) 非盲検のスキーマは読めない（permission denied）
BEGIN READ ONLY;
SELECT count(*) FROM unblinded.allocation_arms;
ROLLBACK;
```

## 試行（開発の PC。OQ の記録ではない）

- 2026-12-22 に開発の DB（`edc_development`）で 2 つの SQL を流した。その 1: 4 つのロールとも NOSUPERUSER・NOBYPASSRLS で `edc_owner` はログインなし。付与は `edc_migrator`→`edc_owner` のほかに、開発の PC だけの `〈開発の PC の管理の利用者〉`→`edc_owner` と `edc_unblinded`→`edc_app` が出た（UAT・本番にはない付与。手順 3 の期待結果で「ない」とする）。RLS の例外は `audit_heads`・`protocol_download_tokens`・`subject_counters` の 3 つで、どれもアプリのロールの権限なし。`audit_events` は 2 つのアプリのロールとも SELECT だけ、`unblinded.allocation_arms` は `edc_app` が権限なし・`edc_unblinded` が SELECT だけ。手元は `TimeZone` が UTC・`ssl` が on（`rds.force_ssl` と pgaudit は RDS だけ）。その 2: 試験 A の文脈で B の行が 0（A は試験 1・監査証跡 90 行）、文脈なしで 0、UPDATE・DELETE が `permission denied for table audit_events`、非盲検が `permission denied for schema unblinded`。
- 同じ日の後で `export_passwords`（出力の zip のパスワード。DS-12 7.7）を足したので、手順 4 の期待結果を 4 つにした。
- 手元の DB はスーパーユーザーがロールを作るため、手順 3 のマスターユーザーの admin の付与は出ない。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| | `OQ-SYS-04_a.sql`・`OQ-SYS-04_b.sql` | | 流した SQL |
| 1〜5 | `OQ-SYS-04_01_a.txt` | | その 1 の出力 |
| 6〜8 | `OQ-SYS-04_06_b.txt` | | その 2 の出力 |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
