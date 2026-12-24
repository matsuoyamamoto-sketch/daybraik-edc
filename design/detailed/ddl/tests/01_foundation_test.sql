-- =====================================================================
-- 01_foundation_test.sql  共通基盤の DDL のテスト（DS-01 11 章 ①〜⑫）
--
-- 実行: 00_bootstrap_roles.sql と 01_foundation.sql を適用した空のデータベース edc に、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。
--       アプリのロール（edc_app）の確認は SET ROLE で行う。
-- 合格: 最後に「結果: すべて合格」と出る。不合格の項目があれば、その時点でエラーで止まる。
-- 注意: テストデータを作るため、本番・UAT のデータベースでは実行しない。
-- =====================================================================
\set ON_ERROR_STOP on
SET client_min_messages = notice;

-- 判定の補助（このセッションだけの関数）
CREATE FUNCTION pg_temp.ok(p_cond boolean, p_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_cond IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'NG  %', p_name;
  END IF;
  RAISE NOTICE 'OK  %', p_name;
END $$;

-- 文の実行が、指定の SQLSTATE で失敗することを確かめる
CREATE FUNCTION pg_temp.fails(p_sql text, p_state text, p_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = p_state THEN
      RAISE NOTICE 'OK  % （% %）', p_name, SQLSTATE, SQLERRM;
      RETURN;
    END IF;
    RAISE EXCEPTION 'NG  % : 期待 % だが % %', p_name, p_state, SQLSTATE, SQLERRM;
  END;
  RAISE EXCEPTION 'NG  % : エラーにならなかった', p_name;
END $$;

-- 文脈（セッション変数）を設定する。p_ids は '{1,2}' の形
CREATE FUNCTION pg_temp.ctx(p_user bigint, p_ids text, p_channel text DEFAULT 'web', p_origin text DEFAULT 'human',
                            p_global text DEFAULT 'off') RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', p_user::text, true),
         set_config('app.study_ids', p_ids, true),
         set_config('app.channel', p_channel, true),
         set_config('app.origin', p_origin, true),
         set_config('app.request_id', 'req_' || lpad(p_user::text, 26, '0'), true),
         set_config('app.mcp_plan_id', '', true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', p_global, true);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.ok(boolean, text), pg_temp.fails(text, text, text),
                          pg_temp.ctx(bigint, text, text, text, text) TO edc_app, edc_owner;

-- ---------------------------------------------------------------------
-- 準備: 試験 1・2、利用者 2〜4、ロール、付与（アプリと同じく edc_app で作る）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(1, '{1,2}', 'system', 'system', 'on');
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years) VALUES
  (1, 'EX-001', '架空試験 1', 'gcp', 'double', 15),
  (2, 'EX-002', '架空試験 2', 'non_gcp', 'open', 10);
SELECT edc_create_study_partitions(1), edc_create_study_partitions(2);
INSERT INTO users (id, login, name_ja, status) VALUES
  (2, 'dm.test', 'DM 試験', 'active'),
  (3, 'cra.test', 'モニター試験', 'active'),
  (4, 'stat.test', '統計 試験', 'active');
INSERT INTO roles (id, study_id, code, name_ja, permissions) VALUES
  (10, 1, 'DM', 'データマネージャー', '{study.read,data.read_ai,query.read,query.draft}'),
  (11, 1, 'MONITOR', 'モニター', '{study.read,query.read}'),
  (20, 2, 'DM', 'データマネージャー', '{study.read,data.read_ai}'),
  (90, NULL, 'ACCOUNT_ADMIN', 'アカウント管理者', '{user.admin}');
INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES
  (2, 1, 10, 1),
  (3, 1, 11, 1),
  (4, 2, 20, 1),
  (4, NULL, 90, 1);
SELECT * FROM audit_append(1, '[{"action":"study.create","target_type":"study","target_id":1,"target_ref":"EX-001","new_value":{"oid":"EX-001"}}]');
SELECT * FROM audit_append(2, '[{"action":"study.create","target_type":"study","target_id":2,"target_ref":"EX-002","new_value":{"oid":"EX-002"}}]');
COMMIT;
RESET ROLE;
SELECT setval(pg_get_serial_sequence('users', 'id'), 100);

\warn '--- ① 試験間の分離（URS-SEC-006）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.ok((SELECT count(*) FROM studies) = 1, '試験スコープ {1} では試験 1 だけ見える');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 2) = 0, '試験 2 の監査証跡は見えない');
SELECT pg_temp.ok((SELECT count(*) FROM roles WHERE study_id = 2) = 0, '試験 2 のロールは見えない');
SELECT pg_temp.ok((SELECT count(*) FROM roles WHERE study_id IS NULL) = 1, '管理者権限は見える');
SELECT pg_temp.fails($$INSERT INTO roles (study_id, code, name_ja) VALUES (2, 'X', 'x')$$, '42501',
                     'スコープ外の試験にロールを作れない');
SELECT pg_temp.fails($$INSERT INTO access_logs (study_id, event, actor_id, channel, request_id)
                       VALUES (2, 'data_read', 2, 'web', 'req_00000000000000000000000002')$$, '42501',
                     'スコープ外の試験にアクセスログを書けない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.fails($$SELECT * FROM audit_append(2, '[{"action":"study.update"}]')$$, '42501',
                     'スコープ外の試験の監査証跡は書けない');
ROLLBACK;
RESET ROLE;

\warn '--- ② 設定漏れは何も見えない側に倒れる（URS-SEC-006）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ok((SELECT count(*) FROM studies) = 0, 'セッション変数なしでは試験が 0 件');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events) = 0, 'セッション変数なしでは監査証跡が 0 件');
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments) = 0, 'セッション変数なしでは付与が 0 件');
SELECT pg_temp.fails($$SELECT * FROM audit_append(1, '[{"action":"study.update"}]')$$, '42501',
                     '文脈なしでは監査証跡を書けない');
ROLLBACK;
RESET ROLE;

\warn '--- ③ 区画の表を直接読めない（URS-SEC-006）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.fails('SELECT count(*) FROM audit_events_s2', '42501', '区画 audit_events_s2 を直接読めない');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.fails('SELECT count(*) FROM audit_events_s1', '42501', 'スコープ内でも区画は直接読めない');
ROLLBACK;
BEGIN;
SELECT pg_temp.fails('SELECT count(*) FROM audit_heads', '42501', '連鎖の先頭（audit_heads）は読めない');
ROLLBACK;
RESET ROLE;

\warn '--- ④ 本人の付与は見え、他人の付与は見えない'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{}');
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE user_id = 2) = 1, '試験スコープが空でも本人の付与は見える');
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE user_id = 3) = 0, '同じ試験の他人の付与は見えない');
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE study_id IS NULL) = 0,
                  '全体の読み取り設定がなければ、他人の管理者権限の付与は見えない');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (2, NULL, 90, 1)$$, '42501',
                     '全体の読み取り設定がなければ管理者権限を付与できない');
SELECT pg_temp.ok((SELECT array_agg(DISTINCT study_id) FROM role_assignments WHERE user_id = 2 AND revoked_at IS NULL)
                  = '{1}'::bigint[], '本人の付与から試験スコープ {1} が求まる');
ROLLBACK;
RESET ROLE;

\warn '--- ⑤ 監査証跡は関数でしか書けない（URS-AUD-003）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.fails($$INSERT INTO audit_events (study_id, seq, occurred_at, tz, actor_id, actor_login, channel, origin,
                       action, request_id, prev_hash, hash)
                       VALUES (1, 999, now(), 'UTC', 2, 'dm.test', 'web', 'human', 'study.update',
                               'req_00000000000000000000000002', decode(repeat('00',32),'hex'), decode(repeat('00',32),'hex'))$$,
                     '42501', 'edc_app は audit_events に直接 INSERT できない');
SELECT pg_temp.fails($$UPDATE audit_events SET reason = 'x' WHERE study_id = 1$$, '42501', 'edc_app は UPDATE できない');
SELECT pg_temp.fails($$DELETE FROM audit_events WHERE study_id = 1$$, '42501', 'edc_app は DELETE できない');
ROLLBACK;
RESET ROLE;

\warn '--- ⑥ UPDATE・DELETE・TRUNCATE はスーパーユーザーでもトリガで拒否（URS-AUD-003）'
SELECT pg_temp.fails($$UPDATE audit_events SET reason = 'x' WHERE study_id = 1 AND seq = 1$$, '42501', 'UPDATE を拒否（親）');
SELECT pg_temp.fails($$UPDATE audit_events_s1 SET reason = 'x' WHERE seq = 1$$, '42501', 'UPDATE を拒否（区画を直接）');
SELECT pg_temp.fails($$DELETE FROM audit_events WHERE study_id = 1$$, '42501', 'DELETE を拒否');
SELECT pg_temp.fails('TRUNCATE audit_events', '42501', 'TRUNCATE を拒否（親）');
SELECT pg_temp.fails('TRUNCATE audit_events_s1', '42501', 'TRUNCATE を拒否（区画を直接）');
SELECT pg_temp.fails('TRUNCATE access_logs_s1', '42501', 'アクセスログの TRUNCATE を拒否');
SELECT pg_temp.fails('TRUNCATE audit_exports', '42501', '外部保管の記録の TRUNCATE を拒否');

\warn '--- ⑦ 連番とハッシュ連鎖（URS-AUD-001）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.ok((SELECT array_agg(out_seq ORDER BY out_seq) FROM audit_append(1,
  '[{"action":"role_assignment.grant","target_type":"role_assignment","target_ref":"EX-001/cra.test/MONITOR","new_value":{"role":"MONITOR"},"reason":"初期設定"},
    {"action":"role_assignment.revoke","target_type":"role_assignment","target_ref":"EX-001/cra.test/MONITOR","old_value":{"role":"MONITOR"},"reason":"担当の交代"},
    {"action":"role.update","target_type":"role","target_id":10,"old_value":{"name_ja":"DM"},"new_value":{"name_ja":"データマネージャー"},"reason":"表記の統一","origin":"system"}]'))
  = '{2,3,4}'::bigint[], '1 回の呼び出しで連番 2・3・4 が振られる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.ok((SELECT array_agg(seq ORDER BY seq) FROM audit_events WHERE study_id = 1) = '{1,2,3,4}'::bigint[],
                  '試験 1 の連番は欠番なし');
SELECT pg_temp.ok((SELECT bool_and(actor_login = 'dm.test' AND channel = 'web' AND tz = 'Asia/Tokyo')
                     FROM audit_events WHERE study_id = 1 AND seq >= 2),
                  '操作者・操作経路・タイムゾーンはセッション変数から入る');
SELECT pg_temp.ok((SELECT origin FROM audit_events WHERE study_id = 1 AND seq = 4) = 'system',
                  '人の操作に伴う記録は発生源を system にできる');
SELECT pg_temp.ok((SELECT ok AND checked = 4 AND verified_through_seq = 4 FROM audit_verify_chain(1)),
                  '検証関数: 試験 1 の連鎖は正常（4 件）');
SELECT pg_temp.ok((SELECT ok AND checked = 2 FROM audit_verify_chain(1, 3)), '検証関数: 途中（seq 3）からも検証できる');
INSERT INTO audit_verifications (study_id, from_seq, through_seq, last_hash, ok, request_id)
  SELECT 1, 1, verified_through_seq, verified_hash, ok, 'req_00000000000000000000000002' FROM audit_verify_chain(1);
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$UPDATE audit_verifications SET ok = false$$, '42501', '検証結果の UPDATE を拒否');

\warn '--- ⑧ 改ざんの検出（URS-AUD-003）'
BEGIN;
SET LOCAL session_replication_role = replica;      -- スーパーユーザーがトリガを無効にした想定
UPDATE audit_events SET reason = '書き換え' WHERE study_id = 1 AND seq = 2;
SET LOCAL session_replication_role = origin;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.ok((SELECT NOT ok AND first_bad_seq = 2 AND problem = 'hash_mismatch' FROM audit_verify_chain(1)),
                  '値の書き換え: seq 2 で hash_mismatch');
ROLLBACK;
BEGIN;
SET LOCAL session_replication_role = replica;
DELETE FROM audit_events WHERE study_id = 1 AND seq = 4;
SET LOCAL session_replication_role = origin;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.ok((SELECT NOT ok AND problem = 'head_mismatch' FROM audit_verify_chain(1)),
                  '末尾の行の削除: head_mismatch');
ROLLBACK;
BEGIN;
SET LOCAL session_replication_role = replica;
DELETE FROM audit_events WHERE study_id = 1 AND seq = 2;
SET LOCAL session_replication_role = origin;
SELECT pg_temp.ctx(2, '{1}');
SELECT pg_temp.ok((SELECT NOT ok AND first_bad_seq = 2 AND problem = 'gap' FROM audit_verify_chain(1)),
                  '途中の行の削除: seq 2 で gap');
ROLLBACK;

\warn '--- ⑨ MCP 経由は AI 支援として記録（URS-MCP-003）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{1}', 'mcp', 'human');
SELECT pg_temp.fails($$SELECT * FROM audit_append(1, '[{"action":"query_draft.create"}]')$$, '23514',
                     'channel = mcp で origin = human は記録できない');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx(2, '{1}', 'web', 'ai_assisted');
SELECT pg_temp.fails($$SELECT * FROM audit_append(1, '[{"action":"query_draft.create"}]')$$, '23514',
                     'channel = web で origin = ai_assisted は記録できない');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx(2, '{1}', 'mcp', 'ai_assisted');
SELECT pg_temp.fails($$SELECT * FROM audit_append(1, '[{"action":"query_draft.create","origin":"system"}]')$$, '42501',
                     'MCP 経由の記録は発生源を system に変えられない');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx(2, '{1}', 'web', 'human');
SELECT pg_temp.fails($$SELECT * FROM audit_append(1, '[{"action":"query.raise","origin":"ai_assisted"}]')$$, '42501',
                     '画面の記録を AI 支援に変えられない');
SELECT pg_temp.fails($$SELECT * FROM audit_append(1, '[{"action":"query.raise","seq":1}]')$$, '22023',
                     '知らないキー（seq など）は受け付けない');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx(2, '{1}', 'mcp', 'ai_assisted');
SELECT set_config('app.mcp_plan_id', 'pln_00000000000000000000000009', true);
SELECT pg_temp.ok((SELECT count(*) FROM audit_append(1, '[{"action":"query_draft.create","target_ref":"EX-001/S01-001/AE/AESTDAT[2]"}]')) = 1,
                  'MCP 経由（ai_assisted）は記録できる');
SELECT pg_temp.ok((SELECT mcp_plan_id = 'pln_00000000000000000000000009' AND origin = 'ai_assisted'
                     FROM audit_events WHERE study_id = 1 AND seq = 5), 'plan ID と発生源が記録される');
COMMIT;
RESET ROLE;

\warn '--- ⑩ 非盲検スキーマ（URS-RND-008、URS-AI-005）'
SELECT pg_temp.ok(NOT has_schema_privilege('edc_app', 'unblinded', 'USAGE'), 'edc_app は unblinded スキーマを使えない');
SELECT pg_temp.ok(has_schema_privilege('edc_unblinded', 'unblinded', 'USAGE'), 'edc_unblinded は unblinded スキーマを使える');
SELECT pg_temp.ok(NOT has_schema_privilege('edc_app', 'archive', 'USAGE'), 'edc_app は archive スキーマを使えない');
SELECT pg_temp.ok((SELECT bool_and(NOT rolbypassrls AND NOT rolsuper) FROM pg_roles
                    WHERE rolname IN ('edc_owner', 'edc_migrator', 'edc_app', 'edc_unblinded')),
                  'アプリ・所有者のロールはすべて RLS を回避できない');

\warn '--- ⑪ 区画の作成（URS-PRF-003）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(1, '{1,3}', 'system', 'system');
SELECT pg_temp.ok(edc_create_study_partitions(1) = 0, '既存の試験で再度呼んでも何もしない（0）');
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years)
  VALUES (3, 'EX-003', '架空試験 3', 'gcp', 'open', 15);
SELECT pg_temp.ok(edc_create_study_partitions(3) = 2, '新しい試験 3 に 2 つの区画を作る');
SELECT pg_temp.ok((SELECT count(*) FROM audit_append(3, '[{"action":"study.create","target_ref":"EX-003"}]')) = 1,
                  '新しい試験の監査証跡は seq 1 から書ける');
SELECT pg_temp.fails('SELECT edc_create_study_partitions(4)', '42501', 'スコープ外の試験の区画は作れない');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM pg_inherits i JOIN pg_class p ON p.oid = i.inhparent
                    WHERE p.relname = 'audit_events') = 4, 'audit_events の区画は 0・1・2・3 の 4 つ');
SELECT pg_temp.ok((SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
                    WHERE c.relname = 'audit_events_s3' AND t.tgname IN ('audit_events_s3_no_truncate', 'audit_events_append_only')) = 2,
                  '新しい区画にも UPDATE・DELETE と TRUNCATE の拒否トリガが付く');
SET ROLE edc_app;
SELECT pg_temp.fails('SELECT edc_attach_partition(''audit_events'', 9)', '42501', 'edc_app は区画の作成関数を直接呼べない');
RESET ROLE;

\warn '--- ⑫ 有効な権限（教育訓練は EDC の外。2026-12-19）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(1, '{1}', 'system', 'system');
SELECT pg_temp.ok((SELECT count(*) FROM access_effective_permissions WHERE user_id = 2) = 4, '付与した DM の権限は 4 つ');
SELECT pg_temp.ok((SELECT count(*) FROM access_effective_permissions WHERE user_id = 3) = 2, 'モニターの権限は 2 つ');
UPDATE users SET locked_at = now() WHERE id = 2;
SELECT pg_temp.ok((SELECT count(*) FROM access_effective_permissions WHERE user_id = 2) = 0, 'ロック中の利用者の権限は無効');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx(1, '{1}', 'system', 'system');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (3, 1, 90, 1)$$, '23514',
                     '管理者権限を試験の付与にできない');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (2, 1, 10, 1)$$, '23505',
                     '同じ付与は重ねて作れない');
SELECT pg_temp.fails($$INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES (1, 'STAT', '統計', '{rand.unblinded_view}', true)$$,
                     '23514', '割付群を見られるロールは盲検ロールにできない');
SELECT pg_temp.fails($$DELETE FROM role_assignments WHERE user_id = 3$$, '42501', '付与は削除できない（取り消しは revoked_at）');
-- 施設単位のロールと無効なロール（DS-01 5.2、OI-A11）
INSERT INTO roles (id, study_id, code, name_ja, permissions, site_scoped) VALUES (12, 1, 'CRC', 'CRC', '{data.view,data.entry}', true);
SELECT pg_temp.fails($$INSERT INTO roles (study_id, code, name_ja, permissions, site_scoped) VALUES (NULL, 'SITE_ADMIN', '施設管理', '{user.admin}', true)$$,
                     '23514', '管理者権限は施設単位にできない');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (4, 1, 12, 1)$$, '23514',
                     '施設単位のロールは全施設に付与できない');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by) VALUES (4, 1, 501, 12, 1);
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE user_id = 4 AND role_id = 12 AND site_id = 501) = 1,
                  '施設単位のロールは施設を指定して付与できる');
SELECT pg_temp.fails($$UPDATE role_assignments SET site_id = NULL WHERE user_id = 4 AND role_id = 12$$, '23514',
                     '施設単位のロールの付与を全施設に変えられない');
UPDATE role_assignments SET revoked_at = now(), revoked_by = 1, revoke_reason = '架空の取り消し' WHERE user_id = 4 AND role_id = 12;
SELECT pg_temp.ok((SELECT revoked_at IS NOT NULL FROM role_assignments WHERE user_id = 4 AND role_id = 12), '施設単位のロールの付与も取り消せる');
UPDATE roles SET active = false WHERE id = 11;
SELECT pg_temp.ok((SELECT count(*) FROM access_effective_permissions WHERE user_id = 3) = 0, '無効にしたロールの付与は効かない（付与は残る）');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (4, 1, 11, 1)$$, '23514',
                     '無効のロールは新しく付与できない');
ROLLBACK;
RESET ROLE;

\warn '--- 全体（study_id = 0）の記録'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(4, '{}');
SELECT pg_temp.ok((SELECT count(*) FROM audit_append(0, '[{"action":"user.create","target_type":"user","target_id":3,"target_ref":"cra.test"}]')) = 1,
                  '試験スコープなしでも全体の監査証跡は書ける');
INSERT INTO access_logs (study_id, event, login_attempted, channel, request_id)
  VALUES (0, 'login_failure', 'no.such.user', 'web', 'req_00000000000000000000000004');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 0) = 0, '全体の読み取り設定がなければ全体の監査証跡は見えない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx(4, '{}', 'web', 'human', 'on');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 0) = 1, '全体の読み取り設定があれば見える');
SELECT pg_temp.ok((SELECT occurred_at > now() - interval '1 minute' FROM access_logs WHERE study_id = 0 AND event = 'login_failure'),
                  'アクセスログの日時は DB が付ける');
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(0)), '全体の連鎖も検証できる');
COMMIT;
RESET ROLE;

\warn '--- 外部保管用の出力（独立した検証ツールの入力）'
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2, '{1}') \gset ctx_
\pset format unaligned
\pset tuples_only on
\o :export_file
SELECT encode(e.hash, 'hex') || E'\t' || audit_canonical(e)
  FROM audit_events e WHERE e.study_id = 1 ORDER BY e.seq;
\o
\pset tuples_only off
\pset format aligned
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
