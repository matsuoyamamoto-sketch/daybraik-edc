-- =====================================================================
-- 15_concurrency_test.sql  割付と電子署名の並行性のテスト（DS-14 7 章。DS-09 15 章・DS-10 10 章で DS-14 に回したもの）
--
-- run_tests.ps1 が edc_modules に対して -v part=<部分> -v w=<番号> を変えて複数の psql から呼ぶ。14_archive_test.sql の後。
--   setup          : 利用者 c.*、試験 31（割付 2:1・ブロック 3 と 6、二重盲検）・32（割付、別の試験）・33（GCP、症例単位の署名）、
--                    症例（31 に 42 例・32 に 1 例・33 に 10 例）を作る
--   rand_writer    : 試験 31 の症例 w と w + 20 を割り付ける（20 本を同時に。w = 1〜20）
--   rand_holder    : 試験 31 の症例 41 を割り付けて、割付のロックを 6 秒持つ
--   rand_lockcheck : その間に、試験 32 は待たずに割り付けられ、試験 31（症例 42）は待たされる
--   rand_check     : 41 件の割付順・割付番号・ブロック・監査証跡・連鎖を確かめ、再計算用の記録を replay_file に書く
--   sig_hold_edit  : 試験 33 の症例 1 の値を変えて、症例のロック（共有）を 6 秒持つ
--   sig_wait_sign  : その間の署名は待たされる（1 秒で打ち切り）
--   sig_late_sign  : 待ってから署名する（打ち切らない）
--   sig_hold_sign  : 症例 2 に署名して、症例のロック（排他）を 6 秒持つ
--   sig_wait_edit  : その間の値の変更は待たされる（1 秒で打ち切り）
--   sig_late_edit  : 待ってから値を変える（打ち切らない）
--   sig_check1     : 待った署名は変更の後の内容を指し、待った変更は署名を無効にした
--   sig_hold_head  : 症例 1 の値を変えて、試験 33 の監査証跡の先頭（audit_heads の行）を 6 秒持つ
--   sig_order_sign : その間に症例 2 に署名する（待たされる）
--   sig_order_check: 待っている署名は症例 2 のロックを持っていない（ロックの順序。値の変更とデッドロックしない）
--   sig_stress     : 症例 3〜10 に、署名と値の変更を同時に繰り返す（10 本。w = 1〜10）
--   sig_check      : 有効な署名がすべて今の内容と一致する（sig_verify が 0 件）。連鎖が正しい。順序の確認で待った署名の結果
-- 合格: 各部分が OK を出し、NG・エラーがない。データはすべて架空。
-- =====================================================================
\set ON_ERROR_STOP on
SET client_min_messages = notice;
SELECT :'part' = 'setup' AS is_setup, :'part' = 'rand_writer' AS is_rand_writer, :'part' = 'rand_holder' AS is_rand_holder,
       :'part' = 'rand_lockcheck' AS is_rand_lockcheck, :'part' = 'rand_check' AS is_rand_check,
       :'part' = 'sig_hold_edit' AS is_sig_hold_edit, :'part' = 'sig_wait_sign' AS is_sig_wait_sign,
       :'part' = 'sig_late_sign' AS is_sig_late_sign, :'part' = 'sig_hold_sign' AS is_sig_hold_sign,
       :'part' = 'sig_wait_edit' AS is_sig_wait_edit, :'part' = 'sig_late_edit' AS is_sig_late_edit,
       :'part' = 'sig_check1' AS is_sig_check1, :'part' = 'sig_hold_head' AS is_sig_hold_head,
       :'part' = 'sig_order_sign' AS is_sig_order_sign, :'part' = 'sig_order_check' AS is_sig_order_check,
       :'part' = 'sig_stress' AS is_sig_stress, :'part' = 'sig_check' AS is_sig_check \gset

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_cond IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'NG  %', p_name;
  END IF;
  RAISE NOTICE 'OK  %', p_name;
END $$;

CREATE FUNCTION pg_temp.uid(p_login text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM users WHERE login = p_login $$;

-- 文脈。依頼の ID はプロセスごとに変える
CREATE FUNCTION pg_temp.ctx(p_login text, p_ids text, p_channel text DEFAULT 'web') RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, true),
         set_config('app.study_ids', p_ids, true),
         set_config('app.channel', p_channel, true),
         set_config('app.origin', CASE p_channel WHEN 'system' THEN 'system' ELSE 'human' END, true),
         set_config('app.request_id', 'req_6' || lpad(pg_backend_pid()::text, 25, '0'), true),
         set_config('app.mcp_plan_id', '', true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true),
         set_config('app.reason', '', true);
$$;

CREATE FUNCTION pg_temp.today() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Tokyo')::date $$;
CREATE FUNCTION pg_temp.ss(p_study bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = '01' $$;
CREATE FUNCTION pg_temp.subj(p_study bigint, p_n integer) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM subjects WHERE study_id = p_study AND subject_no = '01-' || lpad(p_n::text, 3, '0') $$;
CREATE FUNCTION pg_temp.vs(p_n integer) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT fi.id FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = 33 AND ei.subject_id = pg_temp.subj(33, p_n) AND fi.form_oid = 'VS'
$$;
-- 署名の再認証（そのセッションの 2 回目以降はパスワード）
CREATE FUNCTION pg_temp.reauth() RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO signature_reauths (session_id, kind)
  VALUES ((SELECT id FROM user_sessions WHERE user_id = pg_temp.uid('c.inv') AND ended_at IS NULL), 'password') RETURNING id
$$;
CREATE FUNCTION pg_temp.sign(p_n integer) RETURNS bigint
LANGUAGE sql AS $$ SELECT sig_sign(33, 'subject', pg_temp.subj(33, p_n), pg_temp.reauth()) $$;
-- 値の修正（理由つき）
CREATE FUNCTION pg_temp.setv(p_n integer, p_value text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('app.reason', '架空の転記ミスの訂正', true);
  UPDATE item_data SET value = p_value WHERE study_id = 33 AND form_instance_id = pg_temp.vs(p_n) AND item_oid = 'SYSBP';
  PERFORM set_config('app.reason', '', true);
END $$;
CREATE FUNCTION pg_temp.valid_sig(p_n integer) RETURNS signatures
LANGUAGE sql STABLE AS $$
  SELECT * FROM signatures WHERE study_id = 33 AND subject_id = pg_temp.subj(33, p_n) AND invalidated_at IS NULL
$$;

-- 試験の定義（架空）。31・32 は置換ブロック法の割付、33 は割付なし（GCP のため症例単位の署名が既定で有効）
CREATE FUNCTION pg_temp.spec(p_study bigint) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
           'spec_version', '0.1',
           'study', jsonb_build_object('oid', 'EX-0' || p_study, 'name', '架空試験 ' || p_study,
                                       'regulatory_category', CASE p_study WHEN 33 THEN 'gcp' ELSE 'non_gcp' END,
                                       'blinding', CASE p_study WHEN 33 THEN 'open' ELSE 'double' END, 'languages', '["ja"]'::jsonb,
                                       'subjects', '{"registration": "after_eligibility"}'::jsonb),
           'events', jsonb_build_array(jsonb_build_object('oid', CASE p_study WHEN 33 THEN 'V1' ELSE 'RAND' END, 'type', 'scheduled',
                                                          'visitnum', 1, 'forms', '["VS"]'::jsonb)),
           'forms', '[{"oid": "VS", "name": "バイタルサイン", "item_groups": [{"oid": "VS", "items": [
                       {"oid": "SYSBP", "label": "収縮期血圧", "data_type": "integer"},
                       {"oid": "DIABP", "label": "拡張期血圧", "data_type": "integer"}]}]}]'::jsonb)
         || CASE p_study
              WHEN 31 THEN '{"randomization": {"method": "permuted_block", "block_sizes": [3, 6], "trigger_event": "RAND",
                              "arms": [{"code": "A", "name": {"ja": "架空 A"}, "ratio": 2}, {"code": "B", "name": {"ja": "架空 B"}, "ratio": 1}]}}'::jsonb
              WHEN 32 THEN '{"randomization": {"method": "permuted_block", "block_sizes": [2], "trigger_event": "RAND",
                              "arms": [{"code": "A", "name": {"ja": "架空 A"}, "ratio": 1}, {"code": "B", "name": {"ja": "架空 B"}, "ratio": 1}]}}'::jsonb
              ELSE '{}'::jsonb END
$$;

-- =====================================================================
\if :is_setup
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{31,32,33}', 'system') \gset x_
INSERT INTO users (login, email, name_ja, name_en, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'Fictional ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['c.dm', 'c.crc', 'c.inv', 'c.stat']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (31, 'EX-031', '架空試験 31', 'non_gcp', 'double', 10, 'setup'),
  (32, 'EX-032', '架空試験 32', 'non_gcp', 'double', 10, 'setup'),
  (33, 'EX-033', '架空試験 33', 'gcp',     'open',   15, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(31) >= 1 AND edc_create_study_partitions(32) >= 1 AND edc_create_study_partitions(33) >= 1,
                  '準備 試験 31・32・33 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded)
SELECT s, r.code, r.name, r.perms, r.blinded
  FROM unnest(ARRAY[31, 32, 33]) s
 CROSS JOIN (VALUES ('C_DM', '架空 DM', '{study.read,spec.define,release.request}'::text[], true),
                    ('C_CRC', '架空 CRC', '{data.entry,data.view,rand.allocate}', true),
                    ('C_INV', '架空 責任医師', '{data.entry,data.view,form.sign}', true),
                    ('C_STAT', '架空 非盲検統計', '{rand.unblinded_view}', false)) r(code, name, perms, blinded);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('c.dm', '{31,32,33}') \gset x_
INSERT INTO study_sites (study_id, site_code, name_ja) SELECT s, '01', '架空並行病院' FROM unnest(ARRAY[31, 32, 33]) s;
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', '{31,32,33}', 'system') \gset x_
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), s, CASE WHEN v.at_site THEN (SELECT site_id FROM study_sites WHERE study_id = s AND name_ja = '架空並行病院') END,
       (SELECT r.id FROM roles r WHERE r.study_id = s AND r.code = v.r), 1
  FROM unnest(ARRAY[31, 32, 33]) s
 CROSS JOIN (VALUES ('c.dm', false, 'C_DM'), ('c.crc', true, 'C_CRC'), ('c.inv', true, 'C_INV'), ('c.stat', false, 'C_STAT')) v(u, at_site, r);
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE study_id IN (31, 32, 33)) = 12, '準備 付与 12 件');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('c.dm', '{31,32,33}') \gset x_
UPDATE study_sites SET irb_approved = true, head_approved = true, contract_signed = true,
       status = 'enrolling'
 WHERE study_id IN (31, 32, 33);
INSERT INTO study_versions (study_id, kind, seq, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
SELECT s, 'draft', 1, '0.1', 'yaml: ' || pg_temp.spec(s)::text, pg_temp.spec(s), sha256(convert_to('yaml: ' || pg_temp.spec(s)::text, 'UTF8')),
       sha256(convert_to(pg_temp.spec(s)::text, 'UTF8')), '架空の初版'
  FROM unnest(ARRAY[31, 32, 33]) s;
SELECT count(release_deploy_uat(s, NULL, '架空の初回展開')) FROM unnest(ARRAY[31, 32, 33]) s \gset x_
SELECT pg_temp.ok((SELECT bool_and(status = 'active') FROM studies WHERE id IN (31, 32, 33)), '準備 試験 31・32・33 は UAT 版の展開で active');
COMMIT;

-- 症例: 31 に 42 例・32 に 1 例（割付の Visit を開始）、33 に 10 例（V1 の VS を入力完了）
BEGIN;
SELECT pg_temp.ctx('c.crc', '{31,32,33}') \gset x_
INSERT INTO subjects (study_id, study_site_id, subject_no) SELECT 31, pg_temp.ss(31), 'X' FROM generate_series(1, 42);
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (32, pg_temp.ss(32), 'X');
INSERT INTO subjects (study_id, study_site_id, subject_no) SELECT 33, pg_temp.ss(33), 'X' FROM generate_series(1, 10);
INSERT INTO event_instances (study_id, subject_id, event_oid)
SELECT study_id, id, CASE study_id WHEN 33 THEN 'V1' ELSE 'RAND' END FROM subjects WHERE study_id IN (31, 32, 33);
INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
SELECT 33, ei.id, 'VS', edc_study_version_id(33) FROM event_instances ei WHERE ei.study_id = 33;
INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) SELECT 33, fi.id, 'VS', 1 FROM form_instances fi WHERE fi.study_id = 33;
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value)
SELECT 33, fi.id, 'VS', 1, x.i, x.v FROM form_instances fi CROSS JOIN (VALUES ('SYSBP', '120'), ('DIABP', '80')) x(i, v) WHERE fi.study_id = 33;
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 33;
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 31 AND status = 'enrolled') = 42
                  AND pg_temp.subj(31, 42) IS NOT NULL AND pg_temp.subj(32, 1) IS NOT NULL
                  AND (SELECT count(*) FROM form_instances WHERE study_id = 33 AND entry_status = 'complete') = 10,
                  '準備 症例 31: 42 例・32: 1 例・33: 10 例（33 は入力完了）');
COMMIT;
RESET ROLE;
-- 責任医師のセッション（アプリのログインの代わり）。そのセッションの最初の再認証は ID とパスワード
INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
VALUES (pg_temp.uid('c.inv'), sha256(convert_to('c.inv' || clock_timestamp()::text, 'UTF8')), now() + interval '12 hours', now());
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.inv', '{33}') \gset x_
INSERT INTO signature_reauths (session_id, kind)
VALUES ((SELECT id FROM user_sessions WHERE user_id = pg_temp.uid('c.inv') AND ended_at IS NULL), 'id_password');
COMMIT;
\endif

-- =====================================================================
-- 割付（DS-09 5.1 の 2: 試験ごとのアドバイザリロック、URS-RND-005）
-- =====================================================================
\if :is_rand_writer
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{31}') \gset x_
SELECT pg_sleep(random() * 0.05) \gset x_
SELECT out_allocation_no FROM rand_allocate(31, pg_temp.subj(31, :w)) \gset x_
COMMIT;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{31}') \gset x_
SELECT pg_sleep(random() * 0.05) \gset x_
SELECT out_allocation_no FROM rand_allocate(31, pg_temp.subj(31, :w + 20)) \gset x_
COMMIT;
\endif

\if :is_rand_holder
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{31}') \gset x_
SELECT out_allocation_no FROM rand_allocate(31, pg_temp.subj(31, 41)) \gset x_
SELECT pg_sleep(6) \gset x_
COMMIT;
\endif

\if :is_rand_lockcheck
SET lock_timeout = '1s';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{31,32}') \gset x_
DO $$
DECLARE t0 timestamptz := clock_timestamp();
BEGIN
  PERFORM rand_allocate(32, pg_temp.subj(32, 1));
  RAISE NOTICE 'OK  試験 31 の割付の途中でも、試験 32 は待たずに割り付けられる（% ms）',
    round(extract(epoch FROM clock_timestamp() - t0) * 1000);
END $$;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{31,32}') \gset x_
DO $$
BEGIN
  PERFORM rand_allocate(31, pg_temp.subj(31, 42));
  RAISE EXCEPTION 'NG  同じ試験の割付が待たされなかった';
EXCEPTION WHEN lock_not_available THEN
  RAISE NOTICE 'OK  同じ試験の割付は、先の割付のコミットまで待たされる（1 秒で打ち切り）';
END $$;
ROLLBACK;
\endif

\if :is_rand_check
SELECT pg_temp.ok((SELECT count(*) = 41 AND min(seq) = 1 AND max(seq) = 41 AND count(DISTINCT seq) = 41
                          AND count(DISTINCT allocation_no) = 41 AND count(DISTINCT subject_id) = 41
                          AND min(allocation_no) = 'R0001' AND max(allocation_no) = 'R0041'
                     FROM allocations WHERE study_id = 31),
                  '21 本（同時 20 本と待たせた 1 本）の割付 41 件で、割付順・割付番号に欠番・重複がなく、1 症例 1 件');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 31 AND status = 'randomized' AND randomized_on IS NOT NULL) = 41
                  AND pg_temp.subj(31, 42) = (SELECT id FROM subjects WHERE study_id = 31 AND status = 'enrolled')
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 31 AND action = 'subject.randomize') = 41
                  AND (SELECT count(*) FROM allocations WHERE study_id = 32) = 1,
                  '割付した症例は randomized・割付日あり、打ち切った割付（症例 42）は何も書かず、監査証跡は 41 件');
-- ブロックが重ならない: ブロックごとにサイズが 1 つ、割付数はサイズ以下、位置は 1 から連続、埋まったブロックは 2:1
SELECT pg_temp.ok(NOT EXISTS (
                    SELECT 1 FROM (
                      SELECT x.block_no, count(DISTINCT x.block_size) AS sizes, max(x.block_size) AS size, count(*) AS n,
                             count(*) FILTER (WHERE x.arm = 'A') AS na, max(x.block_pos) AS last_pos, count(DISTINCT x.block_pos) AS pos
                        FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                       WHERE a.study_id = 31 GROUP BY x.block_no) b
                     WHERE b.sizes <> 1 OR b.n > b.size OR b.pos <> b.n OR b.last_pos <> b.n OR (b.n = b.size AND b.na * 3 <> b.size * 2))
                  AND (SELECT count(DISTINCT x.block_no) = max(x.block_no) FROM unblinded.allocation_arms x WHERE x.study_id = 31),
                  'ブロックが重ならない（ブロック番号は連続、ブロックごとにサイズ 1 つ・位置は 1 から連続、埋まったブロックは A:B = 2:1）');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.dm', '{31,32}') \gset x_
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(31)) AND (SELECT ok FROM audit_verify_chain(32)),
                  '同時の割付の後も監査証跡の連鎖が正しい（試験 31・32）');
COMMIT;
RESET ROLE;
-- 再計算用の記録（verify_replay.py・r_verify.R の入力）
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('c.stat', '{31}') \gset x_
\pset format unaligned
\pset tuples_only on
\o :replay_file
SELECT (jsonb_build_object('type', 'design') || to_jsonb(d))::text FROM unblinded.rand_replay_designs d
UNION ALL
SELECT (jsonb_build_object('type', 'list') || to_jsonb(l))::text FROM unblinded.rand_replay_lists l
UNION ALL
SELECT (jsonb_build_object('type', 'allocation') || to_jsonb(r))::text FROM (SELECT * FROM unblinded.rand_replay ORDER BY study_id, seq) r;
\o
\pset tuples_only off
\pset format aligned
COMMIT;
RESET ROLE;
\endif

-- =====================================================================
-- 電子署名（DS-10 4.4: 署名は症例のロックを排他、値の変更の無効化は共有で取る。URS-ESG-005）
-- =====================================================================
\if :is_sig_hold_edit
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{33}') \gset x_
SELECT pg_temp.setv(1, '121') \gset x_
SELECT pg_sleep(6) \gset x_
COMMIT;
\endif

\if :is_sig_wait_sign
SET lock_timeout = '1s';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.inv', '{33}') \gset x_
DO $$
BEGIN
  PERFORM pg_temp.sign(1);
  RAISE EXCEPTION 'NG  値の変更の途中に署名が待たされなかった';
EXCEPTION WHEN lock_not_available THEN
  RAISE NOTICE 'OK  値の変更がコミットされるまで、同じ症例の署名は待たされる（1 秒で打ち切り）';
END $$;
ROLLBACK;
\endif

\if :is_sig_late_sign
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.inv', '{33}') \gset x_
SELECT pg_temp.sign(1) \gset x_
COMMIT;
\endif

\if :is_sig_hold_sign
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.inv', '{33}') \gset x_
SELECT pg_temp.sign(2) \gset x_
SELECT pg_sleep(6) \gset x_
COMMIT;
\endif

\if :is_sig_wait_edit
SET lock_timeout = '1s';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{33}') \gset x_
DO $$
BEGIN
  PERFORM pg_temp.setv(2, '122');
  RAISE EXCEPTION 'NG  署名の途中に値の変更が待たされなかった';
EXCEPTION WHEN lock_not_available THEN
  RAISE NOTICE 'OK  署名がコミットされるまで、同じ症例の値の変更は待たされる（1 秒で打ち切り）';
END $$;
ROLLBACK;
\endif

\if :is_sig_late_edit
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{33}') \gset x_
SELECT pg_temp.setv(2, '122') \gset x_
COMMIT;
\endif

\if :is_sig_check1
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.inv', '{33}') \gset x_
SELECT pg_temp.ok((pg_temp.valid_sig(1)).id IS NOT NULL
                  AND (pg_temp.valid_sig(1)).content_sha256 = sig_content_sha256(33, 'subject', pg_temp.subj(33, 1))
                  AND (SELECT value FROM item_data WHERE study_id = 33 AND form_instance_id = pg_temp.vs(1) AND item_oid = 'SYSBP') = '121'
                  AND (SELECT count(*) FROM signatures WHERE study_id = 33 AND subject_id = pg_temp.subj(33, 1)) = 1,
                  '値の変更を待った署名は、変更の後の内容（121）を指す');
SELECT pg_temp.ok((pg_temp.valid_sig(2)).id IS NULL
                  AND (SELECT count(*) = 1 AND bool_and(invalidated_at IS NOT NULL AND invalidated_reason LIKE '値の変更%')
                         FROM signatures WHERE study_id = 33 AND subject_id = pg_temp.subj(33, 2))
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 33 AND action = 'signature.invalidate' AND subject_id = pg_temp.subj(33, 2)) = 1,
                  '署名を待った値の変更（122）は、その署名を無効にし、監査証跡に残る');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM sig_verify(33)), '有効な署名の内容は今の記録と一致する（sig_verify が 0 件）');
COMMIT;
\endif

-- ロックの順序（DS-10 4.4）: 署名は、試験の監査証跡の先頭を取ってから症例のロックを取る。値の変更は先頭 → 症例の順のため、
-- 署名が先に症例のロックを持って先頭を待つと、互いに待つ（デッドロック）。繰り返し（sig_stress）では毎回は起きないため、
-- 順序そのものをここで確かめる
\if :is_sig_hold_head
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.crc', '{33}') \gset x_
SELECT pg_temp.setv(1, '123') \gset x_
SELECT pg_sleep(6) \gset x_
COMMIT;
\endif

\if :is_sig_order_sign
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.inv', '{33}') \gset x_
SELECT pg_temp.sign(2) \gset x_
COMMIT;
\endif

\if :is_sig_order_check
-- スーパーユーザーのまま（他のセッションの待ちを見るため）。症例 2 のロックを排他で取れれば、待っている署名は持っていない
SELECT pg_temp.ok((SELECT count(*) FROM pg_stat_activity
                    WHERE pid <> pg_backend_pid() AND wait_event_type = 'Lock' AND query LIKE '%pg_temp.sign(2)%') = 1
                  AND pg_try_advisory_xact_lock(hashtextextended('edc.sig.33.' || pg_temp.subj(33, 2), 0)),
                  '監査証跡の先頭を待つ署名は、症例のロックをまだ持たない（試験 → 監査証跡の先頭 → 症例の順。値の変更とデッドロックしない）');
\endif

\if :is_sig_stress
SET c.w = :'w';
SET ROLE edc_app;
DO $$
DECLARE
  w integer := current_setting('c.w')::integer;
  n integer;
BEGIN
  FOR i IN 1 .. 8 LOOP
    -- 症例 3〜10 のどれにも、署名と値の変更の両方が当たる組み合わせ（症例ごとに署名 6〜8 回・変更 2〜4 回）
    n := 3 + (w + 5 * i) % 8;
    IF (7 * w + i) % 3 <> 0 THEN
      PERFORM pg_temp.ctx('c.inv', '{33}');
      BEGIN
        PERFORM pg_temp.sign(n);
      EXCEPTION WHEN object_not_in_prerequisite_state THEN
        IF SQLERRM NOT LIKE 'ALREADY_SIGNED%' THEN
          RAISE;
        END IF;
      END;
    ELSE
      PERFORM pg_temp.ctx('c.crc', '{33}');
      PERFORM pg_temp.setv(n, (100 + w * 10 + i)::text);
    END IF;
    PERFORM pg_sleep(random() * 0.02);
    COMMIT;
  END LOOP;
END $$;
\endif

\if :is_sig_check
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('c.dm', '{33}') \gset x_
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM sig_verify(33))
                  AND (SELECT count(*) FROM signatures WHERE study_id = 33 AND subject_id IN (SELECT pg_temp.subj(33, g) FROM generate_series(3, 10) g)
                         AND invalidated_at IS NULL) >= 1
                  AND (SELECT count(*) FROM signatures WHERE study_id = 33 AND subject_id IN (SELECT pg_temp.subj(33, g) FROM generate_series(3, 10) g)
                         AND invalidated_at IS NOT NULL) >= 1
                  AND NOT EXISTS (SELECT 1 FROM signatures WHERE study_id = 33 AND invalidated_at IS NULL GROUP BY subject_id HAVING count(*) > 1)
                  AND (SELECT count(DISTINCT subject_id) FROM signatures WHERE study_id = 33 AND invalidated_at IS NOT NULL
                         AND subject_id IN (SELECT pg_temp.subj(33, g) FROM generate_series(3, 10) g)) >= 4,
                  '10 本が署名と値の変更を同時に繰り返した後も、有効な署名はすべて今の内容と一致し（sig_verify が 0 件）、1 症例 1 つ');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 33 AND action = 'signature.sign')
                  = (SELECT count(*) FROM signatures WHERE study_id = 33)
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 33 AND action = 'signature.invalidate')
                  = (SELECT count(*) FROM signatures WHERE study_id = 33 AND invalidated_at IS NOT NULL)
                  AND (SELECT ok FROM audit_verify_chain(33)),
                  '署名と無効化はすべて監査証跡にあり、連鎖が正しい（試験 33）');
SELECT pg_temp.ok((pg_temp.valid_sig(2)).content_sha256 = sig_content_sha256(33, 'subject', pg_temp.subj(33, 2))
                  AND (pg_temp.valid_sig(1)).id IS NULL
                  AND (SELECT value FROM item_data WHERE study_id = 33 AND form_instance_id = pg_temp.vs(1) AND item_oid = 'SYSBP') = '123',
                  '待った署名（症例 2）は待った後に今の内容で記録され、その間の値の変更（症例 1、123）は症例 1 の署名を無効にした');
COMMIT;
\endif
