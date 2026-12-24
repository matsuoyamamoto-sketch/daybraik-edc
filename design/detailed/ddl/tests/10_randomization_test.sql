-- =====================================================================
-- 10_randomization_test.sql  割付の DDL のテスト（DS-09 15 章 ①〜⑫。⑬〜⑰ も）
--
-- 実行: 09_mcp_test.sql の後に 09_randomization.sql を当ててから（run_tests.ps1 の edc_modules）、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -v replay_file=<出力先> -f で実行する。環境は UAT。
--       試験 9（二重盲検、設計を ①〜⑦ で替えていく）と試験 10（非盲検）をこのテストで作る。
--       最後に再計算用の記録（JSON Lines）を replay_file に出力し、verify_replay.py が独立に再計算する。
-- 合格: 最後に「結果: すべて合格」と出る。データはすべて架空。
-- =====================================================================
\set ON_ERROR_STOP on
SET client_min_messages = notice;

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_cond IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'NG  %', p_name;
  END IF;
  RAISE NOTICE 'OK  %', p_name;
END $$;

CREATE FUNCTION pg_temp.fails(p_sql text, p_state text, p_name text, p_like text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = p_state AND (p_like IS NULL OR SQLERRM LIKE p_like) THEN
      RAISE NOTICE 'OK  % （% %）', p_name, SQLSTATE, SQLERRM;
      RETURN;
    END IF;
    RAISE EXCEPTION 'NG  % : 期待 % % だが % %', p_name, p_state, coalesce(p_like, ''), SQLSTATE, SQLERRM;
  END;
  RAISE EXCEPTION 'NG  % : エラーにならなかった', p_name;
END $$;

CREATE FUNCTION pg_temp.uid(p_login text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM users WHERE login = p_login $$;

CREATE FUNCTION pg_temp.ctx(p_login text, p_ids text, p_channel text DEFAULT 'web') RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, true),
         set_config('app.study_ids', p_ids, true),
         set_config('app.channel', p_channel, true),
         set_config('app.origin', CASE p_channel WHEN 'mcp' THEN 'ai_assisted' WHEN 'system' THEN 'system' ELSE 'human' END, true),
         set_config('app.request_id', 'req_9' || lpad(coalesce(pg_temp.uid(p_login), 1)::text, 25, '0'), true),
         set_config('app.mcp_plan_id', '', true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true),
         set_config('app.reason', '', true);
$$;

CREATE FUNCTION pg_temp.today() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Tokyo')::date $$;

-- 下書きと UAT 版を作る（09_mcp_test.sql と同じ）
CREATE FUNCTION pg_temp.uat_spec(p_study bigint, p_spec jsonb) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  d  bigint;
  u  bigint;
  ds integer;
  us integer;
BEGIN
  SELECT coalesce(max(seq), 0) + 1 INTO ds FROM study_versions WHERE study_id = p_study AND kind = 'draft';
  INSERT INTO study_versions (study_id, kind, seq, based_on_id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
  VALUES (p_study, 'draft', ds, (SELECT id FROM study_versions WHERE study_id = p_study AND kind = 'draft' AND seq = ds - 1),
          '0.1', 'x', p_spec, sha256(convert_to('y' || p_spec::text, 'UTF8')), sha256(convert_to(p_spec::text, 'UTF8')),
          '架空の定義 ' || ds)
  RETURNING id INTO d;
  SELECT coalesce(max(seq), 0) + 1 INTO us FROM study_versions WHERE study_id = p_study AND kind = 'uat';
  INSERT INTO study_versions (study_id, kind, seq, based_on_id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
  VALUES (p_study, 'uat', us, d, '0.1', 'x', p_spec, sha256(convert_to('uy' || p_spec::text, 'UTF8')),
          sha256(convert_to('u' || p_spec::text, 'UTF8')), '架空の UAT 展開 ' || us)
  RETURNING id INTO u;
  RETURN u;
END $$;

-- 試験の定義: 登録時に適格性確認済み。SCR に適格性（IE）、割付の Visit（RAND）に層別因子のフォーム（STR）
CREATE FUNCTION pg_temp.spec(p_oid text, p_rand jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
           'study', jsonb_build_object('oid', p_oid, 'subjects', jsonb_build_object('registration', 'after_eligibility')),
           'events', '[{"oid": "SCR", "type": "scheduled", "forms": ["IE"]},
                       {"oid": "RAND", "type": "scheduled", "forms": ["STR"]}]'::jsonb,
           'forms', '[{"oid": "IE", "item_groups": [{"oid": "IE", "items": [{"oid": "IEYN"}]}]},
                      {"oid": "STR", "item_groups": [{"oid": "STR", "items": [{"oid": "SEX"}, {"oid": "AGE"}, {"oid": "ECOG"}]}]}]'::jsonb)
         || CASE WHEN p_rand IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('randomization', p_rand) END
$$;
-- 割付の設計（共通部分 ＋ 方式ごとの部分）。群は既定で A:1・B:1
CREATE FUNCTION pg_temp.rz(p jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT '{"trigger_event": "RAND", "eligibility_form": "IE",
           "arms": [{"code": "A", "name": {"ja": "架空A"}, "ratio": 1}, {"code": "B", "name": {"ja": "架空B"}, "ratio": 1}]}'::jsonb || p
$$;
-- 群の指定（'A:2,B:1' → arms）
CREATE FUNCTION pg_temp.arms(p text) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object('arms', jsonb_agg(jsonb_build_object('code', split_part(x, ':', 1), 'name', jsonb_build_object('ja', '架空' || split_part(x, ':', 1)),
                                                                 'ratio', split_part(x, ':', 2)::integer) ORDER BY n))
    FROM unnest(string_to_array(p, ',')) WITH ORDINALITY t(x, n)
$$;
-- 試験 9 の設計を替える（新しい UAT 版）
CREATE FUNCTION pg_temp.design(p jsonb) RETURNS bigint
LANGUAGE sql AS $$ SELECT pg_temp.uat_spec(9, pg_temp.spec('EX-009', CASE WHEN p IS NULL THEN NULL ELSE pg_temp.rz(p) END)) $$;
CREATE FUNCTION pg_temp.cur_digest() RETURNS text
LANGUAGE sql STABLE AS $$ SELECT encode(sha256(convert_to((edc_study_spec(9) -> 'randomization')::text, 'UTF8')), 'hex') $$;

CREATE FUNCTION pg_temp.ss(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;
-- 施設の ID（付与が使う site_id）。施設名から（2026-12-16 に施設マスタをなくし、施設は試験ごとに持つ）
CREATE FUNCTION pg_temp.site(p_name text, p_study bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT site_id FROM study_sites WHERE name_ja = p_name AND study_id = p_study $$;

-- 症例を登録し、適格性（IE）を入力完了、割付の Visit の STR に性別・年齢・ECOG を入れる（null の値は入れない）
CREATE FUNCTION pg_temp.prep(p_study bigint, p_site text, p_sex text, p_age text, p_ecog text,
                             p_complete boolean DEFAULT true, p_rand boolean DEFAULT true) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  v_id bigint;
  e    bigint;
  f    bigint;
BEGIN
  INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (p_study, pg_temp.ss(p_study, p_site), 'X') RETURNING id INTO v_id;
  INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (p_study, v_id, 'SCR') RETURNING id INTO e;
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  VALUES (p_study, e, 'IE', edc_study_version_id(p_study)) RETURNING id INTO f;
  INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (p_study, f, 'IE', 1);
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES (p_study, f, 'IE', 1, 'IEYN', 'Y');
  UPDATE form_instances SET entry_status = 'complete' WHERE study_id = p_study AND id = f;
  IF p_rand THEN
    INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (p_study, v_id, 'RAND') RETURNING id INTO e;
    INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
    VALUES (p_study, e, 'STR', edc_study_version_id(p_study)) RETURNING id INTO f;
    INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (p_study, f, 'STR', 1);
    INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value)
    SELECT p_study, f, 'STR', 1, x.i, x.v FROM (VALUES ('SEX', p_sex), ('AGE', p_age), ('ECOG', p_ecog)) x(i, v) WHERE x.v IS NOT NULL;
    IF p_complete THEN
      UPDATE form_instances SET entry_status = 'complete' WHERE study_id = p_study AND id = f;
    END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE FUNCTION pg_temp.rr_all(p_study bigint) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT jsonb_agg(jsonb_build_array(a.seq, a.allocation_no, a.subject_id, a.allocated_on, a.allocated_at, a.allocated_by, a.method, a.rand_id,
                                     a.design_digest, a.cohort, a.stage, a.prev_allocation_id, a.target, a.study_version_id, a.event_instance_id,
                                     a.stratum, a.levels, a.factors, x.arm, x.u, x.v, x.block_no, x.block_size, x.block_pos, x.counts, x.imbalance,
                                     x.best, x.list_entry_id, x.stratum, x.levels) ORDER BY a.seq)
    FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id WHERE a.study_id = p_study
$$;
CREATE FUNCTION pg_temp.redo(p_study bigint, p_line jsonb, p_perf text DEFAULT 'r.crc1', p_conf text DEFAULT 'r.stat2') RETURNS text
LANGUAGE sql AS $$
  SELECT out_allocation_no FROM rand_restore_allocation(p_study, p_line, p_perf, p_conf, '架空の復元で失った割付', repeat('a', 64))
$$;
CREATE FUNCTION pg_temp.rt_role(p_study bigint) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES (p_study, 'R_RT', '架空 割付責任者', '{rand.unblinded_view}', false);
  INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
  SELECT pg_temp.uid('r.stat2'), p_study, NULL, r.id, 1 FROM roles r WHERE r.study_id = p_study AND r.code = 'R_RT';
$$;
CREATE TEMP TABLE rt (study_id bigint, no text, method text, stage integer);
GRANT SELECT ON rt TO edc_app, edc_unblinded;
-- ⑱ の往復: 割り付けた記録を控えて取り消し（失った）、控えから入れ直して元と比べ、それも取り消す。本当の割付はこの後に行う
CREATE FUNCTION pg_temp.roundtrip(p_study bigint, p_subject bigint, p_login text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_line jsonb;
  v_orig jsonb;
  v_new  jsonb;
BEGIN
  BEGIN
    PERFORM out_seq FROM rand_allocate(p_study, p_subject);
    SELECT line INTO v_line FROM unblinded.rand_restore_rows(p_study) ORDER BY seq DESC LIMIT 1;
    v_orig := pg_temp.rr_all(p_study);
    RAISE EXCEPTION 'lost' USING ERRCODE = 'ZZ001';
  EXCEPTION WHEN SQLSTATE 'ZZ001' THEN NULL;
  END;
  BEGIN
    PERFORM pg_temp.ctx(NULL, '{9,10,19}', 'system');
    PERFORM pg_temp.rt_role(p_study);
    PERFORM pg_temp.redo(p_study, v_line, p_login, 'r.stat2');
    v_new := pg_temp.rr_all(p_study);
    RAISE EXCEPTION 'undo' USING ERRCODE = 'ZZ001';
  EXCEPTION WHEN SQLSTATE 'ZZ001' THEN NULL;
  END;
  IF v_new IS DISTINCT FROM v_orig THEN
    RAISE EXCEPTION 'NG  ⑱ 入れ直した割付が元と違う: 試験 % 症例 %', p_study, p_subject;
  END IF;
  INSERT INTO rt SELECT p_study, coalesce(v_line ->> 'allocation_no', '?'), v_line ->> 'method', (v_line ->> 'stage')::integer;
END $$;

-- 施設 02 の症例は r.crc2、ほかは r.crc1 が割り付ける。割付番号を返す
CREATE FUNCTION pg_temp.alloc(p_study bigint, p_subject bigint) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  c text;
  v text;
BEGIN
  SELECT ss.site_code INTO c FROM subjects s JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
   WHERE s.study_id = p_study AND s.id = p_subject;
  PERFORM pg_temp.ctx(CASE c WHEN '02' THEN 'r.crc2' ELSE 'r.crc1' END, '{9,10}');
  PERFORM pg_temp.roundtrip(p_study, p_subject, CASE c WHEN '02' THEN 'r.crc2' ELSE 'r.crc1' END);
  SELECT out_allocation_no INTO v FROM rand_allocate(p_study, p_subject);
  RETURN v;
END $$;

-- 症例をまとめて登録・割付する。行 = '施設,性別,年齢,ECOG'
CREATE FUNCTION pg_temp.batch(p_study bigint, p_rows text[]) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
  r text;
  p text[];
  n integer := 0;
BEGIN
  FOREACH r IN ARRAY p_rows LOOP
    p := string_to_array(r, ',');
    PERFORM pg_temp.ctx('r.crc1', '{9,10}');
    PERFORM pg_temp.alloc(p_study, pg_temp.prep(p_study, p[1], p[2], p[3], p[4]));
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
-- 架空の症例の並び（施設・性別・年齢・ECOG を規則的に散らす）
CREATE FUNCTION pg_temp.rows(p_n integer, p_seed integer) RETURNS text[]
LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY(SELECT CASE WHEN (g + p_seed) % 3 = 0 THEN '02' ELSE '01' END || ','
                      || CASE WHEN (g * 7 + p_seed) % 5 < 2 THEN 'F' ELSE 'M' END || ','
                      || (30 + (g * 13 + p_seed) % 50) || ',' || ((g + p_seed) % 3)
                 FROM generate_series(1, p_n) g)
$$;

CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
CREATE TEMP TABLE ph (name text PRIMARY KEY, digest text);
GRANT SELECT, INSERT ON k, ph TO edc_app, edc_unblinded;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;
CREATE FUNCTION pg_temp.ph(p_name text) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT digest FROM ph WHERE name = p_name $$;

-- 群（スーパーユーザーで確かめるときだけ使う）
CREATE FUNCTION pg_temp.arm_of(p_study bigint, p_subject bigint) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT x.arm FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
   WHERE a.study_id = p_study AND a.subject_id = p_subject
$$;
-- 設計ごとの割付と群（スーパーユーザー用）
CREATE FUNCTION pg_temp.ra(p_phase text)
RETURNS TABLE (seq integer, allocation_no text, stratum text, levels text[], arm text, u bigint, v bigint,
               block_no integer, block_size integer, block_pos integer, counts jsonb, imbalance jsonb, best jsonb, list_entry_id bigint)
LANGUAGE sql STABLE AS $$
  SELECT a.seq, a.allocation_no, a.stratum, a.levels, x.arm, x.u, x.v, x.block_no, x.block_size, x.block_pos,
         x.counts, x.imbalance, x.best, x.list_entry_id
    FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
   WHERE a.study_id = 9 AND a.design_digest = pg_temp.ph(p_phase)
   ORDER BY a.seq
$$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 9（二重盲検）・試験 10（非盲検）・施設・ロールと付与
--   r.dm    DM（study.read）            r.crc1 施設 01 の CRC（data.entry・rand.allocate。試験 10 も）
--   r.crc2  施設 02 の CRC              r.nop  施設 01 の入力担当（rand.allocate なし）
--   r.inv   施設 01 の責任医師（rand.emergency_unblind）
--   r.stat  非盲検統計担当者（rand.unblinded_view・rand.list_upload）  r.stat2 閲覧だけ（rand.unblinded_view）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{9,10}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['r.dm', 'r.crc1', 'r.crc2', 'r.nop', 'r.inv', 'r.stat', 'r.stat2', 'r.pi']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (9,  'EX-009', '架空試験 9',  'non_gcp', 'double', 10, 'setup'),
  (10, 'EX-010', '架空試験 10', 'non_gcp', 'open',   10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(9) >= 1 AND edc_create_study_partitions(10) >= 1, '準備 試験 9・10 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES
  (9,  'R_DM',    '架空 DM',           '{study.read}',                          true),
  (9,  'R_CRC',   '架空 CRC',          '{data.entry,rand.allocate}',            true),
  (9,  'R_NOP',   '架空 入力担当',     '{data.entry}',                          true),
  (9,  'R_INV',   '架空 責任医師',     '{data.entry,rand.emergency_unblind}',   true),
  (9,  'R_STAT',  '架空 非盲検統計',   '{rand.unblinded_view,rand.list_upload}', false),
  (9,  'R_STAT2', '架空 非盲検閲覧',   '{rand.unblinded_view}',                 false),
  (10, 'R_CRC',   '架空 CRC',          '{data.entry,rand.allocate}',            true);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES
  (9, '01', '架空割付病院A'), (9, '02', '架空割付病院B'), (10, '01', '架空割付病院A');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (9, 'R_PI', '架空 責任医師', '{form.sign}'), (10, 'R_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('r.pi'), ss.study_id, ss.site_id, r.id, 1
  FROM study_sites ss JOIN roles r ON r.study_id = ss.study_id AND r.code = 'R_PI'
 WHERE ss.study_id IN (9, 10);
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id IN (9, 10);
SELECT pg_temp.design(NULL);
SELECT pg_temp.uat_spec(10, pg_temp.spec('EX-010', pg_temp.rz('{"method": "permuted_block", "block_sizes": [2]}')));
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', '{9,10}', 'system');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), v.s, CASE WHEN v.c IS NULL THEN NULL::bigint ELSE pg_temp.site(v.c, v.s) END,
       (SELECT r.id FROM roles r WHERE r.study_id = v.s AND r.code = v.r), 1
  FROM (VALUES ('r.dm', 9, NULL, 'R_DM'), ('r.crc1', 9, '架空割付病院A', 'R_CRC'), ('r.crc2', 9, '架空割付病院B', 'R_CRC'),
               ('r.nop', 9, '架空割付病院A', 'R_NOP'), ('r.inv', 9, '架空割付病院A', 'R_INV'),
               ('r.stat', 9, NULL, 'R_STAT'), ('r.stat2', 9, NULL, 'R_STAT2'),
               ('r.crc1', 10, '架空割付病院A', 'R_CRC')) v(u, s, c, r);
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE study_id IN (9, 10)) = 11, '準備 付与 11 件（責任医師 3 件を含む）');
COMMIT;

-- ---------------------------------------------------------------------
-- ① 前提条件が欠けると割り付けず、何も書かない（DS-09 4.3、14 章）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('s1', pg_temp.prep(9, '01', 'M', '50', '0'));
INSERT INTO k VALUES ('s2', pg_temp.prep(9, '01', 'F', '60', '1'));
INSERT INTO k VALUES ('s3', pg_temp.prep(9, '01', 'M', '70', '2'));
INSERT INTO k VALUES ('s4', pg_temp.prep(9, '01', 'F', '40', '0', true, false));
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status) VALUES (9, pg_temp.ss(9, '01'), 'TEST-001', true, 'enrolled');
INSERT INTO k SELECT 'test1', id FROM subjects WHERE study_id = 9 AND subject_no = 'TEST-001';
SELECT pg_temp.ok((SELECT bool_and(status = 'enrolled') FROM subjects WHERE study_id = 9), '準備 症例は登録時に適格性確認済み（enrolled）');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '55000', '① spec に randomization がなければ割り付けない',
                     'RANDOMIZATION_NOT_CONFIGURED%');
SELECT pg_temp.design('{"method": "permuted_block", "block_sizes": [3]}');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '23514', '① ブロックサイズが割付比の合計の倍数でなければ割り付けない',
                     'RANDOMIZATION_DESIGN_INVALID%倍数%');
SELECT pg_temp.design('{"method": "urn", "block_sizes": [4]}');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '23514', '① 知らない方式では割り付けない', 'RANDOMIZATION_DESIGN_INVALID%');
-- 設計 A: 置換ブロック法（1:1、固定ブロック 4）
SELECT pg_temp.design('{"method": "permuted_block", "block_sizes": [4]}');
INSERT INTO ph VALUES ('A', pg_temp.cur_digest());
COMMIT;

BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}', 'mcp');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '42501', '① MCP からは割り付けられない（画面だけ。決定 11）', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.nop', '{9,10}');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '42501', '① 症例の施設で rand.allocate がなければ割り付けられない',
                     '%rand.allocate%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc2', '{9,10}');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '42501', '① 別の施設の CRC は割り付けられない', '%rand.allocate%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{10}');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s1'))$$, '42501', '① 試験スコープ外の試験では割り付けられない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('test1'))$$, '42501', '① UAT のテスト症例（TEST-）は割り付けない', '%テスト症例%');
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() WHERE study_id = 9 AND id = pg_temp.k('s2');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s2'))$$, '55000', '① 適格性確認済み（enrolled）でない症例は割り付けない', 'NOT_ELIGIBLE%');
UPDATE form_instances fi SET entry_status = 'in_progress'
  FROM event_instances ei WHERE fi.study_id = 9 AND ei.study_id = 9 AND ei.id = fi.event_instance_id
   AND ei.subject_id = pg_temp.k('s3') AND fi.form_oid = 'IE';
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s3'))$$, '55000', '① 適格性のフォームが入力完了でなければ割り付けない',
                     'ELIGIBILITY_INCOMPLETE%');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('s4'))$$, '55000', '① 割付の Visit が開始されていなければ割り付けない',
                     'TRIGGER_EVENT_MISSING%');
SELECT pg_temp.ok((SELECT count(*) FROM allocations WHERE study_id = 9) = 0
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 9 AND action = 'subject.randomize') = 0
                  AND (SELECT status = 'enrolled' AND randomized_on IS NULL FROM subjects WHERE study_id = 9 AND id = pg_temp.k('s1')),
                  '① 失敗した割付は何も書かない（割付の記録・監査証跡・症例の状態）');
COMMIT;

-- ---------------------------------------------------------------------
-- ② 割付すると割付番号・割付日が入り、症例が randomized になる。監査証跡に群が出ない。二重の割付はできない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ok(pg_temp.alloc(9, pg_temp.k('s1')) = 'R0001', '② 割付番号は R ＋割付順（R0001）');
SELECT pg_temp.ok((SELECT status = 'randomized' AND randomized_on = pg_temp.today() FROM subjects WHERE study_id = 9 AND id = pg_temp.k('s1'))
                  AND (SELECT allocated_on = pg_temp.today() AND seq = 1 AND stratum = '*' AND method = 'permuted_block'
                              AND allocated_by = pg_temp.uid('r.crc1') AND levels = '{}'
                         FROM allocations WHERE study_id = 9 AND subject_id = pg_temp.k('s1')),
                  '② 症例は randomized、割付日（SYS.RANDDT）は施設の今日。割付の記録に実行者・方式・層');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(e.channel = 'web' AND e.origin = 'human' AND e.target_ref = 'R0001'
                                               AND e.new_value ->> 'status' = 'randomized' AND NOT (e.new_value ? 'arm')
                                               AND NOT (e.new_value ? 'counts') AND e.new_value::text NOT LIKE '%"u"%')
                     FROM audit_events e WHERE e.study_id = 9 AND e.action = 'subject.randomize'),
                  '② 監査証跡 subject.randomize に割付番号・状態があり、群・割付数・乱数値はない');
SELECT pg_temp.fails($$SELECT pg_temp.alloc(9, pg_temp.k('s1'))$$, '55000', '② 割付済みの症例は割り付けない', 'ALREADY_RANDOMIZED%');
SELECT pg_temp.ok(pg_temp.batch(9, ARRAY['01,M,40,0', '02,F,55,1', '01,F,62,0', '02,M,71,2', '01,M,45,1', '02,F,38,0', '01,M,66,1']) = 7,
                  '② 続けて 7 例を割り付けられる（施設 01 と 02）');
SELECT pg_temp.ok((SELECT array_agg(allocation_no ORDER BY seq) FROM allocations WHERE study_id = 9)
                  = ARRAY['R0001', 'R0002', 'R0003', 'R0004', 'R0005', 'R0006', 'R0007', 'R0008'], '② 割付番号は割付順に連続する');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ edc_app は群・乱数値・割付表を読めず、unblinded スキーマを使えない。割付日を書けない。記録は変えられない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.ok(NOT has_schema_privilege('edc_app', 'unblinded', 'USAGE') AND has_schema_privilege('edc_unblinded', 'unblinded', 'USAGE'),
                  '③ unblinded スキーマは edc_unblinded だけが使える');
SELECT pg_temp.fails($$SELECT * FROM unblinded.allocation_arms$$, '42501', '③ edc_app は群の記録を読めない');
SELECT pg_temp.fails($$SELECT * FROM unblinded.rand_replay$$, '42501', '③ edc_app は再計算用の記録を読めない');
SELECT pg_temp.ok((SELECT count(*) FROM allocations WHERE study_id = 9) = 8
                  AND NOT EXISTS (SELECT 1 FROM information_schema.columns
                                   WHERE table_schema = 'public' AND table_name = 'allocations' AND column_name IN ('arm', 'u', 'v', 'counts')),
                  '③ edc_app は割付の記録（群なし）を読める。群・乱数値・割付数の列はない');
SELECT pg_temp.fails($$UPDATE subjects SET randomized_on = pg_temp.today() WHERE study_id = 9 AND id = pg_temp.k('s3')$$, '42501',
                     '③ アプリは割付日を書けない（割付日は割付でしか入らない）');
SELECT pg_temp.fails($$INSERT INTO allocations (study_id, subject_id, seq, allocation_no, allocated_on, allocated_by, method, rand_id, design_digest,
                         study_version_id, event_instance_id, stratum, levels, factors, request_id)
                       SELECT 9, pg_temp.k('s3'), 99, 'R0099', pg_temp.today(), 1, 'permuted_block', 'R1', repeat('0', 64),
                              edc_study_version_id(9), 1, '*', '{}', '[]', current_setting('app.request_id')$$, '42501',
                     '③ アプリは割付の記録を直接書けない');
SELECT pg_temp.fails($$UPDATE allocations SET stratum = 'x' WHERE study_id = 9$$, '42501', '③ アプリは割付の記録を変えられない');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[]', repeat('a', 64), '架空の理由です')$$, '42501', '③ edc_app は割付表を登録できない');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('s1'), '架空の理由です', now())$$, '42501',
                     '③ edc_app は緊急キーオープンを呼べない（非盲検の接続だけ）');
SELECT pg_temp.fails($$SELECT rand_pick(0, 0, 1, '{1}')$$, '42501', '③ 計算の部品はアプリに与えない');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$UPDATE allocations SET stratum = 'x' WHERE study_id = 9$$, '42501', '③ 所有者の権限でも割付の記録は変えられない（トリガ）');
SELECT pg_temp.fails($$DELETE FROM unblinded.allocation_arms WHERE study_id = 9$$, '42501', '③ 群の記録は消せない（トリガ）');
-- 計算の部品（5.2、5.4）
SELECT pg_temp.ok(rand_pick(0, 0, 281474976710656, '{1,1}') = 1 AND rand_pick(140737488355327, 0, 281474976710656, '{1,1}') = 1
                  AND rand_pick(140737488355328, 0, 281474976710656, '{1,1}') = 2 AND rand_pick(0, 0, 281474976710656, '{0,1}') = 2
                  AND rand_pick(281474976710655, 0, 281474976710656, '{2,0,1}') = 3,
                  '③ 重み付きの選択: 区間の境目どおり。重み 0 の群は選ばれない');
SELECT pg_temp.ok(rand_imbalance('range', '{3,1,2}') = 2 AND rand_imbalance('variance', '{1,2,3}') = 6
                  AND rand_imbalance('marginal_sum', '{1,2,4}') = 6,
                  '③ 不均衡の分子: range = max−min、variance = K·Σx²−(Σx)²、marginal_sum = Σ|差|');
SELECT pg_temp.ok((SELECT bool_and(u BETWEEN 0 AND 281474976710655) AND count(DISTINCT u) = 200 FROM (SELECT rand_u48() u FROM generate_series(1, 200)) t),
                  '③ 乱数は 48 ビットの範囲で、200 回で重ならない');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ④ 置換ブロック法（固定・可変）: 各ブロックで割付比どおりにそろう。設計を替えると新しい設計の割付だけを数える（UAT）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.design(pg_temp.arms('A:2,B:1') || '{"method": "permuted_block", "block_sizes": [3, 6]}');
INSERT INTO ph VALUES ('B', pg_temp.cur_digest());
SELECT pg_temp.ok(pg_temp.batch(9, pg_temp.rows(12, 1)) = 12, '④ 可変ブロック（2:1、ブロック 3・6）で 12 例を割り付けられる');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(n = 4 AND na = 2 AND nb = 2 AND pos AND vs)
                     FROM (SELECT block_no, count(*) n, count(*) FILTER (WHERE arm = 'A') na, count(*) FILTER (WHERE arm = 'B') nb,
                                  array_agg(block_pos ORDER BY seq) = ARRAY[1, 2, 3, 4] pos,
                                  bool_and((v IS NOT NULL) = (block_pos = 1) AND block_size = 4) vs
                             FROM pg_temp.ra('A') GROUP BY block_no) b),
                  '④ 固定ブロック（1:1、4）: 8 例は 2 ブロック、各ブロック A 2・B 2、ブロックの最初だけ v がある');
SELECT pg_temp.ok((SELECT block_no = 1 AND block_pos = 1 AND v IS NOT NULL FROM pg_temp.ra('B') ORDER BY seq LIMIT 1)
                  AND (SELECT min(seq) = 9 FROM pg_temp.ra('B')),
                  '④ 設計を替えると（UAT）新しい設計の割付だけを数える（ブロック 1 から。割付順は続く）');
SELECT pg_temp.ok((SELECT bool_and(block_size IN (3, 6) AND na * 3 <= block_size * 2 AND nb * 3 <= block_size
                                   AND (n < block_size OR (na * 3 = block_size * 2 AND nb * 3 = block_size)))
                     FROM (SELECT block_no, max(block_size) block_size, count(*) n,
                                  count(*) FILTER (WHERE arm = 'A') na, count(*) FILTER (WHERE arm = 'B') nb
                             FROM pg_temp.ra('B') GROUP BY block_no) b),
                  '④ 可変ブロック: ブロックサイズは 3 か 6、埋まったブロックは A:B = 2:1、途中のブロックも枠を超えない');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑤ 層別ブロック法（性別と SYS.SITE）: 層ごとにブロックが進む。因子の入力・水準の確認
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.design('{"method": "stratified_block", "block_sizes": [2], "factors": [{"item": "STR.SEX"}, {"item": "SYS.SITE"}]}');
INSERT INTO ph VALUES ('C', pg_temp.cur_digest());
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('c_inc', pg_temp.prep(9, '01', 'M', '50', '0', false));
INSERT INTO k VALUES ('c_nd', pg_temp.prep(9, '01', NULL, '50', '0'));
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, state)
SELECT 9, fi.id, 'STR', 1, 'SEX', NULL, 'not_done'
  FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
 WHERE fi.study_id = 9 AND ei.subject_id = pg_temp.k('c_nd') AND fi.form_oid = 'STR';
INSERT INTO k VALUES ('c_bar', pg_temp.prep(9, '01', 'M|F', '50', '0'));
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('c_inc'))$$, '55000', '⑤ 因子のフォームが入力完了でなければ割り付けない',
                     'FACTOR_INCOMPLETE%入力完了%');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('c_nd'))$$, '55000', '⑤ 因子が未実施なら割り付けない', 'FACTOR_INCOMPLETE%値がありません%');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('c_bar'))$$, '23514', '⑤ 水準が決まらない値（| を含む）では割り付けない',
                     'FACTOR_LEVEL_UNDETERMINED%');
SELECT pg_temp.ok(pg_temp.batch(9, ARRAY['01,M,40,0', '01,M,41,0', '01,F,42,0', '02,M,43,0', '01,M,44,0', '02,F,45,0',
                                         '02,M,46,0', '01,F,47,0', '02,F,48,0', '01,M,49,0', '02,M,50,0', '02,F,51,0']) = 12,
                  '⑤ 層別ブロック法で 12 例を割り付けられる');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT array_agg(DISTINCT stratum ORDER BY stratum) FROM pg_temp.ra('C'))
                  = ARRAY['STR.SEX=F|SYS.SITE=01', 'STR.SEX=F|SYS.SITE=02', 'STR.SEX=M|SYS.SITE=01', 'STR.SEX=M|SYS.SITE=02'],
                  '⑤ 層の名前は 項目=水準 を因子の順に | でつないだもの（施設を含む 4 層）');
SELECT pg_temp.ok((SELECT bool_and(bpos AND (n < 2 OR (na = 1 AND nb = 1)))
                     FROM (SELECT stratum, block_no, count(*) n, count(*) FILTER (WHERE arm = 'A') na, count(*) FILTER (WHERE arm = 'B') nb,
                                  array_agg(block_pos ORDER BY seq) = (ARRAY[1, 2])[1:count(*)] bpos
                             FROM pg_temp.ra('C') GROUP BY stratum, block_no) b)
                  AND (SELECT bool_and(nb = mx) FROM (SELECT stratum, count(DISTINCT block_no) nb, max(block_no) mx FROM pg_temp.ra('C') GROUP BY stratum) s),
                  '⑤ ブロックは層ごとに 1 から進み、埋まったブロックは A 1・B 1');
SELECT pg_temp.ok((SELECT bool_and(a.levels = ARRAY[a.factors -> 0 ->> 'value', ss.site_code]
                                   AND a.factors -> 0 ?& ARRAY['fi', 'id', 'v', 'level'] AND a.factors -> 1 ->> 'item' = 'SYS.SITE'
                                   AND NOT (a.factors -> 1 ? 'id'))
                     FROM allocations a JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
                     JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
                    WHERE a.study_id = 9 AND a.design_digest = pg_temp.ph('C')),
                  '⑤ 因子の値・水準・使った値の版（フォームの記録・値の ID・版）を記録し、SYS.SITE は症例の施設');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑥ 最小化法（2:1 range、3 群 variance・重み、1:2:1 marginal_sum）: 記録した不均衡スコアと最小の群。p_best = 1 なら常に最小の群
--    （計算の正しさは verify_replay.py が独立に再計算して確かめる）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.design(pg_temp.arms('A:2,B:1') || '{"method": "minimization",
  "factors": [{"item": "STR.SEX"},
              {"item": "STR.AGE", "levels": [{"code": "<65", "condition": "STR.AGE < 65"}, {"code": ">=65", "condition": "STR.AGE >= 65"}]}],
  "minimization": {"imbalance": "range", "p_best": 0.8}}');
INSERT INTO ph VALUES ('D', pg_temp.cur_digest());
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('d_age', pg_temp.prep(9, '01', 'M', '不明', '0'));
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('d_age'))$$, '23514', '⑥ 数の条件に数でない値は合わず、水準が決まらない',
                     'FACTOR_LEVEL_UNDETERMINED%');
SELECT pg_temp.ok(pg_temp.batch(9, pg_temp.rows(15, 2)) = 15, '⑥ 最小化法（2:1、range、p_best 0.8）で 15 例');

SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.design(pg_temp.arms('A:1,B:1,C:1') || '{"method": "minimization",
  "factors": [{"item": "STR.SEX", "weight": 1.5},
              {"item": "STR.AGE", "levels": [{"code": "<65", "condition": "STR.AGE < 65"}, {"code": ">=65", "condition": "STR.AGE >= 65"}]}],
  "minimization": {"imbalance": "variance", "p_best": 1}}');
INSERT INTO ph VALUES ('E', pg_temp.cur_digest());
SELECT pg_temp.ok(pg_temp.batch(9, pg_temp.rows(9, 3)) = 9, '⑥ 最小化法（3 群、variance、重み 1.5、p_best 1）で 9 例');

SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.design(pg_temp.arms('A:1,B:2,C:1') || '{"method": "minimization",
  "factors": [{"item": "STR.SEX"}, {"item": "SYS.SITE"},
              {"item": "STR.ECOG", "levels": [{"code": "0", "condition": "STR.ECOG in [0]"}, {"code": "1-2", "condition": "STR.ECOG in [1, 2]"}]}],
  "minimization": {"imbalance": "marginal_sum", "p_best": 0.9}}');
INSERT INTO ph VALUES ('F', pg_temp.cur_digest());
SELECT pg_temp.ok(pg_temp.batch(9, pg_temp.rows(12, 4)) = 12, '⑥ 最小化法（1:2:1、marginal_sum、因子 3 つ）で 12 例');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT bool_and(u IS NOT NULL AND jsonb_array_length(best) >= 1 AND imbalance ?& ARRAY['A', 'B']
                                   AND jsonb_array_length(counts) = 2 AND levels[2] IN ('<65', '>=65') AND block_no IS NULL)
                     FROM pg_temp.ra('D')),
                  '⑥ 2:1 range: 乱数・不均衡スコア（群ごと）・最小の群・因子ごとの割付数を記録する');
SELECT pg_temp.ok((SELECT bool_and(best ? arm) AND count(*) = 9 FROM pg_temp.ra('E')),
                  '⑥ p_best = 1 なら常に不均衡が最小の群に割り付ける');
SELECT pg_temp.ok((SELECT bool_and(imbalance ->> 'A' ~ '^[0-9]+\.[0-9]{10}$') FROM pg_temp.ra('E'))
                  AND (SELECT bool_and(levels[2] IN ('01', '02') AND levels[3] IN ('0', '1-2') AND jsonb_array_length(counts) = 3)
                         FROM pg_temp.ra('F')),
                  '⑥ 不均衡スコアは小数第 10 位までの文字列。SYS.SITE と in [...] の水準を因子にできる');
SELECT pg_temp.ok((SELECT (counts -> 0 ->> 'A')::int + (counts -> 0 ->> 'B')::int = 0 FROM pg_temp.ra('D') ORDER BY seq LIMIT 1),
                  '⑥ 新しい設計の最初の割付は割付数 0 から数える');
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "*", "seq": 1, "arm": "A"}]', repeat('a', 64), '架空の割付表の登録')$$, '55000',
                     '⑦ 割付表方式でない設計では割付表を登録できない', 'RANDOMIZATION_NOT_LIST%');
COMMIT;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑦ 割付表方式: 表の順・割付番号・層・尽きたらエラー・使用中止・登録の検査・登録できる人
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.design('{"method": "list", "factors": [{"item": "STR.SEX"}]}');
INSERT INTO ph VALUES ('G', pg_temp.cur_digest());
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('g_m0', pg_temp.prep(9, '01', 'M', '50', '0'));
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('g_m0'))$$, '55000', '⑦ 割付表がなければ割り付けない', 'RANDOMIZATION_LIST_EXHAUSTED%');
COMMIT;

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}');
INSERT INTO k VALUES ('L1', rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 1, "arm": "A"}, {"stratum": "STR.SEX=M", "seq": 2, "arm": "B"},
                                                  {"stratum": "STR.SEX=M", "seq": 3, "arm": "B"}, {"stratum": "STR.SEX=F", "seq": 1, "arm": "B"},
                                                  {"stratum": "STR.SEX=F", "seq": 2, "arm": "A"}]', repeat('a', 64), '架空の割付表 1 を登録する'));
INSERT INTO k VALUES ('L2', rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 1, "arm": "A", "rand_no": "K-101"},
                                                  {"stratum": "STR.SEX=M", "seq": 2, "arm": "B", "rand_no": "K-102"}]', repeat('b', 64),
                                             '架空の割付表 2（印刷済みの番号）を登録する'));
INSERT INTO k VALUES ('L3', rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=F", "seq": 1, "arm": "A"}]', repeat('c', 64), '架空の割付表 3 を登録する'));
SELECT pg_temp.ok((SELECT count(*) FROM unblinded.allocation_list_entries WHERE study_id = 9) = 8
                  AND (SELECT row_count = 5 AND uploaded_by = pg_temp.uid('r.stat') FROM unblinded.allocation_lists WHERE id = pg_temp.k('L1')),
                  '⑦ 非盲検統計担当者が割付表を登録できる（行数・登録者）');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "Z"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ spec にない群は登録できない', '%arms%');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.AGE=M", "seq": 9, "arm": "A"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ 層の名前の因子が spec と違えば登録できない');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "*", "seq": 9, "arm": "A"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ 因子のある設計に * の層は登録できない');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 1, "arm": "A"}, {"stratum": "STR.SEX=M", "seq": 1, "arm": "B"}]',
                                               repeat('d', 64), '架空の誤った表')$$, '23514', '⑦ 層の中の順番が重なれば登録できない', '%重なって%');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A"}]', repeat('d', 64), '短い')$$,
                     '23514', '⑦ 理由（5 文字以上）がなければ登録できない');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A", "rand_no": "K-201"},
                                                    {"stratum": "STR.SEX=M", "seq": 10, "arm": "B"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ 割付番号は全行に書くか書かないか', '%すべての行%');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A", "rand_no": "K-101"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ 既存の表の割付番号と重なれば登録できない', '%重なって%');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A", "rand_no": "R0001"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ R＋数字の割付番号（システムの番号）は使えない');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A", "note": "x"}]', repeat('d', 64), '架空の誤った表')$$,
                     '23514', '⑦ 知らない列があれば登録できない');
SELECT pg_temp.ok((SELECT count(*) = 3 AND bool_and(NOT (new_value ? 'arm') AND new_value ? 'rows' AND new_value::text NOT LIKE '%STR.SEX%')
                     FROM audit_events WHERE study_id = 9 AND action = 'rand.list_upload'),
                  '⑦ 監査証跡には行数・ファイルの SHA-256 だけ（群・層を書かない）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.stat2', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A"}]', repeat('d', 64), '架空の割付表の登録')$$,
                     '42501', '⑦ rand.list_upload がなければ登録できない', '%rand.list_upload%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}', 'mcp');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'R1', '[{"stratum": "STR.SEX=M", "seq": 9, "arm": "A"}]', repeat('d', 64), '架空の割付表の登録')$$,
                     '42501', '⑦ 割付表は MCP から登録できない（URS-RND-010）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}');
SELECT rand_list_retire(9, pg_temp.k('L3'), '架空の誤登録のため使用中止');
SELECT pg_temp.ok((SELECT retired_at IS NOT NULL AND retired_by = pg_temp.uid('r.stat') FROM unblinded.allocation_lists WHERE id = pg_temp.k('L3')),
                  '⑦ まだ使っていない表は使用中止にできる');
SELECT pg_temp.fails($$SELECT rand_list_retire(9, pg_temp.k('L3'), '架空の再度の使用中止')$$, '55000', '⑦ 使用中止済みの表は再度中止できない');
COMMIT;
SET ROLE edc_app;

BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.ok(pg_temp.alloc(9, pg_temp.k('g_m0')) ~ '^R[0-9]{4}$', '⑦ 表を登録すると割り付けられる');
SELECT pg_temp.ok(pg_temp.batch(9, ARRAY['01,M,40,0', '02,M,41,0', '01,M,42,0', '02,M,43,0', '01,F,44,0', '02,F,45,0']) = 6,
                  '⑦ 男性 4 例・女性 2 例を続けて割り付けられる');
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('g_m9', pg_temp.prep(9, '01', 'M', '50', '0'));
INSERT INTO k VALUES ('g_f9', pg_temp.prep(9, '01', 'F', '50', '0'));
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('g_m9'))$$, '55000', '⑦ 層の行が尽きたら割り付けない', 'RANDOMIZATION_LIST_EXHAUSTED%STR.SEX=M%');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('g_f9'))$$, '55000', '⑦ 使用中止の表の行は使わない', 'RANDOMIZATION_LIST_EXHAUSTED%STR.SEX=F%');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT array_agg(arm ORDER BY seq) FROM pg_temp.ra('G') WHERE stratum = 'STR.SEX=M') = ARRAY['A', 'B', 'B', 'A', 'B']
                  AND (SELECT array_agg(arm ORDER BY seq) FROM pg_temp.ra('G') WHERE stratum = 'STR.SEX=F') = ARRAY['B', 'A'],
                  '⑦ 層ごとに「表の登録順 → 表の中の順番」で割り付ける');
SELECT pg_temp.ok((SELECT array_agg(allocation_no ORDER BY seq) FROM pg_temp.ra('G') WHERE stratum = 'STR.SEX=M' AND list_entry_id IN
                     (SELECT id FROM unblinded.allocation_list_entries WHERE list_id = pg_temp.k('L2'))) = ARRAY['K-101', 'K-102']
                  AND (SELECT bool_and(u IS NULL AND v IS NULL) FROM pg_temp.ra('G')),
                  '⑦ 表に割付番号があればそれを割付番号にする。割付表方式は乱数を使わない');
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_list_retire(9, pg_temp.k('L1'), '架空の使用中止の試み')$$, '55000', '⑦ 割付に使った表は使用中止にできない',
                     '%使われている%');
COMMIT;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑧ 水準の判定（数・文字・and・in、合わない・重なる）と、使えない条件
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.ok(edc_rand_level('{"item": "STR.AGE", "levels": [{"code": "<65", "condition": "STR.AGE < 65"},
                                                                 {"code": ">=65", "condition": "STR.AGE >= 65"}]}', '64.5') = '<65'
                  AND edc_rand_level('{"item": "STR.AGE", "levels": [{"code": "<65", "condition": "STR.AGE < 65"},
                                                                     {"code": ">=65", "condition": "STR.AGE >= 65"}]}', '65') = '>=65'
                  AND edc_rand_level('{"item": "STR.AGE", "levels": [{"code": "<65", "condition": "STR.AGE < 65"},
                                                                     {"code": ">=65", "condition": "STR.AGE >= 65"}]}', 'abc') IS NULL,
                  '⑧ 数の比較（境界の 65 を含む）。数でない値はどの水準にも合わない');
SELECT pg_temp.ok(edc_rand_level('{"item": "STR.SEX", "levels": [{"code": "m", "condition": "STR.SEX == ''M''"},
                                                                 {"code": "f", "condition": "STR.SEX in [''F'', ''W'']"}]}', 'W') = 'f'
                  AND edc_rand_level('{"item": "STR.SEX", "levels": [{"code": "m", "condition": "STR.SEX == ''M''"},
                                                                     {"code": "f", "condition": "STR.SEX in [''F'', ''W'']"}]}', 'M') = 'm',
                  '⑧ 文字の比較と in [...]');
SELECT pg_temp.ok(edc_rand_level('{"item": "STR.AGE", "levels": [{"code": "mid", "condition": "STR.AGE >= 40 and STR.AGE < 65"},
                                                                 {"code": "young", "condition": "STR.AGE < 40"}]}', '50') = 'mid'
                  AND edc_rand_level('{"item": "STR.AGE", "levels": [{"code": "mid", "condition": "STR.AGE >= 40 and STR.AGE < 65"},
                                                                     {"code": "young", "condition": "STR.AGE < 40"}]}', '70') IS NULL,
                  '⑧ and でつないだ条件。どの水準にも合わなければ null（FACTOR_LEVEL_UNDETERMINED）');
SELECT pg_temp.ok(edc_rand_level('{"item": "STR.AGE", "levels": [{"code": "a", "condition": "STR.AGE >= 0"},
                                                                 {"code": "b", "condition": "STR.AGE < 100"}]}', '50') IS NULL
                  AND edc_rand_level('{"item": "STR.SEX"}', 'M') = 'M' AND edc_rand_level('{"item": "STR.SEX"}', NULL) IS NULL,
                  '⑧ 2 つの水準に合う値は null（水準の重なり）。levels がなければ値が水準');
SELECT pg_temp.fails($$SELECT edc_rand_cond('STR.AGE', 'STR.AGE + 1 > 3', '1')$$, '23514', '⑧ 計算を含む条件は使えない', 'RANDOMIZATION_DESIGN_INVALID%');
SELECT pg_temp.fails($$SELECT edc_rand_cond('STR.AGE', 'DM.AGE < 3', '1')$$, '23514', '⑧ 因子以外の項目を使う条件は使えない');
SELECT pg_temp.fails($$SELECT edc_rand_cond('STR.AGE', 'STR.AGE < 3 or STR.AGE > 9', '1')$$, '23514', '⑧ or は使えない（水準を分ける）');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.rz('{"method": "minimization", "factors": [{"item": "STR.AGE",
                         "levels": [{"code": "x", "condition": "STR.SEX == ''M''"}]}], "minimization": {"p_best": 0.8}}'))$$,
                     '23514', '⑧ 設計の確認: 水準の条件が別の項目を使えば誤り');
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.rz('{"method": "minimization", "factors": [{"item": "STR.SEX"}], "minimization": {"p_best": 0.5}}'))$$,
                     '23514', '⑧ 設計の確認: p_best は 0.5 より大きい', '%p_best%');
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.rz('{"method": "minimization", "factors": [{"item": "STR.SEX", "weight": 0}], "minimization": {"p_best": 0.8}}'))$$,
                     '23514', '⑧ 設計の確認: 重みは正の数');
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.rz('{"method": "stratified_block", "block_sizes": [2], "factors": [{"item": "SYS.RANDDT"}]}'))$$,
                     '23514', '⑧ 設計の確認: 因子のシステム値は SYS.SITE だけ');
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.rz('{"method": "stratified_block", "block_sizes": [2]}'))$$,
                     '23514', '⑧ 設計の確認: 層別ブロック法には因子が要る');
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.arms('A:1,A:1') || pg_temp.rz('{"method": "list"}') - 'arms' || pg_temp.arms('A:1,A:1'))$$,
                     '23514', '⑧ 設計の確認: 群のコードの重複');
SELECT pg_temp.fails($$SELECT rand_check_design(pg_temp.rz('{"method": "stratified_block", "block_sizes": [2], "factors": [{"item": "STR.SEX",
                         "levels": [{"code": "a|b", "condition": "STR.SEX == ''M''"}]}]}'))$$,
                     '23514', '⑧ 設計の確認: 水準のコードに | は使えない');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑨ 本番では、最初の割付の後に設計が変わっていたら割付を止める（UAT では新しい設計だけを数える: ④）
-- ---------------------------------------------------------------------
RESET ROLE;
UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('prod1', pg_temp.prep(9, '01', 'M', '50', '0'));
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(9, pg_temp.k('prod1'))$$, '55000', '⑨ 本番で既存の割付と設計が違えば割り付けない',
                     'RANDOMIZATION_DESIGN_CHANGED%');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑩ 緊急キーオープン（権限・理由・再認証の期限・記録・その症例の群だけ）と、非盲検試験の群の表示（MCP は不可）
-- ---------------------------------------------------------------------
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.inv', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('s1'), '急', now())$$, '23514', '⑩ 理由（5 文字以上）がなければ開示しない');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('s1'), '架空の重篤な有害事象のため', now() - interval '10 minutes')$$,
                     '42501', '⑩ 署名の再認証から 5 分を過ぎたら開示しない', 'REAUTH_REQUIRED%');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('s2'), '架空の重篤な有害事象のため', now())$$, '55000',
                     '⑩ 割り付けていない症例は開示できない', 'NOT_RANDOMIZED%');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, (SELECT a.subject_id FROM allocations a JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
                                                          WHERE a.study_id = 9 AND s.subject_no LIKE '02-%' ORDER BY a.seq LIMIT 1),
                                                     '架空の重篤な有害事象のため', now())$$,
                     '42501', '⑩ 別の施設の症例は開示できない', '%rand.emergency_unblind%');
SELECT pg_temp.ok((SELECT u.out_arm FROM rand_emergency_unblind(9, pg_temp.k('s1'), '架空の重篤な有害事象のため', now()) u)
                  = pg_temp.arm_of(9, pg_temp.k('s1')),
                  '⑩ 施設の権限者は、その症例の群を開示できる');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(unblinded_by = pg_temp.uid('r.inv') AND reason = '架空の重篤な有害事象のため')
                     FROM unblinding_events WHERE study_id = 9)
                  AND (SELECT count(*) = 1 AND bool_and(actor_id = pg_temp.uid('r.inv') AND returned ->> 'allocation_no' = 'R0001')
                         FROM access_logs WHERE study_id = 9 AND event = 'emergency_unblind')
                  AND (SELECT count(*) = 1 AND bool_and(reason = '架空の重篤な有害事象のため' AND NOT (new_value ? 'arm') AND target_ref = 'R0001')
                         FROM audit_events WHERE study_id = 9 AND action = 'subject.emergency_unblind'),
                  '⑩ 開示の記録・アクセスログ・監査証跡（理由あり、群なし）を書く');
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.inv', '{9,10}', 'mcp');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('s1'), '架空の重篤な有害事象のため', now())$$, '42501', '⑩ MCP からは開示できない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('s1'), '架空の重篤な有害事象のため', now())$$, '42501',
                     '⑩ rand.emergency_unblind がなければ開示できない', '%rand.emergency_unblind%');
COMMIT;
SET ROLE edc_app;

BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('o1', pg_temp.prep(10, '01', 'M', '50', '0'));
SELECT pg_temp.ok(pg_temp.alloc(10, pg_temp.k('o1')) = 'R0001', '⑩ 試験 10（非盲検）でも割り付けられる（割付番号は試験ごと）');
INSERT INTO k VALUES ('o1_arm_ok', CASE WHEN (SELECT o.out_arm FROM rand_open_arm(10, pg_temp.k('o1')) o) IN ('A', 'B') THEN 1 ELSE 0 END);
SELECT pg_temp.fails($$SELECT rand_open_arm(9, pg_temp.k('s1'))$$, '42501', '⑩ 盲検試験の群は施設の画面にも出さない', '%盲検%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}', 'mcp');
SELECT pg_temp.fails($$SELECT rand_open_arm(10, pg_temp.k('o1'))$$, '42501', '⑩ 非盲検試験でも群は MCP に出さない', '%MCP%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_open_arm(10, pg_temp.k('o1'))$$, '42501', '⑩ その試験の権限がない人には群を出さない');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok(pg_temp.k('o1_arm_ok') = 1, '⑩ 非盲検試験では施設の画面に群を表示できる（rand_open_arm）');
SELECT pg_temp.ok((SELECT pg_temp.arm_of(10, pg_temp.k('o1')) IN ('A', 'B')), '⑩ 試験 10 の群の記録がある');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑪ 層別因子の不一致の一覧（割付はそのまま、不一致を記録する。決定 1）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k SELECT 'mm_item', (a.factors -> 0 ->> 'id')::bigint FROM allocations a
 WHERE a.study_id = 9 AND a.design_digest = pg_temp.ph('C') AND a.levels = ARRAY['M', '01'] ORDER BY a.seq LIMIT 1;
INSERT INTO k SELECT 'mm_subj', a.subject_id FROM allocations a
 WHERE a.study_id = 9 AND a.design_digest = pg_temp.ph('C') AND a.levels = ARRAY['M', '01'] ORDER BY a.seq LIMIT 1;
SELECT set_config('app.reason', '架空の訂正（転記の誤り）', true);
UPDATE item_data SET value = 'F' WHERE study_id = 9 AND id = pg_temp.k('mm_item');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(subject_id = pg_temp.k('mm_subj') AND item = 'STR.SEX' AND rand_value = 'M' AND rand_level = 'M'
                                                    AND current_value = 'F' AND current_level = 'F' AND current_version = 2 AND level_changed)
                     FROM rand_factor_mismatches(9)),
                  '⑪ 割付時の値と今の値が違う症例を、両方の値と水準・今の版とともに一覧にする');
SELECT pg_temp.ok((SELECT levels = ARRAY['M', '01'] AND factors -> 0 ->> 'value' = 'M' FROM allocations WHERE study_id = 9 AND subject_id = pg_temp.k('mm_subj')),
                  '⑪ 割付の記録（割付時の値と水準）は変わらない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ リプレイ検証の結果の記録（群なし）
-- ---------------------------------------------------------------------
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}');
SELECT pg_temp.ok(rand_verification_record(9, 'R1', 'manual', (SELECT max(seq) FROM allocations WHERE study_id = 9),
                                           (SELECT count(*)::integer FROM allocations WHERE study_id = 9), 'match', NULL,
                                           's3://unblinded/EX-009/replay_manual.txt') > 0,
                  '⑫ 非盲検統計担当者は求めたときの検証の結果を記録できる');
SELECT pg_temp.fails($$SELECT rand_verification_record(9, 'R1', 'nightly', 1, 1, 'match', NULL, NULL)$$, '42501', '⑫ 毎晩の検証の結果は画面からは記録できない');
SELECT pg_temp.fails($$SELECT rand_verification_record(9, 'R1', 'manual', 1, 1, 'mismatch', NULL, NULL)$$, '23514', '⑫ 不一致には最初に違った割付順が要る');
SELECT pg_temp.fails($$SELECT rand_verification_record(9, 'R1', 'manual', 9999, 1, 'match', NULL, NULL)$$, '23514', '⑫ 記録にない割付順までは検証できない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', '{9,10}', 'system');
SELECT pg_temp.ok(rand_verification_record(9, 'R1', 'nightly', (SELECT max(seq) FROM allocations WHERE study_id = 9),
                                           (SELECT count(*)::integer FROM allocations WHERE study_id = 9), 'mismatch', 3, NULL) > 0,
                  '⑫ worker（経路 system）は毎晩の検証の結果を記録できる');
COMMIT;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.ok((SELECT count(*) = 2 AND count(*) FILTER (WHERE kind = 'nightly' AND run_by = 1 AND first_mismatch_seq = 3) = 1
                     FROM rand_verifications WHERE study_id = 9),
                  '⑫ 検証の結果（群なし）はアプリからも読める');
SELECT pg_temp.fails($$SELECT rand_verification_record(9, 'R1', 'manual', 1, 1, 'match', NULL, NULL)$$, '42501', '⑫ edc_app は検証の結果を記録できない');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑰ シミュレーション（DS-09 11 章。2026-12-21）: 依頼は rand.unblinded_view を持つ人が画面から、結果は worker。想定の形を確かめる
-- ---------------------------------------------------------------------
CREATE TEMP TABLE sim_v AS
SELECT (SELECT max(id) FROM study_versions WHERE study_id = 9 AND spec_json #>> '{randomization,minimization,imbalance}' = 'marginal_sum') AS mz,
       (SELECT max(id) FROM study_versions WHERE study_id = 9 AND spec_json #>> '{randomization,method}' = 'list') AS lst;
GRANT SELECT ON sim_v TO edc_app;
CREATE FUNCTION pg_temp.sim_a(p_extra jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT '{"subjects": 120, "sites": 4, "reps": 1000, "seed": 20261221,
           "factors": [{"item": "STR.SEX", "levels": ["M", "F"], "percents": [50, 50]},
                       {"item": "SYS.SITE", "levels": null, "percents": null},
                       {"item": "STR.ECOG", "levels": ["0", "1-2"], "percents": [62.5, 37.5]}]}'::jsonb || p_extra
$$;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.stat2', '{9,10}');
INSERT INTO k VALUES ('sim1', rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a()));
SELECT pg_temp.ok((SELECT status = 'queued' AND rand_id = 'R1' AND requested_by = pg_temp.uid('r.stat2') AND finished_at IS NULL
                          AND design_digest = rand_design_digest((SELECT spec_json -> 'randomization' FROM study_versions WHERE id = (SELECT mz FROM sim_v)))
                     FROM rand_simulations WHERE id = pg_temp.k('sim1')),
                  '⑰ rand.unblinded_view を持つ人はシミュレーションを依頼できる（設計の digest を残す）');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM audit_events WHERE study_id = 9 AND action = 'rand.simulation_request' AND target_id = pg_temp.k('sim1')
                             AND new_value -> 'assumptions' ->> 'seed' = '20261221'),
                  '⑰ 依頼は監査証跡に残る（想定とともに）');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT lst FROM sim_v), pg_temp.sim_a())$$, '23514', '⑰ 割付表方式は対象外', '%対象外%');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'RX', (SELECT mz FROM sim_v), pg_temp.sim_a())$$, '55000', '⑰ 版の spec にない割付は依頼できない',
                     'RANDOMIZATION_NOT_FOUND%');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT max(id) FROM study_versions WHERE study_id = 10), pg_temp.sim_a())$$, '23514',
                     '⑰ ほかの試験の版は使えない');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a('{"reps": 99}'))$$, '23514', '⑰ 回数は 100 から');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a('{"subjects": 2000, "reps": 5001}'))$$, '23514',
                     '⑰ 症例数 × 回数は 1000 万まで');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a('{"seed": "7"}'))$$, '23514', '⑰ シード値は数');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a('{"note": 1}'))$$, '23514', '⑰ 想定に知らない項目は入れない');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a('{"factors": []}'))$$, '23514',
                     '⑰ 想定の因子は設計の因子と同じ数');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a(
                       '{"factors": [{"item": "STR.SEX", "levels": ["M", "F"], "percents": [50, 40]}, {"item": "SYS.SITE", "levels": null, "percents": null},
                                     {"item": "STR.ECOG", "levels": ["0", "1-2"], "percents": [50, 50]}]}'))$$, '23514', '⑰ 割合の合計は 100', '%合計%');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a(
                       '{"factors": [{"item": "STR.SEX", "levels": ["M", "F"], "percents": [50, 50]}, {"item": "SYS.SITE", "levels": null, "percents": null},
                                     {"item": "STR.ECOG", "levels": ["0", "1", "2"], "percents": [50, 25, 25]}]}'))$$, '23514',
                     '⑰ 設計に水準があれば同じ水準', '%設計の水準%');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a(
                       '{"factors": [{"item": "STR.SEX", "levels": ["M", "F"], "percents": [50, 50]}, {"item": "SYS.SITE", "levels": ["01"], "percents": [100]},
                                     {"item": "STR.ECOG", "levels": ["0", "1-2"], "percents": [50, 50]}]}'))$$, '23514',
                     '⑰ 施設ごとの施設の因子は割合を持たない');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a(
                       '{"factors": [{"item": "STR.SEX", "levels": ["M", "F"], "percents": [33.33, 66.67]}, {"item": "SYS.SITE", "levels": null, "percents": null},
                                     {"item": "STR.ECOG", "levels": ["0", "1-2"], "percents": [50, 50]}]}'))$$, '23514', '⑰ 割合は小数第 1 位まで');
SELECT pg_temp.fails($$SELECT rand_simulation_finish(9, pg_temp.k('sim1'), 'match', 'x', repeat('a', 64), NULL)$$, '42501', '⑰ 結果は画面からは書けない');
SELECT pg_temp.ctx('r.dm', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a())$$, '42501',
                     '⑰ rand.unblinded_view のない人は依頼できない');
SELECT pg_temp.ctx('r.stat2', '{9,10}', 'mcp');
SELECT pg_temp.fails($$SELECT rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a())$$, '42501', '⑰ MCP からは依頼できない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', '{9,10}', 'system');
SELECT rand_simulation_finish(9, pg_temp.k('sim1'), 'match', 'rand_simulation/9/abc', repeat('a', 64), NULL);
SELECT pg_temp.ok((SELECT status = 'done' AND rule_check = 'match' AND finished_at IS NOT NULL AND report_sha256 = repeat('a', 64)
                     FROM rand_simulations WHERE id = pg_temp.k('sim1'))
                  AND EXISTS (SELECT 1 FROM audit_events WHERE study_id = 9 AND action = 'rand.simulation_finish' AND target_id = pg_temp.k('sim1')
                                 AND new_value ->> 'rule_check' = 'match'),
                  '⑰ worker（経路 system）は結果を書け、監査証跡に残る');
SELECT pg_temp.fails($$SELECT rand_simulation_finish(9, pg_temp.k('sim1'), NULL, NULL, NULL, '二度目')$$, '55000', '⑰ 終わったシミュレーションの結果は書き直せない');
SELECT pg_temp.fails($$SELECT rand_simulation_finish(9, 999999, 'match', 'x', repeat('a', 64), NULL)$$, 'P0002', '⑰ ないシミュレーションの結果は書けない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.stat2', '{9,10}');
INSERT INTO k VALUES ('sim2', rand_simulation_request(9, 'R1', (SELECT mz FROM sim_v), pg_temp.sim_a('{"reps": 100}')));
SELECT pg_temp.ctx('system', '{9,10}', 'system');
SELECT pg_temp.fails($$SELECT rand_simulation_finish(9, pg_temp.k('sim2'), 'maybe', 'x', repeat('a', 64), NULL)$$, '23514', '⑰ 突き合わせの結果は match・mismatch・error');
SELECT rand_simulation_finish(9, pg_temp.k('sim2'), NULL, NULL, NULL, 'NG  [R] 架空の失敗');
SELECT pg_temp.ok((SELECT status = 'failed' AND error LIKE '%架空の失敗%' AND rule_check IS NULL FROM rand_simulations WHERE id = pg_temp.k('sim2')),
                  '⑰ 失敗も記録できる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.stat2', '{10}');
SELECT pg_temp.ok((SELECT count(*) FROM rand_simulations) = 0, '⑰ シミュレーションも試験ごと（RLS）');
SELECT pg_temp.fails($$DELETE FROM rand_simulations$$, '42501', '⑰ アプリは消せない');
COMMIT;
RESET ROLE;
BEGIN;
SELECT pg_temp.fails($$DELETE FROM rand_simulations WHERE id = (SELECT max(id) FROM rand_simulations)$$, '42501', '⑰ 所有者でも消せない（削除の処理のほかは）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ 割付をした Visit は、フォームがなくても閉じて戻せない（割付の記録が指す。外部キー。DS-05 7.1）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
INSERT INTO k VALUES ('o2', pg_temp.prep(10, '01', 'F', '60', '1', true, false));
INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (10, pg_temp.k('o2'), 'RAND');
SELECT pg_temp.ok(pg_temp.alloc(10, pg_temp.k('o2')) = 'R0002', '⑬ フォームのない割付の Visit でも割り付けられる');
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.fails($$SELECT event_instance_close(10, (SELECT id FROM event_instances WHERE study_id = 10 AND subject_id = pg_temp.k('o2')
                                                            AND event_oid = 'RAND'))$$,
                     '55000', '⑬ 割付をした Visit は閉じて戻せない', 'EVENT_CLOSE%割付%');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM event_instances WHERE study_id = 10 AND subject_id = pg_temp.k('o2') AND event_oid = 'RAND')
                  AND NOT EXISTS (SELECT 1 FROM audit_events WHERE study_id = 10 AND action = 'event_instance.close'),
                  '⑬ 断ったときは Visit も監査証跡も残らない（変わらない）');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑭ 割付のある試験では、割付の前に入力完了にした治療終了のフォームは割付の後に反映する（DS-05 4.2、決定 11）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.uat_spec(10, jsonb_set(jsonb_set(jsonb_set(
         pg_temp.spec('EX-010', pg_temp.rz('{"method": "permuted_block", "block_sizes": [2]}')),
         '{study,subjects,treatment_end}', '"EOT.EOTDAT"'),
         '{events}', (pg_temp.spec('EX-010', NULL) -> 'events') || '[{"oid": "EOT", "type": "scheduled", "forms": ["EOT"]}]'),
         '{forms}', (pg_temp.spec('EX-010', NULL) -> 'forms') || '[{"oid": "EOT", "item_groups": [{"oid": "EOT", "items": [{"oid": "EOTDAT"}]}]}]'));
INSERT INTO k VALUES ('t1', pg_temp.prep(10, '01', 'M', '50', '0', true, false));
INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (10, pg_temp.k('t1'), 'RAND');
WITH e AS (INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (10, pg_temp.k('t1'), 'EOT') RETURNING id),
     f AS (INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
           SELECT 10, e.id, 'EOT', edc_study_version_id(10) FROM e RETURNING id)
INSERT INTO k SELECT 't1_eot', id FROM f;
INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (10, pg_temp.k('t1_eot'), 'EOT', 1);
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, value_date_lo, value_date_hi)
VALUES (10, pg_temp.k('t1_eot'), 'EOT', 1, 'EOTDAT', pg_temp.today()::text, pg_temp.today(), pg_temp.today());
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 10 AND id = pg_temp.k('t1_eot');
SELECT pg_temp.ok((SELECT status = 'enrolled' AND treatment_ended_on IS NULL FROM subjects WHERE study_id = 10 AND id = pg_temp.k('t1')),
                  '⑭ 割付の前の症例は、治療終了のフォームを入力完了にしても治療終了にしない');
SELECT pg_temp.ok(pg_temp.alloc(10, pg_temp.k('t1')) IS NOT NULL, '⑭ 治療終了のフォームが入力完了でも割り付けられる');
SELECT pg_temp.ok((SELECT status = 'treatment_ended' AND treatment_ended_on = pg_temp.today() AND randomized_on = pg_temp.today()
                         FROM subjects WHERE study_id = 10 AND id = pg_temp.k('t1'))
                  AND EXISTS (SELECT 1 FROM audit_events WHERE study_id = 10 AND action = 'subject.status_sync'
                                AND subject_id = pg_temp.k('t1') AND old_value ->> 'status' = 'randomized'
                                AND new_value ->> 'status' = 'treatment_ended'),
                  '⑭ 割り付けると、入力完了の治療終了のフォームを反映して治療終了（観察中）になる');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑮ 群ごとの割付（DS-09 決定 22）: 群の項目（DM.COHORT）の値で割付を選ぶ。群 A は割付なし（決まった群 XA）、群 B は割付 RB、
--    群 C は割付 RC。割付番号・割付順は試験で通し、数えるのは同じ割付の割付だけ。群の項目が入力完了でなければ割り付けない
-- ---------------------------------------------------------------------
-- 群の項目のフォーム（SCR の DM）を作る。p_complete が偽なら一時保存のまま
CREATE FUNCTION pg_temp.cohort(p_study bigint, p_subject bigint, p_value text, p_complete boolean DEFAULT true) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  f bigint;
BEGIN
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  SELECT p_study, ei.id, 'DM', edc_study_version_id(p_study) FROM event_instances ei
   WHERE ei.study_id = p_study AND ei.subject_id = p_subject AND ei.event_oid = 'SCR'
  RETURNING id INTO f;
  INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (p_study, f, 'DM', 1);
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES (p_study, f, 'DM', 1, 'COHORT', p_value);
  IF p_complete THEN
    UPDATE form_instances SET entry_status = 'complete' WHERE study_id = p_study AND id = f;
  END IF;
  RETURN f;
END $$;
-- 群ごとの割付の試験 10 の定義（治療終了のフォーム EOT・群の項目のフォーム DM を足す）
CREATE FUNCTION pg_temp.cohort_spec() RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_set(jsonb_set(jsonb_set(pg_temp.spec('EX-010', NULL),
           '{study,subjects,treatment_end}', '"EOT.EOTDAT"'),
           '{events}', '[{"oid": "SCR", "type": "scheduled", "forms": ["IE", "DM"]}, {"oid": "RAND", "type": "scheduled", "forms": ["STR"]},
                         {"oid": "EOT", "type": "scheduled", "forms": ["EOT"]}]'),
           '{forms}', (pg_temp.spec('EX-010', NULL) -> 'forms')
                      || '[{"oid": "DM", "item_groups": [{"oid": "DM", "items": [{"oid": "COHORT"}]}]},
                           {"oid": "EOT", "item_groups": [{"oid": "EOT", "items": [{"oid": "EOTDAT"}]}]}]')
         || jsonb_build_object('randomizations', jsonb_build_object(
              'cohort_item', 'DM.COHORT',
              'fixed_arms', '[{"cohort": "A", "code": "XA", "name": {"ja": "架空XA"}}]'::jsonb,
              'list', jsonb_build_array(
                pg_temp.rz('{"id": "RB", "stage": 1, "cohorts": ["B"], "method": "permuted_block", "block_sizes": [2]}')
                  || pg_temp.arms('BA:1,BP:1'),
                pg_temp.rz('{"id": "RC", "cohorts": ["C"], "method": "permuted_block", "block_sizes": [3]}')
                  || pg_temp.arms('CA:2,CP:1'))))
$$;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.uat_spec(10, pg_temp.cohort_spec());
SELECT pg_temp.ok((SELECT array_agg(rand_id || ':' || stage || ':' || array_to_string(cohorts, '/') ORDER BY n) FROM edc_rand_designs(edc_study_spec(10)))
                  = ARRAY['RB:1:B', 'RC:1:C']
                  AND (SELECT array_agg(rand_id) FROM edc_rand_designs(edc_study_spec(9))) = ARRAY['R1'],
                  '⑮ 割付の一覧: 群ごとの割付は list の順、randomization だけの試験は R1 の 1 つ');
SELECT pg_temp.ok(rand_design_digest(edc_study_spec(10) #> '{randomizations,list,0}')
                  = rand_design_digest((edc_study_spec(10) #> '{randomizations,list,0}') - 'id' - 'stage' - 'cohorts')
                  AND rand_design_digest(edc_study_spec(9) -> 'randomization') = pg_temp.cur_digest(),
                  '⑮ 設計の digest は id・stage・cohorts を除いた設計で、randomization だけの試験は前と同じ値');
INSERT INTO k VALUES ('c0', pg_temp.prep(10, '01', 'M', '50', '0'));
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(10, pg_temp.k('c0'))$$, '55000', '⑮ 群の項目のフォームがなければ割り付けない',
                     'COHORT_INCOMPLETE%DM.COHORT%');
SELECT pg_temp.cohort(10, pg_temp.k('c0'), 'B', false);
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(10, pg_temp.k('c0'))$$, '55000', '⑮ 群の項目が一時保存のままなら割り付けない',
                     'COHORT_INCOMPLETE%');
INSERT INTO k VALUES ('ca', pg_temp.prep(10, '01', 'F', '60', '1'));
SELECT pg_temp.cohort(10, pg_temp.k('ca'), 'A');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(10, pg_temp.k('ca'))$$, '55000', '⑮ 割付のない群の症例は割り付けない',
                     'COHORT_NOT_RANDOMIZED%A%');
SELECT pg_temp.ok((SELECT kind = 'unrandomized' AND cohort = 'A' AND rand_id IS NULL FROM edc_subject_rand_target(10, pg_temp.k('ca')))
                  AND (SELECT kind = 'pending' FROM edc_subject_rand_target(10, pg_temp.k('c0')))
                  AND (SELECT kind = 'design' AND rand_id = 'R1' AND cohort IS NULL FROM edc_subject_rand_target(9, pg_temp.k('s1'))),
                  '⑮ 症例に当たる割付: 割付なしの群は unrandomized、群が決まらなければ pending、randomization だけの試験は R1');
INSERT INTO k VALUES ('cb1', pg_temp.prep(10, '01', 'M', '55', '0'));
INSERT INTO k VALUES ('cb2', pg_temp.prep(10, '01', 'F', '65', '1'));
INSERT INTO k VALUES ('cc1', pg_temp.prep(10, '01', 'M', '45', '2'));
INSERT INTO k VALUES ('cc2', pg_temp.prep(10, '01', 'F', '35', '0'));
INSERT INTO k VALUES ('cc3', pg_temp.prep(10, '01', 'M', '75', '1'));
SELECT pg_temp.cohort(10, pg_temp.k(x), v) FROM (VALUES ('cb1', 'B'), ('cb2', 'B'), ('cc1', 'C'), ('cc2', 'C'), ('cc3', 'C')) t(x, v);
SELECT pg_temp.alloc(10, pg_temp.k(x)) FROM unnest(ARRAY['cb1', 'cc1', 'cb2', 'cc2', 'cc3']) x;
SELECT pg_temp.ok((SELECT array_agg(a.rand_id || ':' || (a.cohort ->> 'value') ORDER BY a.seq) FROM allocations a
                    WHERE a.study_id = 10 AND a.subject_id IN (pg_temp.k('cb1'), pg_temp.k('cb2'), pg_temp.k('cc1'), pg_temp.k('cc2'), pg_temp.k('cc3')))
                  = ARRAY['RB:B', 'RC:C', 'RB:B', 'RC:C', 'RC:C']
                  AND (SELECT bool_and(a.cohort ->> 'item' = 'DM.COHORT' AND (a.cohort ->> 'id')::bigint IS NOT NULL) FROM allocations a
                        WHERE a.study_id = 10 AND a.cohort IS NOT NULL),
                  '⑮ 群の値でその群の割付を選び、割付の id と群の項目の値（記録の ID）を残す');
SELECT pg_temp.ok((SELECT array_agg(allocation_no ORDER BY seq) FROM allocations WHERE study_id = 10)
                  = ARRAY(SELECT 'R' || lpad(g::text, 4, '0') FROM generate_series(1, (SELECT count(*)::integer FROM allocations WHERE study_id = 10)) g),
                  '⑮ 割付番号・割付順は割付をまたいで試験で通す');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM audit_events WHERE study_id = 10 AND action = 'subject.randomize' AND subject_id = pg_temp.k('cb1')
                            AND new_value ->> 'rand_id' = 'RB' AND new_value ->> 'cohort' = 'B'),
                  '⑮ 割付の監査証跡に割付の id と群がある（割付の群はない）');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT array_agg(pg_temp.arm_of(10, pg_temp.k(x)) ORDER BY x) FROM unnest(ARRAY['cb1', 'cb2']) x) @> ARRAY['BA', 'BP']
                  AND (SELECT count(*) FILTER (WHERE pg_temp.arm_of(10, pg_temp.k(x)) = 'CA') = 2
                              AND count(*) FILTER (WHERE pg_temp.arm_of(10, pg_temp.k(x)) = 'CP') = 1
                         FROM unnest(ARRAY['cc1', 'cc2', 'cc3']) x),
                  '⑮ 割付ごとに別のブロック: 群 B の 2 例は BA・BP、群 C の 3 例は CA 2・CP 1（その割付の群と比だけ）');
SELECT pg_temp.ok((SELECT bool_and(x.counts ?& ARRAY['CA', 'CP'] AND NOT x.counts ? 'BA') FROM allocations a
                     JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                    WHERE a.study_id = 10 AND a.rand_id = 'RC'),
                  '⑮ 割付前の割付数は同じ割付の群だけを数える');

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
-- 割付のない群の症例は割付を待たずに治療終了になる。群の項目を後から入力完了にしても決め直す
INSERT INTO k VALUES ('ct', pg_temp.prep(10, '01', 'M', '50', '0', true, false));
WITH e AS (INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (10, pg_temp.k('ct'), 'EOT') RETURNING id),
     f AS (INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
           SELECT 10, e.id, 'EOT', edc_study_version_id(10) FROM e RETURNING id)
INSERT INTO k SELECT 'ct_eot', id FROM f;
INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (10, pg_temp.k('ct_eot'), 'EOT', 1);
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, value_date_lo, value_date_hi)
VALUES (10, pg_temp.k('ct_eot'), 'EOT', 1, 'EOTDAT', pg_temp.today()::text, pg_temp.today(), pg_temp.today());
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 10 AND id = pg_temp.k('ct_eot');
SELECT pg_temp.ok((SELECT status = 'enrolled' AND treatment_ended_on IS NULL FROM subjects WHERE study_id = 10 AND id = pg_temp.k('ct')),
                  '⑮ 群が決まらない症例は、治療終了のフォームを入力完了にしても治療終了にしない');
INSERT INTO k VALUES ('ct_dm', pg_temp.cohort(10, pg_temp.k('ct'), 'A'));
SELECT pg_temp.ok((SELECT status = 'treatment_ended' AND treatment_ended_on = pg_temp.today() AND randomized_on IS NULL
                     FROM subjects WHERE study_id = 10 AND id = pg_temp.k('ct')),
                  '⑮ 割付のない群（A）に決まると、割付を待たずに治療終了になる（組み入れ → 治療終了）');
SELECT set_config('app.reason', '架空の訂正（群の転記の誤り）', true);
UPDATE item_data SET value = 'B' WHERE study_id = 10 AND form_instance_id = pg_temp.k('ct_dm') AND item_oid = 'COHORT';
SELECT pg_temp.ok((SELECT status = 'enrolled' AND treatment_ended_on IS NULL FROM subjects WHERE study_id = 10 AND id = pg_temp.k('ct')),
                  '⑮ 群を割付のある群（B）に直すと、割付の前の症例に戻る');
-- 割り付けた後に群を直しても割付はそのまま、不一致の一覧に出す（決定 1 と同じ）
INSERT INTO k SELECT 'cb1_dm', (cohort ->> 'id')::bigint FROM allocations WHERE study_id = 10 AND subject_id = pg_temp.k('cb1');
UPDATE item_data SET value = 'C' WHERE study_id = 10 AND id = pg_temp.k('cb1_dm');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(subject_id = pg_temp.k('cb1') AND item = 'DM.COHORT' AND rand_value = 'B' AND rand_level = 'RB'
                                                    AND current_value = 'C' AND current_level = 'RC' AND current_version = 2
                                                    AND level_changed AND rand_id = 'RB')
                     FROM rand_factor_mismatches(10)),
                  '⑮ 割付の後に群を直すと、割付時の群と割付・今の群とその割付を不一致の一覧に出す');
SELECT pg_temp.ok((SELECT rand_id = 'RB' AND cohort ->> 'value' = 'B' FROM allocations WHERE study_id = 10 AND subject_id = pg_temp.k('cb1')),
                  '⑮ 割付の記録（割付と群）は変わらない');
COMMIT;
RESET ROLE;

-- 同じ設計の 2 つの割付（RC と、群 D の RD）でも、ブロックと割付数は割付ごとに数える（spec では lint が群のコードの重なりを断るため
-- 起きないが、DB も割付で分ける）。RC は 4 例目でブロック 2 に進めておく。再計算の記録に残さないよう、取り消すトランザクションで確かめる
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10}');
SELECT pg_temp.uat_spec(10, jsonb_set(pg_temp.cohort_spec(), '{randomizations,list}',
                                      (pg_temp.cohort_spec() #> '{randomizations,list}')
                                      || jsonb_build_array((pg_temp.cohort_spec() #> '{randomizations,list,1}') || '{"id": "RD", "cohorts": ["D"]}')));
INSERT INTO k VALUES ('cc4', pg_temp.prep(10, '01', 'M', '44', '0'));
INSERT INTO k VALUES ('cd1', pg_temp.prep(10, '01', 'M', '50', '0'));
INSERT INTO k VALUES ('cd2', pg_temp.prep(10, '01', 'F', '52', '1'));
SELECT pg_temp.cohort(10, pg_temp.k('cc4'), 'C');
SELECT pg_temp.cohort(10, pg_temp.k(x), 'D') FROM unnest(ARRAY['cd1', 'cd2']) x;
SELECT pg_temp.alloc(10, pg_temp.k(x)) FROM unnest(ARRAY['cc4', 'cd1', 'cd2']) x;
RESET ROLE;
SELECT pg_temp.ok((SELECT array_agg(x.block_no || ':' || x.block_pos || ':' || ((x.counts ->> 'CA')::int + (x.counts ->> 'CP')::int) ORDER BY a.seq)
                     FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                    WHERE a.study_id = 10 AND a.rand_id = 'RD') = ARRAY['1:1:0', '1:2:1']
                  AND (SELECT x.block_no = 2 FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                        WHERE a.study_id = 10 AND a.subject_id = pg_temp.k('cc4'))
                  AND (SELECT count(DISTINCT design_digest) = 1 FROM allocations WHERE study_id = 10 AND rand_id IN ('RC', 'RD')),
                  '⑮ 同じ設計の 2 つの割付でも、ブロック・ブロックの位置・割付数は割付ごと（RD は RC と別のブロック 1 から）');
ROLLBACK;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑯ 同じ症例の再割付（DS-09 決定 23）: 試験 19（二重盲検）。群の項目のない randomizations。1 段目 R1（A・B）、
--    2 段目 R2（1 段目が A かつ奏効 CR・PR: M・O）と R2S（奏効 SD・PD: 1 段目の群で層別した S・T）、3 段目 R3（2 段目が M・O: P・Q）。
--    対象の条件の項目は群より先に見る（入力待ちかどうかで群が分からない）。前の段の群の因子は割付の記録・監査証跡で伏せる
-- ---------------------------------------------------------------------
CREATE FUNCTION pg_temp.rerand_spec() RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_set(jsonb_set(jsonb_set(pg_temp.spec('EX-019', NULL),
           '{study,subjects,treatment_end}', '"EOT.EOTDAT"'),
           '{events}', '[{"oid": "SCR", "type": "scheduled", "forms": ["IE"]}, {"oid": "RAND", "type": "scheduled", "forms": ["STR"]},
                         {"oid": "RAND2", "type": "scheduled", "forms": ["RESP"]}, {"oid": "EOT", "type": "scheduled", "forms": ["EOT"]}]'),
           '{forms}', (pg_temp.spec('EX-019', NULL) -> 'forms')
                      || '[{"oid": "RESP", "item_groups": [{"oid": "RESP", "items": [{"oid": "BOR"}]}]},
                           {"oid": "EOT", "item_groups": [{"oid": "EOT", "items": [{"oid": "EOTDAT"}]}]}]')
         || jsonb_build_object('randomizations', jsonb_build_object('list', jsonb_build_array(
              pg_temp.rz('{"id": "R1", "method": "permuted_block", "block_sizes": [2]}'),
              pg_temp.rz('{"id": "R2", "stage": 2, "trigger_event": "RAND2", "method": "permuted_block", "block_sizes": [2],
                           "target": {"arms": ["A"], "condition": "RESP.BOR in [''CR'', ''PR'']"}}') || pg_temp.arms('M:1,O:1'),
              pg_temp.rz('{"id": "R2S", "stage": 2, "trigger_event": "RAND2", "method": "stratified_block", "block_sizes": [2],
                           "target": {"condition": "RESP.BOR in [''SD'', ''PD'']"}, "factors": [{"item": "SYS.ARMCD"}]}')
                || pg_temp.arms('S:1,T:1'),
              pg_temp.rz('{"id": "R3", "stage": 3, "trigger_event": "RAND2", "method": "permuted_block", "block_sizes": [2],
                           "target": {"arms": ["M", "O"]}}') || pg_temp.arms('P:1,Q:1'))))
$$;
-- 奏効の評価（RAND2 の RESP）を作る。p_complete が偽なら一時保存のまま
CREATE FUNCTION pg_temp.resp(p_subject bigint, p_value text, p_complete boolean DEFAULT true) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
  f bigint;
BEGIN
  INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (19, p_subject, 'RAND2') RETURNING id INTO e;
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  VALUES (19, e, 'RESP', edc_study_version_id(19)) RETURNING id INTO f;
  INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (19, f, 'RESP', 1);
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES (19, f, 'RESP', 1, 'BOR', p_value);
  IF p_complete THEN
    UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 19 AND id = f;
  END IF;
  RETURN f;
END $$;
CREATE FUNCTION pg_temp.alloc_rr(p_subject bigint) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  v text;
BEGIN
  PERFORM pg_temp.ctx('r.crc1', '{9,10,19}');
  PERFORM pg_temp.roundtrip(19, p_subject, 'r.crc1');
  SELECT out_allocation_no INTO v FROM rand_allocate(19, p_subject);
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.next_rr(p_name text) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT n.stage || ':' || n.kind || ':' || coalesce(n.rand_id, '-') FROM edc_subject_rand_next(19, pg_temp.k(p_name)) n
$$;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{9,10,19}', 'system');
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status)
VALUES (19, 'EX-019', '架空試験 19', 'non_gcp', 'double', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(19) >= 1, '⑯ 準備 試験 19 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES
  (19, 'R_CRC',  '架空 CRC',         '{data.entry,rand.allocate}',            true),
  (19, 'R_INV',  '架空 責任医師',    '{data.entry,rand.emergency_unblind}',   true),
  (19, 'R_STAT', '架空 非盲検統計',  '{rand.unblinded_view,rand.list_upload}', false);
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10,19}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (19, '01', '架空割付病院A');
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (19, 'R_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('r.pi'), 19, ss.site_id, r.id, 1 FROM study_sites ss JOIN roles r ON r.study_id = 19 AND r.code = 'R_PI' WHERE ss.study_id = 19;
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 19;
SELECT pg_temp.uat_spec(19, pg_temp.rerand_spec());
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', '{9,10,19}', 'system');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), 19, CASE WHEN v.c THEN pg_temp.site('架空割付病院A', 19) END, (SELECT r.id FROM roles r WHERE r.study_id = 19 AND r.code = v.r), 1
  FROM (VALUES ('r.crc1', true, 'R_CRC'), ('r.inv', true, 'R_INV'), ('r.stat', false, 'R_STAT')) v(u, c, r);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT pg_temp.ok((SELECT array_agg(rand_id || ':' || stage ORDER BY n) FROM edc_rand_designs(edc_study_spec(19))) = ARRAY['R1:1', 'R2:2', 'R2S:2', 'R3:3']
                  AND (SELECT bool_and(cohorts IS NULL) AND bool_and((stage = 1) = (target IS NULL)) FROM edc_rand_designs(edc_study_spec(19))),
                  '⑯ 割付の一覧: 群の項目のない randomizations は群なし、2 段目からは対象（target）');
SELECT pg_temp.ok(rand_design_digest(edc_study_spec(19) #> '{randomizations,list,1}')
                  = rand_design_digest((edc_study_spec(19) #> '{randomizations,list,1}') - 'target'),
                  '⑯ 設計の digest は対象（target）も除いた設計');
INSERT INTO k SELECT 'rr' || g, pg_temp.prep(19, '01', 'M', '50', '0') FROM generate_series(1, 6) g;
SELECT pg_temp.ok(pg_temp.next_rr('rr1') = '1:design:R1', '⑯ 群の項目がなければ、1 段目はすべての症例が R1');
SELECT pg_temp.alloc_rr(pg_temp.k('rr' || g)) FROM generate_series(1, 6) g;
COMMIT;
RESET ROLE;
-- 1 段目の群（スーパーユーザーで）: A の 3 例を a1〜a3、B の 3 例を b1〜b3 にする
INSERT INTO k SELECT lower(x.arm) || row_number() OVER (PARTITION BY x.arm ORDER BY a.seq), a.subject_id
  FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id WHERE a.study_id = 19;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT pg_temp.ok((SELECT bool_and(n.stage = 2 AND n.kind = 'pending' AND n.pending_item = 'RESP.BOR' AND n.rand_id IS NULL)
                     FROM unnest(ARRAY['a1', 'b1']) x CROSS JOIN LATERAL edc_subject_rand_next(19, pg_temp.k(x)) n),
                  '⑯ 対象の条件の項目が入力完了でなければ、1 段目の群によらず 2 段目は入力待ち（pending）');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(19, pg_temp.k('a1'))$$, '55000', '⑯ 対象の条件の項目が入力完了でなければ 2 段目に割り付けない',
                     'TARGET_INCOMPLETE%RESP.BOR%');
-- 2 段目のどの割付も群 A に絞っても、群 B の症例は入力待ち（対象でないとすぐに出すと、入力の前に群が分かる）。取り消すセーブポイントで
SAVEPOINT arms_only;
SELECT pg_temp.uat_spec(19, jsonb_set(pg_temp.rerand_spec(), '{randomizations,list,2,target,arms}', '["A"]'));
SELECT pg_temp.ok(pg_temp.next_rr('b1') = '2:pending:-', '⑯ どの割付も前の段の群で絞っても、条件の項目の入力待ちを群より先に見る（群 B も pending）');
ROLLBACK TO SAVEPOINT arms_only;
SELECT pg_temp.resp(pg_temp.k('a1'), 'CR');
SELECT pg_temp.resp(pg_temp.k('b1'), 'CR');
SELECT pg_temp.resp(pg_temp.k('a2'), 'SD');
SELECT pg_temp.resp(pg_temp.k('b2'), 'PD');
INSERT INTO k VALUES ('a3_resp', pg_temp.resp(pg_temp.k('a3'), 'PR', false));
SELECT pg_temp.ok(ARRAY(SELECT pg_temp.next_rr(x) FROM unnest(ARRAY['a1', 'a2', 'a3', 'b1', 'b2']) x)
                  = ARRAY['2:design:R2', '2:design:R2S', '2:pending:-', '2:not_target:-', '2:design:R2S'],
                  '⑯ 2 段目は直前の段の群と条件の項目の値で選ぶ（A・CR は R2、SD・PD は群によらず R2S、B・CR は対象でない）');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(19, pg_temp.k('b1'))$$, '55000', '⑯ 対象でない症例は 2 段目に割り付けない',
                     'NOT_RAND_TARGET%2 段目%');
SELECT pg_temp.alloc_rr(pg_temp.k(x)) FROM unnest(ARRAY['a1', 'a2', 'b2']) x;
SELECT pg_temp.ok((SELECT array_agg(a.rand_id || ':' || a.stage || ':' || (a.prev_allocation_id = p.id) || ':' || coalesce(a.target ->> 'value', '-')
                                    ORDER BY a.seq)
                     FROM allocations a JOIN allocations p ON p.study_id = a.study_id AND p.subject_id = a.subject_id AND p.stage = 1
                    WHERE a.study_id = 19 AND a.stage = 2)
                  = ARRAY['R2:2:true:CR', 'R2S:2:true:SD', 'R2S:2:true:PD']
                  AND (SELECT bool_and(a.target ->> 'item' = 'RESP.BOR' AND (a.target ->> 'id')::bigint IS NOT NULL AND a.cohort IS NULL)
                         FROM allocations a WHERE a.study_id = 19 AND a.stage = 2),
                  '⑯ 2 段目の割付の記録: 段・直前の段の割付・対象の条件の項目の値（記録の ID）');
SELECT pg_temp.ok((SELECT bool_and(levels = ARRAY['*'] AND stratum = 'SYS.ARMCD=*' AND factors = '[{"item": "SYS.ARMCD", "level": "*"}]')
                     FROM allocations WHERE study_id = 19 AND rand_id = 'R2S'),
                  '⑯ 盲検の試験では、前の段の群の因子の水準・値を割付の記録で伏せる（盲検の人が読む）');
SELECT pg_temp.ok((SELECT bool_and(rand_dates = jsonb_build_object('2', pg_temp.today()) AND status = 'randomized' AND randomized_on = pg_temp.today())
                     FROM subjects WHERE study_id = 19 AND id IN (pg_temp.k('a1'), pg_temp.k('a2'), pg_temp.k('b2'))),
                  '⑯ 2 段目の割付日（SYS.RANDDT2）を残し、1 段目の割付日と状態は変えない');
SELECT pg_temp.ok((SELECT count(*) = 3 AND bool_and(new_value ->> 'stage' = '2' AND new_value ? 'rand_date' AND NOT new_value ? 'randomized_on'
                                                    AND new_value::text !~ '"value": "[AB]"')
                     FROM audit_events WHERE study_id = 19 AND action = 'subject.randomize' AND new_value ? 'stage')
                  AND EXISTS (SELECT 1 FROM audit_events WHERE study_id = 19 AND action = 'subject.randomize' AND subject_id = pg_temp.k('a1')
                                 AND new_value -> 'target' = '{"item": "RESP.BOR", "value": "CR"}'),
                  '⑯ 2 段目の割付の監査証跡に段・割付日・対象の条件の値（前の段の群の値はない）');
SELECT pg_temp.ok(ARRAY(SELECT pg_temp.next_rr(x) FROM unnest(ARRAY['a1', 'a2'])  x) = ARRAY['3:design:R3', '3:not_target:-'],
                  '⑯ 3 段目は 2 段目の群（M・O）で対象を決める');
SELECT pg_temp.alloc_rr(pg_temp.k('a1'));
SELECT pg_temp.ok((SELECT rand_dates = jsonb_build_object('2', pg_temp.today(), '3', pg_temp.today()) FROM subjects WHERE study_id = 19 AND id = pg_temp.k('a1'))
                  AND pg_temp.next_rr('a1') = '4:none:-',
                  '⑯ 3 段目の割付日（SYS.RANDDT3）も残し、次の段の割付がなければ none');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(19, pg_temp.k('a1'))$$, '55000', '⑯ すべての段を割り付けた症例は割り付けない', 'ALREADY_RANDOMIZED%');
-- 治療終了は 2 段目を待たない。治療終了の後は 2 段目に割り付けない
WITH e AS (INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (19, pg_temp.k('b3'), 'EOT') RETURNING id),
     f AS (INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
           SELECT 19, e.id, 'EOT', edc_study_version_id(19) FROM e RETURNING id)
INSERT INTO k SELECT 'b3_eot', id FROM f;
INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (19, pg_temp.k('b3_eot'), 'EOT', 1);
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, value_date_lo, value_date_hi)
VALUES (19, pg_temp.k('b3_eot'), 'EOT', 1, 'EOTDAT', pg_temp.today()::text, pg_temp.today(), pg_temp.today());
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 19 AND id = pg_temp.k('b3_eot');
SELECT pg_temp.resp(pg_temp.k('b3'), 'SD');
SELECT pg_temp.ok((SELECT status = 'treatment_ended' FROM subjects WHERE study_id = 19 AND id = pg_temp.k('b3')) AND pg_temp.next_rr('b3') = '2:none:-',
                  '⑯ 治療終了は 2 段目の割付を待たず、治療終了の後は 2 段目の対象にしない');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(19, pg_temp.k('b3'))$$, '55000', '⑯ 治療終了の後は 2 段目に割り付けない', 'NOT_ELIGIBLE%2 段目%');
-- 2 段目からの割付日はアプリが書けない。テスト症例は登録で与える（前の段の割付日の後だけ）
SELECT pg_temp.fails($$UPDATE subjects SET rand_dates = '{}' WHERE study_id = 19 AND id = pg_temp.k('a1')$$, '42501',
                     '⑯ アプリは 2 段目からの割付日を書き換えられない');
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on, randomized_on, rand_dates)
VALUES (19, pg_temp.ss(19, '01'), 'TEST-001', true, 'randomized', pg_temp.today() - 10, pg_temp.today() - 9,
        jsonb_build_object('2', pg_temp.today() - 2));
INSERT INTO k SELECT 'rt1', id FROM subjects WHERE study_id = 19 AND subject_no = 'TEST-001';
SELECT pg_temp.ok(pg_temp.next_rr('rt1') = '3:none:-', '⑯ テスト症例は登録で与えた 2 段目の割付日を持ち、割り付けない（次は 3 段目）');
SELECT pg_temp.fails(format($$INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on, randomized_on, rand_dates)
                              VALUES (19, %s, 'TEST-002', true, 'randomized', %L, %L, %L)$$,
                            pg_temp.ss(19, '01'), pg_temp.today() - 10, pg_temp.today() - 9, jsonb_build_object('3', pg_temp.today())),
                     '23514', '⑯ 前の段の割付日のない段の割付日は入れられない', '%前の段の割付があるときだけ%');
SELECT pg_temp.fails(format($$INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on, randomized_on, rand_dates)
                              VALUES (19, %s, 'TEST-002', true, 'randomized', %L, %L, %L)$$,
                            pg_temp.ss(19, '01'), pg_temp.today() - 10, pg_temp.today() - 5, jsonb_build_object('2', pg_temp.today() - 6)),
                     '23514', '⑯ 割付日は前の段の割付日より前にできない', '%前の段の割付日より前%');
INSERT INTO k VALUES ('rr7', pg_temp.prep(19, '01', 'M', '50', '0'));
SELECT pg_temp.ok((SELECT rand_dates = '{}' FROM subjects WHERE study_id = 19 AND id = pg_temp.k('rr7')), '⑯ 登録した症例の 2 段目からの割付日は空');
COMMIT;
RESET ROLE;
-- 割付日の守りはトリガにもある（所有者・定義者の関数が書いても、2 段目からの割付日は変えられない）
SELECT pg_temp.fails($$UPDATE subjects SET rand_dates = rand_dates - '3' WHERE study_id = 19 AND id = pg_temp.k('a1')$$, '55000',
                     '⑯ 所有者でも 2 段目からの割付日は変えられない（トリガ）', '%割付日は変えられません%');
SELECT pg_temp.ok((SELECT bool_and(x.stratum = 'SYS.ARMCD=' || p.arm AND x.levels = ARRAY[p.arm] AND x.block_no = 1 AND x.block_pos = 1)
                     FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                     JOIN (SELECT a1.subject_id, x1.arm FROM allocations a1
                             JOIN unblinded.allocation_arms x1 ON x1.study_id = a1.study_id AND x1.allocation_id = a1.id
                            WHERE a1.study_id = 19 AND a1.stage = 1) p ON p.subject_id = a.subject_id
                    WHERE a.study_id = 19 AND a.rand_id = 'R2S'),
                  '⑯ 群の記録には本当の層・水準（前の段の群）を残し、本当の層で数える（群 A・B の 2 例は別の層のブロック 1 の 1 例目）');

-- 2 つ以上の対象に当たる症例は割り付けない（spec では lint が警告する。取り消すトランザクションで確かめる）
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT pg_temp.uat_spec(19, jsonb_set(pg_temp.rerand_spec(), '{randomizations,list,2,target,condition}', '"RESP.BOR in [''CR'', ''SD'', ''PD'']"'));
UPDATE item_data SET value = 'CR' WHERE study_id = 19 AND form_instance_id = pg_temp.k('a3_resp') AND item_oid = 'BOR';
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 19 AND id = pg_temp.k('a3_resp');
SELECT pg_temp.ok(pg_temp.next_rr('a3') = '2:ambiguous:-', '⑯ 2 段目の 2 つ以上の割付の対象に当たれば ambiguous');
SELECT pg_temp.fails($$SELECT * FROM rand_allocate(19, pg_temp.k('a3'))$$, '55000', '⑯ 2 つ以上の対象に当たる症例は割り付けない',
                     'RAND_TARGET_AMBIGUOUS%');
ROLLBACK;
-- 割り付けた後に対象の条件の項目を直しても割付はそのまま、不一致の一覧に出す（今の値でもその割付の条件に合うかを出す）
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT set_config('app.reason', '架空の訂正（効果の判定の誤り）', true);
UPDATE item_data SET value = 'PR'
 WHERE study_id = 19 AND id = (SELECT (target ->> 'id')::bigint FROM allocations WHERE study_id = 19 AND subject_id = pg_temp.k('a1') AND stage = 2);
UPDATE item_data SET value = 'CR'
 WHERE study_id = 19 AND id = (SELECT (target ->> 'id')::bigint FROM allocations WHERE study_id = 19 AND subject_id = pg_temp.k('a2') AND stage = 2);
COMMIT;
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT pg_temp.ok((SELECT array_agg(item || ':' || rand_value || ':' || rand_level || ':' || current_value || ':' || coalesce(current_level, '-')
                                    || ':' || level_changed || ':' || rand_id ORDER BY allocation_no)
                     FROM rand_factor_mismatches(19))
                  = ARRAY['RESP.BOR:CR:R2:PR:R2:false:R2', 'RESP.BOR:SD:R2S:CR:-:true:R2S'],
                  '⑯ 割付の後に対象の条件の項目を直すと、割付時の値・今の値・今の値でもその割付の条件に合うかを不一致の一覧に出す');
COMMIT;
RESET ROLE;

-- 緊急キーオープンは症例のすべての段の割付を 1 つの記録で開く
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.inv', '{9,10,19}');
SELECT pg_temp.ok((SELECT array_agg(u.out_stage || ':' || u.out_rand_id || ':' || u.out_allocation_no ORDER BY u.out_stage)
                     FROM rand_emergency_unblind(19, pg_temp.k('a1'), '架空の重篤な有害事象のため', now()) u)
                  = (SELECT array_agg(a.stage || ':' || a.rand_id || ':' || a.allocation_no ORDER BY a.stage) FROM allocations a
                      WHERE a.study_id = 19 AND a.subject_id = pg_temp.k('a1'))
                  AND (SELECT count(*) = 3 FROM allocations WHERE study_id = 19 AND subject_id = pg_temp.k('a1')),
                  '⑯ 緊急キーオープンは症例のすべての段の割付（3 段）を段の順に開く');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT cardinality(u.allocation_ids) = 3 AND u.allocation_id = u.allocation_ids[1]
                          AND u.allocation_ids = (SELECT array_agg(a.id ORDER BY a.stage) FROM allocations a WHERE a.study_id = 19 AND a.subject_id = u.subject_id)
                     FROM unblinding_events u WHERE u.study_id = 19)
                  AND EXISTS (SELECT 1 FROM audit_events WHERE study_id = 19 AND action = 'subject.emergency_unblind'
                                 AND jsonb_array_length(new_value -> 'allocation_nos') = 3)
                  AND (SELECT pg_temp.arm_of(19, pg_temp.k('a1'))) IS NOT NULL,
                  '⑯ 緊急キーオープンの記録に開いたすべての段の割付（監査証跡に割付番号）');

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10}');
SELECT pg_temp.fails($$SELECT rand_list_upload(9, 'RX', '[{"stratum": "*", "seq": 1, "arm": "A"}]', repeat('e', 64), '架空の割付表の登録')$$,
                     '55000', '⑮ spec にない割付の割付表は登録できない', 'RANDOMIZATION_NOT_FOUND%RX%');
SELECT pg_temp.fails($$SELECT rand_verification_record(9, 'RX', 'manual', 0, 0, 'match', NULL, NULL)$$, '23514',
                     '⑮ spec にも記録にもない割付の検証の結果は記録できない', '%RX%');
COMMIT;
RESET ROLE;

-- ⑱ 失った割付の入れ直し（DS-09 決定 25）: 割り付けて記録を控え、割付の前に戻してから、控えから入れ直す（すべて取り消す）
--    試験 19 の症例 a3（2 段目。前の段の群で決まる）と rr7（1 段目）
BEGIN;
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT max(seq) AS rr_before FROM allocations WHERE study_id = 19 \gset
SAVEPOINT lost;
SELECT pg_temp.alloc_rr(pg_temp.k('rr7'));
SELECT pg_temp.rr_all(19) AS rr_orig \gset
SELECT line AS rr_line FROM unblinded.rand_restore_rows(19) WHERE seq = :rr_before + 1 \gset
ROLLBACK TO SAVEPOINT lost;
SELECT pg_temp.ok((SELECT max(seq) FROM allocations WHERE study_id = 19) = :rr_before, '⑱ 割付が失われた（前の時刻に戻した）');
SELECT set_config('t.line', :'rr_line', true) IS NOT NULL AS set_line;
SELECT pg_temp.ctx(NULL, '{9,10,19}', 'system');
SELECT pg_temp.rt_role(19);
SELECT pg_temp.fails($$SELECT pg_temp.redo(19, current_setting('t.line')::jsonb, 'r.stat2', 'r.stat2')$$, '23514', '⑱ 同じ人だけでは入れ直せない',
                     'RESTORE_TWO_PERSONS%');
SELECT pg_temp.fails($$SELECT pg_temp.redo(19, current_setting('t.line')::jsonb, 'r.stat2', 'r.crc1')$$, '42501',
                     '⑱ 確かめる人には割付（非盲検）の権限が要る', 'RESTORE_TWO_PERSONS%');
SELECT pg_temp.fails(format('SELECT pg_temp.redo(19, current_setting(%L)::jsonb || %L::jsonb)', 't.line', x.patch), '23514',
                     '⑱ 元の記録と 1 つでも違えば入れない: ' || x.field, x.pat)
  FROM (VALUES ('seq', '{"seq": 999}', 'RESTORE_MISMATCH%項目: seq）'), ('allocation_no', '{"allocation_no": "R9999"}', 'RESTORE_MISMATCH%allocation_no）'),
               ('design_digest', '{"design_digest": "x"}', 'RESTORE_MISMATCH%design_digest）'), ('arm', '{"arm": "ZZ"}', 'RESTORE_MISMATCH%項目: arm）'),
               ('levels', '{"levels": ["zz"]}', 'RESTORE_MISMATCH%levels）'), ('症例', '{"subject_no": "99-999"}', 'RESTORE_SUBJECT_MISSING%'),
               ('利用者', '{"allocated_by": "nobody"}', 'RESTORE_USER_MISSING%'), ('未来の日時', '{"allocated_at": "2999-01-01T00:00:00Z"}', '%未来の日時%'))
       x(field, patch, pat);
SELECT pg_temp.ctx('r.crc1', '{9,10,19}');
SELECT pg_temp.fails($$SELECT pg_temp.redo(19, current_setting('t.line')::jsonb)$$, '42501', '⑱ 入れ直しは管理タスクの経路（system）だけ', '%画面からだけ%');
SELECT pg_temp.ctx(NULL, '{9,10,19}', 'system');
SELECT pg_temp.redo(19, current_setting('t.line')::jsonb);
SELECT pg_temp.ok(pg_temp.rr_all(19) = :'rr_orig'::jsonb, '⑱ 入れ直した割付は、群・乱数値・ブロック・数・日時・割付者まで元と同じ');
SELECT pg_temp.ok((SELECT status = 'randomized' AND randomized_on = pg_temp.today() FROM subjects WHERE study_id = 19 AND id = pg_temp.k('rr7')),
                  '⑱ 症例は割付済みに戻る');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(reason = '架空の復元で失った割付' AND new_value ->> 'performed_by' = 'r.crc1'
                                                    AND new_value ->> 'confirmed_by' = 'r.stat2' AND new_value ->> 'source_sha256' = repeat('a', 64)
                                                    AND new_value ->> 'allocated_by' = 'r.crc1' AND new_value ? 'allocated_at'
                                                    AND NOT new_value ?| ARRAY['arm', 'u', 'v', 'counts', 'list_seq'])
                     FROM audit_events WHERE study_id = 19 AND action = 'subject.randomize_restore'),
                  '⑱ 監査証跡に二人・理由・元の日時と割付者（群・乱数値はない）');
SELECT pg_temp.fails($$SELECT pg_temp.redo(19, current_setting('t.line')::jsonb)$$, '55000', '⑱ 同じ割付は 2 回入れられない', '%');
ROLLBACK;
SELECT pg_temp.ok(NOT has_function_privilege(r, f, 'EXECUTE'), '⑱ アプリのロールは入れ直しの関数を呼べない: ' || r || ' ' || f)
  FROM unnest(ARRAY['edc_app', 'edc_unblinded']) r,
       unnest(ARRAY['rand_restore_allocation(bigint,jsonb,text,text,text,text)', 'edc_rand_allocate(bigint,bigint,jsonb)']) f;
SELECT pg_temp.ok(NOT has_function_privilege('edc_app', 'unblinded.rand_restore_rows(bigint)', 'EXECUTE'),
                  '⑱ 入れ直しの記録（群を含む）は盲検の接続では読めない');

SELECT pg_temp.ok((SELECT count(*) = (SELECT count(*) FROM allocations a WHERE a.study_id IN (9, 10, 19) AND EXISTS (SELECT 1 FROM rt WHERE rt.no = a.allocation_no AND rt.study_id = a.study_id))
                          AND count(DISTINCT method) = 4 AND count(*) FILTER (WHERE stage > 1) >= 4 AND count(*) >= 85 FROM rt),
                  '⑱ このテストの割付のほとんど（4 つの方式・2 段目からも）で、直前に「失う → 入れ直す」を試し、元と同じになった');

SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 9 AND action = 'subject.randomize')
                  = (SELECT count(*) FROM allocations WHERE study_id = 9)
                  AND NOT EXISTS (SELECT 1 FROM audit_events WHERE study_id IN (9, 10, 19)
                                   AND (new_value ? 'arm' OR new_value ? 'counts' OR new_value ? 'imbalance' OR new_value ? 'u')),
                  '② 割付ごとに監査証跡が 1 件あり、どの監査証跡にも群・割付数・乱数値がない');
BEGIN;
SELECT pg_temp.ctx('r.dm', '{9,10,19}');
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(9)) AND (SELECT ok FROM audit_verify_chain(10)) AND (SELECT ok FROM audit_verify_chain(19)),
                  '割付・割付表・緊急キーオープンの監査証跡も連鎖が正しい（試験 9・10・19）');
COMMIT;

\warn '--- 再計算用の記録の出力（verify_replay.py の入力）'
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.stat', '{9,10,19}') \gset ctx_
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

\warn '結果: すべて合格'
