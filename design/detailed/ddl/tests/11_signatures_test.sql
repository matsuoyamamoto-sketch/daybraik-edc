-- =====================================================================
-- 11_signatures_test.sql  電子署名・SDV・フリーズとロックの DDL のテスト（DS-10 10 章 ①〜⑮。⑤ に検証の記録、⑭ にまとめての署名、⑮ に症例の日付、⑯ にキーオープン（DS-09 8.1））
--
-- 実行: 10_randomization_test.sql の後に 10_signatures.sql を当ててから（run_tests.ps1）、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。環境は UAT。
--       試験 11（GCP・症例単位の署名）・試験 12（GCP・フォーム単位の署名 [AE]）・試験 13（非 GCP）をこのテストで作る。
--       緊急キーオープンの署名（⑪）は 10_randomization_test.sql の試験 9 を使う。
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

CREATE FUNCTION pg_temp.ctx(p_login text, p_channel text DEFAULT 'web') RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, true),
         set_config('app.study_ids', '{9,10,11,12,13}', true),
         set_config('app.channel', p_channel, true),
         set_config('app.origin', CASE p_channel WHEN 'mcp' THEN 'ai_assisted' WHEN 'system' THEN 'system' ELSE 'human' END, true),
         set_config('app.request_id', 'req_8' || lpad(coalesce(pg_temp.uid(p_login), 1)::text, 25, '0'), true),
         set_config('app.mcp_plan_id', '', true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true),
         set_config('app.reason', '', true);
$$;

CREATE FUNCTION pg_temp.today() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Tokyo')::date $$;

-- 下書きと UAT 版を作る（10_randomization_test.sql と同じ）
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

-- 試験の定義: V1 に DM（フォームが SDV 対象）・VS（SYSBP だけ SDV 対象）、AELOG に AE（繰り返し行）
CREATE FUNCTION pg_temp.spec(p_oid text, p_study jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
           'study', jsonb_build_object('oid', p_oid) || p_study,
           'events', '[{"oid": "V1", "type": "scheduled", "forms": ["DM", "VS"]},
                       {"oid": "AELOG", "type": "scheduled", "forms": ["AE"]}]'::jsonb,
           'forms', '[{"oid": "DM", "sdv": true, "item_groups": [{"oid": "DM", "items": [{"oid": "BRTHDAT"}, {"oid": "SEX"}]}]},
                      {"oid": "VS", "item_groups": [{"oid": "VS", "items": [{"oid": "SYSBP", "sdv": true}, {"oid": "DIABP"}]}]},
                      {"oid": "AE", "item_groups": [{"oid": "AE", "repeating": true, "items": [{"oid": "AETERM"}, {"oid": "AESER"}]}]}]'::jsonb)
$$;

CREATE FUNCTION pg_temp.ss(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;
-- 施設の ID（付与が使う site_id）。施設名から（2026-12-16 に施設マスタをなくし、施設は試験ごとに持つ）
CREATE FUNCTION pg_temp.site(p_name text, p_study bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT site_id FROM study_sites WHERE name_ja = p_name AND study_id = p_study $$;

CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
CREATE TEMP TABLE kt (name text PRIMARY KEY, v text);
GRANT SELECT, INSERT ON k, kt TO edc_app, edc_unblinded, edc_owner;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;

-- セッション（スーパーユーザーで作る。アプリのログインの代わり）と署名の再認証（edc_app で書く）
CREATE FUNCTION pg_temp.newsess(p_login text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
  VALUES (pg_temp.uid(p_login), sha256(convert_to(p_login || clock_timestamp()::text, 'UTF8')), now() + interval '12 hours', now())
  RETURNING id
$$;
CREATE FUNCTION pg_temp.sess(p_login text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM user_sessions WHERE user_id = pg_temp.uid(p_login) AND ended_at IS NULL $$;
CREATE FUNCTION pg_temp.reauth(p_login text, p_kind text DEFAULT 'password') RETURNS bigint
LANGUAGE sql AS $$ INSERT INTO signature_reauths (session_id, kind) VALUES (pg_temp.sess(p_login), p_kind) RETURNING id $$;

-- 入力の部品
CREATE FUNCTION pg_temp.ev(p_study bigint, p_subject bigint, p_event text) RETURNS bigint
LANGUAGE sql AS $$ INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (p_study, p_subject, p_event) RETURNING id $$;
CREATE FUNCTION pg_temp.fi(p_study bigint, p_event bigint, p_form text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  VALUES (p_study, p_event, p_form, edc_study_version_id(p_study)) RETURNING id
$$;
CREATE FUNCTION pg_temp.put(p_study bigint, p_fi bigint, p_group text, p_row integer, p_item text, p_value text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM item_group_rows WHERE study_id = p_study AND form_instance_id = p_fi AND group_oid = p_group AND row_no = p_row) THEN
    INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (p_study, p_fi, p_group, p_row);
  END IF;
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES (p_study, p_fi, p_group, p_row, p_item, p_value);
END $$;
CREATE FUNCTION pg_temp.done(p_study bigint, p_fi bigint) RETURNS void
LANGUAGE sql AS $$ UPDATE form_instances SET entry_status = 'complete' WHERE study_id = p_study AND id = p_fi $$;
-- 値の修正（理由つき）。行 1
CREATE FUNCTION pg_temp.setv(p_study bigint, p_fi bigint, p_group text, p_item text, p_value text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('app.reason', '架空の転記ミスの訂正', true);
  UPDATE item_data SET value = p_value WHERE study_id = p_study AND form_instance_id = p_fi AND group_oid = p_group AND row_no = 1 AND item_oid = p_item;
  PERFORM set_config('app.reason', '', true);
END $$;
-- 症例を登録し V1 の DM・VS を入れる（p_complete なら両方入力完了、でなければ VS は入力中）
CREATE FUNCTION pg_temp.case(p_study bigint, p_site text, p_complete boolean DEFAULT true, p_no text DEFAULT 'X') RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  s  bigint;
  e  bigint;
  f1 bigint;
  f2 bigint;
BEGIN
  INSERT INTO subjects (study_id, study_site_id, subject_no, is_test) VALUES (p_study, pg_temp.ss(p_study, p_site), p_no, p_no LIKE 'TEST-%')
  RETURNING id INTO s;
  e := pg_temp.ev(p_study, s, 'V1');
  f1 := pg_temp.fi(p_study, e, 'DM');
  PERFORM pg_temp.put(p_study, f1, 'DM', 1, 'BRTHDAT', '1970-01-01');
  PERFORM pg_temp.put(p_study, f1, 'DM', 1, 'SEX', 'M');
  PERFORM pg_temp.done(p_study, f1);
  f2 := pg_temp.fi(p_study, e, 'VS');
  PERFORM pg_temp.put(p_study, f2, 'VS', 1, 'SYSBP', '120');
  PERFORM pg_temp.put(p_study, f2, 'VS', 1, 'DIABP', '80');
  IF p_complete THEN
    PERFORM pg_temp.done(p_study, f2);
  END IF;
  RETURN s;
END $$;
-- AELOG の AE を作り、行を入れて入力完了にする（行 = 'AETERM,AESER'）
CREATE FUNCTION pg_temp.ae(p_study bigint, p_subject bigint, p_rows text[]) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  f bigint;
  i integer;
BEGIN
  f := pg_temp.fi(p_study, pg_temp.ev(p_study, p_subject, 'AELOG'), 'AE');
  FOR i IN 1 .. cardinality(p_rows) LOOP
    PERFORM pg_temp.put(p_study, f, 'AE', i, 'AETERM', split_part(p_rows[i], ',', 1));
    PERFORM pg_temp.put(p_study, f, 'AE', i, 'AESER', split_part(p_rows[i], ',', 2));
  END LOOP;
  PERFORM pg_temp.done(p_study, f);
  RETURN f;
END $$;
CREATE FUNCTION pg_temp.f(p_study bigint, p_subject bigint, p_form text) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT fi.id FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = p_study AND ei.subject_id = p_subject AND fi.form_oid = p_form ORDER BY fi.id LIMIT 1
$$;
CREATE FUNCTION pg_temp.d(p_study bigint, p_subject bigint, p_form text, p_item text) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT id FROM item_data WHERE study_id = p_study AND form_instance_id = pg_temp.f(p_study, p_subject, p_form) AND row_no = 1 AND item_oid = p_item
$$;
CREATE FUNCTION pg_temp.sig(p_id bigint) RETURNS signatures
LANGUAGE sql STABLE AS $$ SELECT * FROM signatures WHERE id = p_id $$;
-- まとめて数える sdv_form_counts と、値ごとの sdv_item_status が同じ（SDV の前・修正の後・取り消しの後に比べる）
CREATE FUNCTION pg_temp.sdv_counts_same() RETURNS boolean LANGUAGE sql AS $$
  WITH a AS (SELECT form_instance_id, required, done, modified
               FROM sdv_form_counts(11, ARRAY(SELECT id FROM study_sites WHERE study_id = 11))),
       b AS (SELECT st.form_instance_id, count(*)::integer, count(st.sdv_record_id)::integer,
                    count(*) FILTER (WHERE st.sdv_record_id IS NULL
                                       AND EXISTS (SELECT 1 FROM sdv_records v WHERE v.study_id = 11 AND v.item_data_id = st.item_data_id
                                                      AND v.revoked_at IS NULL AND v.item_version < st.version))::integer
               FROM sdv_item_status st WHERE st.study_id = 11 AND st.required GROUP BY st.form_instance_id)
  SELECT EXISTS (SELECT 1 FROM a) AND NOT EXISTS (TABLE a EXCEPT TABLE b) AND NOT EXISTS (TABLE b EXCEPT TABLE a)
$$;
CREATE FUNCTION pg_temp.fs(p_study bigint, p_subject bigint, p_form text) RETURNS form_states
LANGUAGE sql STABLE AS $$ SELECT * FROM form_states WHERE study_id = p_study AND form_instance_id = pg_temp.f(p_study, p_subject, p_form) $$;
CREATE FUNCTION pg_temp.qn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'qry_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.raise(p_study bigint, p_n integer, p_origin text, p_fi bigint, p_group text, p_item text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text)
  VALUES (p_study, pg_temp.qn(p_n), p_origin, p_fi, p_group, 1, p_item, '{"ja": "架空の確認です。ご確認ください。"}')
  RETURNING id
$$;
CREATE FUNCTION pg_temp.msg(p_study bigint, p_query bigint, p_kind text, p_body text, p_close text DEFAULT NULL) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES (p_study, p_query, p_kind, p_close, p_body)
$$;
CREATE FUNCTION pg_temp.audits(p_study bigint, p_action text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT count(*) FROM audit_events WHERE study_id = p_study AND action = p_action $$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 11（GCP、症例単位）・12（GCP、フォーム単位 [AE]）・13（非 GCP）・施設・ロールと付与
--   s.inv  施設 A の責任医師（data.entry・form.sign・query.answer）  s.inv2 施設 B の責任医師
--   s.crc  施設 A の CRC（data.entry・query.answer）
--   s.mon  施設 A のモニター（query.raise・sdv.record・form.lock）
--   s.dm   全施設の DM（query.raise・form.lock）  s.dm2 全施設（form.lock・form.unlock_approve）  s.qa 全施設（form.unlock_approve・audit.read）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO users (login, email, name_ja, name_en, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'Fictional ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['s.inv', 's.inv2', 's.crc', 's.mon', 's.dm', 's.dm2', 's.qa']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (11, 'EX-011', '架空試験 11', 'gcp',     'open', 15, 'setup'),
  (12, 'EX-012', '架空試験 12', 'gcp',     'open', 15, 'setup'),
  (13, 'EX-013', '架空試験 13', 'non_gcp', 'open', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(11) >= 1 AND edc_create_study_partitions(12) >= 1 AND edc_create_study_partitions(13) >= 1,
                  '準備 試験 11・12・13 の区画を作れる（sdv_records も）');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded)
SELECT s, r.code, r.name, r.perms, true
  FROM unnest(ARRAY[11, 12, 13]) s
 CROSS JOIN (VALUES ('S_INV', '架空 責任医師', '{data.entry,form.sign,query.read,query.answer}'::text[]),
                    ('S_CRC', '架空 CRC', '{data.entry,query.read,query.answer}'),
                    ('S_MON', '架空 モニター', '{query.read,query.raise,sdv.record,form.lock}'),
                    ('S_DM', '架空 DM', '{query.read,query.raise,form.lock,site.manage}'),
                    ('S_DM2', '架空 DM 責任者', '{query.read,form.lock,form.unlock_approve,alert.receive}'),
                    ('S_QA', '架空 品質保証', '{form.unlock_approve,audit.read}')) r(code, name, perms);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO study_sites (study_id, site_code, name_ja)
SELECT s, c, n FROM unnest(ARRAY[11, 12, 13]) s CROSS JOIN (VALUES ('架空署名病院A', '01'), ('架空署名病院B', '02')) x(n, c);
SELECT pg_temp.uat_spec(11, pg_temp.spec('EX-011', '{"sdv": {"full_first_subjects": 1}}'));
SELECT pg_temp.uat_spec(12, pg_temp.spec('EX-012', '{"signatures": {"level": "form", "forms": ["AE"]}}'));
SELECT pg_temp.uat_spec(13, pg_temp.spec('EX-013', '{}'));
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), s, CASE WHEN v.c IS NULL THEN NULL::bigint ELSE pg_temp.site(v.c, s) END,
       (SELECT r.id FROM roles r WHERE r.study_id = s AND r.code = v.r), 1
  FROM unnest(ARRAY[11, 12, 13]) s
 CROSS JOIN (VALUES ('s.inv', '架空署名病院A', 'S_INV'), ('s.inv2', '架空署名病院B', 'S_INV'), ('s.crc', '架空署名病院A', 'S_CRC'),
                    ('s.mon', '架空署名病院A', 'S_MON'), ('s.dm', NULL, 'S_DM'), ('s.dm2', NULL, 'S_DM2'), ('s.qa', NULL, 'S_QA')) v(u, c, r);
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE study_id IN (11, 12, 13)) = 21, '準備 付与 21 件');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('s.dm');
UPDATE study_sites SET irb_approved = true, head_approved = true, contract_signed = true,
       status = 'enrolling'
 WHERE study_id IN (11, 12, 13);
COMMIT;
RESET ROLE;
SELECT pg_temp.newsess(l) FROM unnest(ARRAY['s.inv', 's.inv2', 's.crc', 's.mon', 's.dm', 's.dm2', 's.qa']) l;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('a1', pg_temp.case(11, '01'));          -- 施設 A の最初の症例（SDV は全項目）
INSERT INTO k VALUES ('a2', pg_temp.case(11, '01', false));   -- VS が入力中
INSERT INTO k VALUES ('a4', pg_temp.case(11, '01'));
INSERT INTO k VALUES ('a5', pg_temp.case(11, '01'));
SELECT pg_temp.ctx('s.inv2');
INSERT INTO k VALUES ('a3', pg_temp.case(11, '02'));
COMMIT;

-- ---------------------------------------------------------------------
-- ① 再認証の記録（最初は ID とパスワード、本人・セッション・経路・1 回だけ）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.fails($$SELECT pg_temp.reauth('s.inv', 'password')$$, '42501',
                     '① セッションで最初の署名はパスワードだけでは再認証できない（§11.200(a)(1)）', 'REAUTH_REQUIRED%ID とパスワード%');
INSERT INTO k VALUES ('r0', pg_temp.reauth('s.inv', 'id_password'));
SELECT pg_temp.ok((SELECT user_id = pg_temp.uid('s.inv') AND consumed_at IS NULL AND request_id = edc_ctx('request_id')
                     FROM signature_reauths WHERE id = pg_temp.k('r0'))
                  AND (SELECT signature_auth_at IS NOT NULL FROM user_sessions WHERE id = pg_temp.sess('s.inv')),
                  '① ID とパスワードの再認証で、利用者・要求 ID が入り、セッションに最初の署名の認証が残る');
INSERT INTO k VALUES ('r0b', pg_temp.reauth('s.inv', 'password'));
SELECT pg_temp.ok(pg_temp.k('r0b') IS NOT NULL, '① 2 回目からはパスワードだけで再認証できる');
SELECT pg_temp.fails($$INSERT INTO signature_reauths (session_id, kind) VALUES (pg_temp.sess('s.crc'), 'id_password')$$, '42501',
                     '① 他人のセッションでは再認証を記録できない', 'REAUTH_REQUIRED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.reauth('s.inv')$$, '42501', '① MCP からは再認証を記録できない', 'REAUTH_REQUIRED%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv2');
INSERT INTO k VALUES ('r_inv2', pg_temp.reauth('s.inv2', 'id_password'));
SELECT pg_temp.ok((SELECT count(*) FROM signature_reauths) = 1, '① 再認証の記録は本人の分だけ見える（RLS）');
SELECT pg_temp.fails($$UPDATE signature_reauths SET consumed_at = now()$$, '42501', '① アプリは再認証の記録を書き換えられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ② 症例単位の署名: 条件（入力完了・権限・経路・設定）、内容のハッシュ、氏名・意味、監査証跡
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a2'), pg_temp.reauth('s.inv'))$$, '55000',
                     '② 入力完了でないフォームがある症例には署名できない（決定 5）', 'SIGNATURE_TARGET_INCOMPLETE%1 件%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'form_instance', pg_temp.f(11, pg_temp.k('a1'), 'DM'), pg_temp.reauth('s.inv'))$$, '55000',
                     '② 症例単位の試験ではフォームに署名しない', 'SIGNATURE_NOT_APPLICABLE%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'event', pg_temp.k('a1'), pg_temp.reauth('s.inv'))$$, '55000',
                     '② 知らない対象の種類には署名しない', 'SIGNATURE_NOT_APPLICABLE%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a3'), pg_temp.reauth('s.inv'))$$, '42501',
                     '② 別の施設の症例には署名できない', '%form.sign%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a1'), 0)$$, '42501', '② 再認証の記録がなければ署名できない', 'REAUTH_REQUIRED%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.k('r_inv2'))$$, '42501',
                     '② 他人の再認証では署名できない', 'REAUTH_REQUIRED%');
INSERT INTO k VALUES ('g1', sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ok((SELECT signer_id = pg_temp.uid('s.inv') AND signer_login = 's.inv' AND signer_name = '架空 s.inv (Fictional s.inv)'
                          AND meaning = 'responsibility' AND target_type = 'subject' AND target_id = pg_temp.k('a1')
                          AND target_ref = (SELECT subject_no FROM subjects WHERE id = pg_temp.k('a1'))
                          AND content_sha256 = sig_content_sha256(11, 'subject', pg_temp.k('a1')) AND reauth_kind = 'password'
                          AND invalidated_at IS NULL AND signed_at IS NOT NULL
                     FROM signatures WHERE id = pg_temp.k('g1')),
                  '② 署名に署名者（ID・氏名）・日時・意味・内容のハッシュ・再認証の種類が残る（§11.50、§11.70）');
SELECT pg_temp.ok(sig_subject_content(11, pg_temp.k('a1')) ?& ARRAY['status', 'eligibility_confirmed_on', 'randomized_on', 'treatment_ended_on',
                                                                     'ended_on', 'consent_withdrawn_on', 'forms'],
                  '② 症例の署名の内容に状態と日付（治療終了日を含む。DS-05 4.2）・フォームが入る');
SELECT pg_temp.ok((SELECT consumed_at IS NOT NULL FROM signature_reauths WHERE id = (pg_temp.sig(pg_temp.k('g1'))).reauth_id),
                  '② 署名で再認証の記録が消費される');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(e.target_type = 'subject' AND e.channel = 'web' AND e.origin = 'human'
                                               AND e.new_value ->> 'meaning' = 'responsibility'
                                               AND e.new_value ->> 'content_sha256' = encode((pg_temp.sig(pg_temp.k('g1'))).content_sha256, 'hex'))
                     FROM audit_events e WHERE e.study_id = 11 AND e.action = 'signature.sign'),
                  '② 監査証跡 signature.sign（意味・内容のハッシュ）');
SELECT pg_temp.ok(edc_sig_meaning_text('responsibility') ->> 'ja' LIKE '責任%', '② 意味の文言（日本語・英語）を返せる');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.reauth('s.inv'))$$, '55000',
                     '② 有効な署名がある症例には重ねて署名しない', 'ALREADY_SIGNED%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a4'), (pg_temp.sig(pg_temp.k('g1'))).reauth_id)$$, '42501',
                     '② 再認証の記録は 1 回しか使えない（決定 7）', 'REAUTH_REQUIRED%');
INSERT INTO k VALUES ('r_old', pg_temp.reauth('s.inv'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a4'), 0)$$, '42501', '② form.sign がなければ署名できない', '%form.sign%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv', 'mcp');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a4'), 0)$$, '42501', '② MCP からは署名できない', '%画面%');
COMMIT;
RESET ROLE;
SET session_replication_role = replica;
UPDATE signature_reauths SET verified_at = verified_at - interval '3 minutes' WHERE id = (SELECT id FROM k WHERE name = 'r_old');
SET session_replication_role = origin;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a4'), pg_temp.k('r_old'))$$, '42501',
                     '② 2 分を過ぎた再認証では署名できない', 'REAUTH_REQUIRED%2 分%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv2');
INSERT INTO k VALUES ('r_inv2b', pg_temp.reauth('s.inv2'));
COMMIT;
RESET ROLE;
UPDATE user_sessions SET ended_at = now(), end_reason = 'logout' WHERE user_id = pg_temp.uid('s.inv2') AND ended_at IS NULL;
SELECT pg_temp.newsess('s.inv2');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.inv2');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a3'), pg_temp.k('r_inv2b'))$$, '42501',
                     '② 再認証したセッションが終わっていれば署名できない', 'REAUTH_REQUIRED%セッション%');
SELECT pg_temp.fails($$SELECT pg_temp.reauth('s.inv2', 'password')$$, '42501',
                     '② 新しいセッションでは再び ID とパスワードが要る', 'REAUTH_REQUIRED%');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ 無効化: 値の変更・行の削除・フォームの追加・症例の状態。値が同じなら無効にならない。再署名できる
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a1'), 'DM'), 'DM', 'SEX', 'M');
SELECT pg_temp.ok((pg_temp.sig(pg_temp.k('g1'))).invalidated_at IS NULL, '③ 同じ値の保存では署名は無効にならない');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a1'), 'VS'), 'VS', 'SYSBP', '130');
SELECT pg_temp.ok((SELECT invalidated_at IS NOT NULL AND invalidated_reason LIKE '値の変更%SYSBP%版 2%'
                          AND invalidated_request_id = edc_ctx('request_id')
                     FROM signatures WHERE id = pg_temp.k('g1')),
                  '③ 値を変えると症例の署名が無効になり、原因と要求 ID が残る（URS-ESG-005）');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(e.origin = 'system' AND e.target_type = 'signature' AND e.target_id = pg_temp.k('g1')
                                               AND e.new_value ->> 'cause' LIKE '値の変更%')
                     FROM audit_events e WHERE e.study_id = 11 AND e.action = 'signature.invalidate'),
                  '③ 監査証跡 signature.invalidate（origin = system、原因）');
SELECT pg_temp.ok((SELECT count(*) FROM form_states WHERE study_id = 11 AND subject_id = pg_temp.k('a1') AND signature_status = 'invalidated') = 2,
                  '③ 状態の一覧で「要再署名」（invalidated）になる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('g2', sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ok((SELECT count(*) FILTER (WHERE invalidated_at IS NULL) = 1 AND count(*) = 2 FROM signatures
                    WHERE study_id = 11 AND target_type = 'subject' AND target_id = pg_temp.k('a1')),
                  '③ 再署名できる（無効の署名は記録として残る）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('ae1', pg_temp.ae(11, pg_temp.k('a1'), ARRAY['架空の頭痛,N', '架空の頭痛,N']));
SELECT pg_temp.ok((SELECT invalidated_reason LIKE 'フォームの追加%AE%' FROM signatures WHERE id = pg_temp.k('g2')),
                  '③ フォームを追加すると症例の署名が無効になる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('g3', sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.reauth('s.inv')));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
UPDATE item_group_rows SET remove_reason = '架空の重複入力' WHERE study_id = 11 AND form_instance_id = pg_temp.k('ae1') AND row_no = 2;
SELECT pg_temp.ok((SELECT invalidated_reason LIKE '行の削除%AE%2%' FROM signatures WHERE id = pg_temp.k('g3')),
                  '③ 行を削除すると症例の署名が無効になる');
SELECT pg_temp.ok(jsonb_array_length(sig_form_content(11, pg_temp.k('ae1')) -> 'items') = 2,
                  '③ 署名の内容に削除した行は入らない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('g4', sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.reauth('s.inv')));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() WHERE study_id = 11 AND id = pg_temp.k('a1');
SELECT pg_temp.ok((SELECT invalidated_reason LIKE '症例の状態%screening → enrolled%' FROM signatures WHERE id = pg_temp.k('g4')),
                  '③ 症例の状態・日付を変えると症例の署名が無効になる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('g5', sig_sign(11, 'subject', pg_temp.k('a1'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ok((SELECT count(*) FROM signatures WHERE study_id = 11 AND target_id = pg_temp.k('a1') AND invalidated_at IS NULL) = 1
                  AND pg_temp.audits(11, 'signature.invalidate') = 4,
                  '③ 有効な署名はいつも 1 件、無効化はそれぞれ監査証跡に残る');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ フォーム単位の署名（試験 12、forms: [AE]）。対象外のフォーム・症例には署名しない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('b1', pg_temp.case(12, '01'));
INSERT INTO k VALUES ('b1ae', pg_temp.ae(12, pg_temp.k('b1'), ARRAY['架空の発疹,N']));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.ok(edc_sig_settings(12) = '{"enabled": true, "level": "form", "forms": ["AE"]}'::jsonb, '④ 試験 12 の設定はフォーム単位 [AE]');
SELECT pg_temp.fails($$SELECT sig_sign(12, 'subject', pg_temp.k('b1'), pg_temp.reauth('s.inv'))$$, '55000',
                     '④ フォーム単位の試験では症例に署名しない', 'SIGNATURE_NOT_APPLICABLE%');
SELECT pg_temp.fails($$SELECT sig_sign(12, 'form_instance', pg_temp.f(12, pg_temp.k('b1'), 'DM'), pg_temp.reauth('s.inv'))$$, '55000',
                     '④ forms にないフォームには署名しない', 'SIGNATURE_NOT_APPLICABLE%');
INSERT INTO k VALUES ('h1', sig_sign(12, 'form_instance', pg_temp.k('b1ae'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ok((SELECT target_ref = (SELECT subject_no FROM subjects WHERE id = pg_temp.k('b1')) || '/AELOG/AE'
                          AND content_sha256 = sig_content_sha256(12, 'form_instance', pg_temp.k('b1ae'))
                     FROM signatures WHERE id = pg_temp.k('h1'))
                  AND (SELECT new_value ->> 'signature_id' = pg_temp.k('h1')::text AND form_oid = 'AE'
                         FROM audit_events WHERE study_id = 12 AND action = 'signature.sign'),
                  '④ AE に署名でき、対象（症例/Visit/フォーム）とフォームの内容のハッシュが残る');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.setv(12, pg_temp.f(12, pg_temp.k('b1'), 'DM'), 'DM', 'SEX', 'F');
SELECT pg_temp.ok((pg_temp.sig(pg_temp.k('h1'))).invalidated_at IS NULL, '④ ほかのフォームの変更ではフォームの署名は無効にならない');
SELECT pg_temp.setv(12, pg_temp.k('b1ae'), 'AE', 'AETERM', '架空の発熱');
SELECT pg_temp.ok((pg_temp.sig(pg_temp.k('h1'))).invalidated_at IS NOT NULL, '④ そのフォームの値を変えるとフォームの署名が無効になる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('h2', sig_sign(12, 'form_instance', pg_temp.k('b1ae'), pg_temp.reauth('s.inv')));
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ 完全性の検証: トリガを通らない改ざんを sig_verify が見つける。検証の結果は sig_verifications に残る
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM sig_verify(11)) AND NOT EXISTS (SELECT 1 FROM sig_verify(12)),
                  '⑤ 有効な署名の内容は今の記録と一致する');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok((SELECT kind = 'nightly' AND result = 'match' AND mismatches = 0 AND mismatch_ids = '{}' AND signatures_checked >= 1
                          AND signatures_checked = (SELECT count(*) FROM signatures WHERE study_id = 11 AND invalidated_at IS NULL)
                          AND run_by = coalesce(pg_temp.uid('system'), 1) AND request_id = edc_ctx('request_id')
                     FROM sig_verification_record(11, 'nightly')),
                  '⑤ 毎晩の検証の記録（worker）: 有効な署名の数・不一致 0・match を DB が数えて残す');
COMMIT;
RESET ROLE;
SET session_replication_role = replica;
UPDATE item_data SET value = '999' WHERE study_id = 11 AND id = pg_temp.d(11, pg_temp.k('a1'), 'VS', 'SYSBP');
SET session_replication_role = origin;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(signature_id = pg_temp.k('g5') AND recorded_sha256 <> current_sha256) FROM sig_verify(11)),
                  '⑤ 無効化をすり抜けた変更（トリガを止めた改ざん）を sig_verify が見つける（§11.70）');
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok((SELECT result = 'mismatch' AND mismatches = 1 AND mismatch_ids = ARRAY[pg_temp.k('g5')]
                          AND signatures_checked = (SELECT count(*) FROM signatures WHERE study_id = 11 AND invalidated_at IS NULL)
                     FROM sig_verification_record(11, 'nightly')),
                  '⑤ 改ざんの後の毎晩の検証は mismatch と不一致の署名の ID を残す');
COMMIT;
RESET ROLE;
SET session_replication_role = replica;
UPDATE item_data SET value = '130' WHERE study_id = 11 AND id = pg_temp.d(11, pg_temp.k('a1'), 'VS', 'SYSBP');
SET session_replication_role = origin;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM sig_verify(11)), '⑤ 元に戻すと一致する（ハッシュは内容だけで決まる）');
SELECT pg_temp.ctx('s.qa');
SELECT pg_temp.ok((SELECT kind = 'manual' AND result = 'match' AND run_by = pg_temp.uid('s.qa') FROM sig_verification_record(11, 'manual')),
                  '⑤ 求めたときの検証は audit.read を持つ人が画面から記録できる（元に戻した後は match）');
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT * FROM sig_verification_record(11, 'manual')$$, '42501', '⑤ audit.read がなければ検証を記録できない');
SELECT pg_temp.fails($$SELECT * FROM sig_verification_record(11, 'nightly')$$, '42501', '⑤ 画面からは毎晩の検証を記録できない');
SELECT pg_temp.ctx('s.qa', 'mcp');
SELECT pg_temp.fails($$SELECT * FROM sig_verification_record(11, 'manual')$$, '42501', '⑤ MCP からは検証を記録できない');
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT * FROM sig_verification_record(99, 'nightly')$$, '42501', '⑤ スコープ外の試験の検証は記録できない');
SELECT pg_temp.fails($$INSERT INTO sig_verifications (study_id, kind, run_by, signatures_checked, mismatches, result, request_id)
                       VALUES (11, 'nightly', 1, 0, 0, 'match', 'req_' || repeat('0', 26))$$, '42501',
                     '⑤ アプリは検証の記録を直接書けない（数は関数が DB で数える）');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$UPDATE sig_verifications SET mismatches = 0, mismatch_ids = '{}', result = 'match' WHERE study_id = 11$$, '42501',
                     '⑤ 検証の記録はスーパーユーザーでも書き換えられない（追記のみ）');
SELECT pg_temp.fails($$DELETE FROM sig_verifications WHERE study_id = 11$$, '42501', '⑤ 検証の記録は消せない');
SELECT pg_temp.fails($$TRUNCATE sig_verifications$$, '42501', '⑤ 検証の記録の TRUNCATE も拒否');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.ok((SELECT count(*) = 3 AND count(*) FILTER (WHERE result = 'mismatch') = 1
                     FROM sig_verifications WHERE study_id = 11),
                  '⑤ 検証の記録は試験のスコープで読める（3 件。うち不一致 1 件）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 記録の変更・削除の拒否
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$INSERT INTO signatures (study_id, subject_id, target_type, target_id, target_ref, meaning, signer_id, signer_login,
                                              signer_name, content_sha256, reauth_id, reauth_kind, request_id)
                       VALUES (11, pg_temp.k('a4'), 'subject', pg_temp.k('a4'), 'x', 'responsibility', pg_temp.uid('s.inv'), 's.inv', 'x',
                               sha256('x'), pg_temp.k('r0b'), 'password', edc_ctx('request_id'))$$, '42501', '⑥ アプリは署名を直接書けない');
SELECT pg_temp.fails($$UPDATE signatures SET signer_name = 'x' WHERE id = pg_temp.k('g5')$$, '42501', '⑥ アプリは署名を変えられない');
SELECT pg_temp.fails($$DELETE FROM signatures WHERE id = pg_temp.k('g1')$$, '42501', '⑥ アプリは署名を削除できない');
SELECT pg_temp.fails($$SELECT edc_consume_reauth(pg_temp.k('r0b'))$$, '42501', '⑥ 再認証の消費はアプリから呼べない');
COMMIT;
RESET ROLE;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$UPDATE signatures SET signer_name = '架空の別人' WHERE id = pg_temp.k('g5')$$, '42501',
                     '⑥ 所有者でも署名者は変えられない', '%ほかは変えられません%');
SELECT pg_temp.fails($$UPDATE signatures SET content_sha256 = sha256('x') WHERE id = pg_temp.k('g5')$$, '42501',
                     '⑥ 所有者でも内容のハッシュは変えられない', '%ほかは変えられません%');
SELECT pg_temp.fails($$UPDATE signatures SET invalidated_at = now(), invalidated_reason = 'x', invalidated_request_id = 'req_x' WHERE id = pg_temp.k('g1')$$,
                     '42501', '⑥ 無効化は 1 回だけ（書き直せない）', '%記録済み%');
SELECT pg_temp.fails($$TRUNCATE signatures$$, '42501', '⑥ 署名は TRUNCATE できない');
SELECT pg_temp.ctx('s.inv');   -- 再認証の記録は本人にしか見えない（RLS）
SELECT pg_temp.fails($$UPDATE signature_reauths SET consumed_at = now() WHERE id = (pg_temp.sig(pg_temp.k('g5'))).reauth_id$$, '42501',
                     '⑥ 消費した再認証は戻せない', '%記録済み%');
SELECT pg_temp.fails($$UPDATE signature_reauths SET kind = 'id_password' WHERE id = pg_temp.k('r0b')$$, '42501',
                     '⑥ 再認証の種類は変えられない', '%ほかは変えられません%');
SELECT pg_temp.fails($$DELETE FROM signature_reauths WHERE id = pg_temp.k('r0b')$$, '42501', '⑥ 再認証の記録は所有者でも削除できない');
COMMIT;
RESET ROLE;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑦ SDV: 対象（フォーム・項目の印、最初の n 例）、記録、修正した項目だけ未了に戻る、取り消し、権限
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'VS'))$$, '42501', '⑦ sdv.record がなければ SDV を記録できない', '%sdv.record%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon', 'mcp');
SELECT pg_temp.fails($$SELECT sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'VS'))$$, '42501', '⑦ MCP からは SDV を記録できない', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.fails($$SELECT sdv_record(11, pg_temp.f(11, pg_temp.k('a3'), 'VS'))$$, '42501', '⑦ 別の施設の症例には SDV を記録できない', '%sdv.record%');
SELECT pg_temp.ok((SELECT bool_and(required) FROM sdv_item_status WHERE study_id = 11 AND form_instance_id = pg_temp.f(11, pg_temp.k('a2'), 'DM'))
                  AND (SELECT required FROM sdv_item_status WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a2'), 'VS', 'SYSBP'))
                  AND NOT (SELECT required FROM sdv_item_status WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a2'), 'VS', 'DIABP')),
                  '⑦ SDV の対象はフォームの印（DM）と項目の印（SYSBP）。印のない項目（DIABP）は対象外');
SELECT pg_temp.ok((SELECT required FROM sdv_item_status WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a1'), 'VS', 'DIABP'))
                  AND (SELECT required FROM sdv_item_status WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a3'), 'VS', 'DIABP')),
                  '⑦ 施設ごとの最初の 1 例（full_first_subjects: 1）は全項目が対象（施設 A の a1、施設 B の a3）');
SELECT pg_temp.ok(pg_temp.sdv_counts_same(), '⑦ フォームごとにまとめた数（sdv_form_counts）は、値ごとの状態の数と同じ（SDV の前）');
INSERT INTO k VALUES ('n_a2vs', sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'VS')));
SELECT pg_temp.ok(pg_temp.k('n_a2vs') = 2 AND (SELECT verified_by = pg_temp.uid('s.mon') AND item_version = 1 FROM sdv_records
                                                 WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a2'), 'VS', 'SYSBP')),
                  '⑦ フォームの全項目に SDV を記録でき、確認した人と値の版が残る');
SELECT pg_temp.ok(sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'VS')) = 0, '⑦ 同じ版に重ねて記録しない（0 件）');
SELECT pg_temp.ok((pg_temp.fs(11, pg_temp.k('a2'), 'VS')).sdv_status = 'done' AND (pg_temp.fs(11, pg_temp.k('a2'), 'VS')).sdv_required = 1,
                  '⑦ フォームの SDV の状態: 対象 1 件がすべて済み → done');
INSERT INTO k VALUES ('n_a2dm', sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'DM'), ARRAY[pg_temp.d(11, pg_temp.k('a2'), 'DM', 'SEX')]));
SELECT pg_temp.ok(pg_temp.k('n_a2dm') = 1 AND (pg_temp.fs(11, pg_temp.k('a2'), 'DM')).sdv_status = 'partial',
                  '⑦ 項目を選んで記録でき、一部だけなら partial');
SELECT pg_temp.fails($$SELECT sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'DM'), ARRAY[pg_temp.d(11, pg_temp.k('a2'), 'VS', 'SYSBP')])$$, '23514',
                     '⑦ フォームにない値は記録できない', '%フォームにない値%');
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(form_oid IN ('VS', 'DM') AND (new_value ->> 'count')::integer >= 1)
                     FROM audit_events WHERE study_id = 11 AND action = 'sdv.record'),
                  '⑦ 監査証跡 sdv.record（件数と値・版）。記録が 0 件のときは残さない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a2'), 'VS'), 'VS', 'SYSBP', '140');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.ok((SELECT sdv_record_id IS NULL AND version = 2 FROM sdv_item_status WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a2'), 'VS', 'SYSBP'))
                  AND (SELECT sdv_record_id IS NOT NULL FROM sdv_item_status WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a2'), 'VS', 'DIABP'))
                  AND (pg_temp.fs(11, pg_temp.k('a2'), 'VS')).sdv_status = 'pending',
                  '⑦ 修正した項目だけ SDV 未了に戻る（決定 4。記録は版ごと）');
SELECT pg_temp.ok(pg_temp.sdv_counts_same()
                  AND (SELECT modified = 1 AND done = 0 FROM sdv_form_counts(11, ARRAY(SELECT id FROM study_sites WHERE study_id = 11))
                        WHERE form_instance_id = pg_temp.f(11, pg_temp.k('a2'), 'VS')),
                  '⑦ まとめた数は、SDV の後に修正したときも同じ（修正 1 件）');
SELECT pg_temp.ok(sdv_record(11, pg_temp.f(11, pg_temp.k('a2'), 'VS')) = 1, '⑦ 再び記録すると修正した項目（新しい版）だけが記録される');
INSERT INTO k SELECT 'sdv_sex', id FROM sdv_records WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a2'), 'DM', 'SEX');
SELECT pg_temp.fails($$SELECT sdv_revoke(11, pg_temp.k('sdv_sex'), 'x')$$, '23514', '⑦ 取り消しには理由（2 文字以上）が要る');
SELECT sdv_revoke(11, pg_temp.k('sdv_sex'), '架空の誤記録');
SELECT pg_temp.ok((SELECT revoked_by = pg_temp.uid('s.mon') AND revoke_reason = '架空の誤記録' FROM sdv_records WHERE study_id = 11 AND id = pg_temp.k('sdv_sex'))
                  AND (pg_temp.fs(11, pg_temp.k('a2'), 'DM')).sdv_done = 0 AND pg_temp.audits(11, 'sdv.revoke') = 1,
                  '⑦ 取り消すと未了に戻り、取り消した人・理由・監査証跡が残る');
SELECT pg_temp.ok(pg_temp.sdv_counts_same()
                  AND NOT EXISTS (SELECT 1 FROM sdv_form_counts(11, ARRAY[]::bigint[])), '⑦ まとめた数は、取り消しの後も同じ。施設がなければ空');
SELECT pg_temp.fails($$SELECT sdv_revoke(11, pg_temp.k('sdv_sex'), '架空の誤記録')$$, '55000', '⑦ 取り消し済みは取り消せない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ 非 GCP の既定（署名・SDV なし）と spec での有効化
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('c1', pg_temp.case(13, '01'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.ok((edc_sig_settings(13) ->> 'enabled')::boolean = false AND (edc_sdv_settings(13) ->> 'enabled')::boolean = false
                  AND (edc_sig_settings(11) ->> 'enabled')::boolean AND edc_sig_settings(11) ->> 'level' = 'subject'
                  AND (edc_sdv_settings(11) ->> 'full_first_subjects')::integer = 1,
                  '⑧ 既定: GCP は署名（症例単位）と SDV あり、非 GCP はなし（決定 6）');
SELECT pg_temp.fails($$SELECT sig_sign(13, 'subject', pg_temp.k('c1'), pg_temp.reauth('s.inv'))$$, '55000',
                     '⑧ 非 GCP の既定では署名しない', 'SIGNATURE_NOT_ENABLED%');
SELECT pg_temp.ok((pg_temp.fs(13, pg_temp.k('c1'), 'DM')).signature_status = 'not_required'
                  AND (pg_temp.fs(13, pg_temp.k('c1'), 'DM')).sdv_status = 'not_required',
                  '⑧ 状態の一覧でも署名・SDV は対象外');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM sdv_form_counts(13, ARRAY(SELECT id FROM study_sites WHERE study_id = 13))),
                  '⑧ SDV を使わない試験では、まとめた数も空');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.fails($$SELECT sdv_record(13, pg_temp.f(13, pg_temp.k('c1'), 'DM'))$$, '55000', '⑧ 非 GCP の既定では SDV を記録しない', 'SDV_NOT_ENABLED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.uat_spec(13, pg_temp.spec('EX-013', '{"signatures": {"enabled": true}, "sdv": {"enabled": true}}'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('c1sig', sig_sign(13, 'subject', pg_temp.k('c1'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ok(pg_temp.k('c1sig') IS NOT NULL, '⑧ spec で有効にすると非 GCP でも署名できる');
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.ok(sdv_record(13, pg_temp.f(13, pg_temp.k('c1'), 'DM')) = 2, '⑧ spec で有効にすると非 GCP でも SDV を記録できる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ フリーズ: 値は不可、クエリ・SDV・署名は可。解除は理由だけ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'form', pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'freeze', 'x')$$, '23514', '⑨ フリーズには理由（2 文字以上）が要る');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'form', pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'hold', '架空の理由')$$, '23514', '⑨ 知らない種類はかけられない');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'visit', pg_temp.k('a4'), 'freeze', '架空の理由')$$, '23514', '⑨ 知らない単位はかけられない');
INSERT INTO k VALUES ('fz', lock_apply(11, 'form', pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'freeze', '架空のデータ固定前の確認'));
SELECT pg_temp.fails($$SELECT lock_apply(11, 'form', pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'freeze', '架空の理由')$$, '55000',
                     '⑨ 同じ対象に同じ種類を重ねてかけない', 'ALREADY_LOCKED%');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(target_type = 'data_lock' AND new_value ->> 'scope' = 'form' AND reason = '架空のデータ固定前の確認')
                     FROM audit_events WHERE study_id = 11 AND action = 'data.freeze')
                  AND edc_lock_level(11, pg_temp.k('a4'), pg_temp.f(11, pg_temp.k('a4'), 'VS')) = 'freeze'
                  AND edc_lock_level(11, pg_temp.k('a4'), pg_temp.f(11, pg_temp.k('a4'), 'DM')) IS NULL,
                  '⑨ 監査証跡 data.freeze（単位・理由）。フリーズはそのフォームだけに効く');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm', 'mcp');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'subject', pg_temp.k('a4'), 'freeze', '架空の理由')$$, '42501', '⑨ MCP からはフリーズできない', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'subject', pg_temp.k('a4'), 'freeze', '架空の理由')$$, '42501', '⑨ form.lock がなければフリーズできない', '%form.lock%');
SELECT pg_temp.fails($$SELECT lock_release(11, pg_temp.k('fz'), '架空の理由')$$, '42501', '⑨ form.lock がなければ解除できない', '%form.lock%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'subject', pg_temp.k('a3'), 'freeze', '架空の理由')$$, '42501', '⑨ 施設に限った form.lock は他の施設にかけられない', '%form.lock%');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'study', NULL, 'freeze', '架空の理由')$$, '42501', '⑨ 試験の単位には試験全体の form.lock が要る', '%試験全体%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'VS', 'SYSBP', '150')$$, '55000', '⑨ フリーズしたフォームの値は変えられない', 'FORM_FROZEN%');
SELECT pg_temp.fails($$UPDATE form_instances SET entry_status = 'in_progress' WHERE study_id = 11 AND id = pg_temp.f(11, pg_temp.k('a4'), 'VS')$$, '55000',
                     '⑨ フリーズしたフォームの入力完了は取り消せない', 'FORM_FROZEN%');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a4'), 'DM'), 'DM', 'SEX', 'F');
SELECT pg_temp.ok((SELECT value = 'F' FROM item_data WHERE study_id = 11 AND id = pg_temp.d(11, pg_temp.k('a4'), 'DM', 'SEX')), '⑨ 同じ症例の他のフォームは変えられる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
INSERT INTO k VALUES ('q1', pg_temp.raise(11, 1, 'monitor', pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'VS', 'SYSBP'));
SELECT pg_temp.ok(sdv_record(11, pg_temp.f(11, pg_temp.k('a4'), 'VS')) = 2, '⑨ フリーズ中もクエリを出せて、SDV を記録できる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.msg(11, pg_temp.k('q1'), 'answer', '架空の回答です。原資料どおりです。');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.msg(11, pg_temp.k('q1'), 'close', '架空の確認', 'resolved');
SELECT pg_temp.ok((SELECT status FROM queries WHERE study_id = 11 AND id = pg_temp.k('q1')) = 'closed', '⑨ フリーズ中もクエリに回答し、閉じられる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('g_a4', sig_sign(11, 'subject', pg_temp.k('a4'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ok(pg_temp.k('g_a4') IS NOT NULL, '⑨ フリーズ中も署名できる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT lock_release_request(11, pg_temp.k('fz'), '架空の理由')$$, '55000', '⑨ フリーズの解除に申請はない');
SELECT pg_temp.fails($$SELECT lock_release(11, pg_temp.k('fz'), 'x')$$, '23514', '⑨ 解除には理由（2 文字以上）が要る');
SELECT lock_release(11, pg_temp.k('fz'), '架空の確認終了');
SELECT pg_temp.ok((SELECT released_by = pg_temp.uid('s.dm') AND release_reason = '架空の確認終了' FROM data_locks WHERE id = pg_temp.k('fz'))
                  AND pg_temp.audits(11, 'data.unfreeze') = 1,
                  '⑨ フリーズは理由だけで解除でき、解除した人・理由・監査証跡 data.unfreeze が残る');
SELECT pg_temp.fails($$SELECT lock_release(11, pg_temp.k('fz'), '架空の理由')$$, '55000', '⑨ 解除済みは解除できない', 'LOCK_NOT_ACTIVE%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a4'), 'VS'), 'VS', 'SYSBP', '150');
SELECT pg_temp.ok((pg_temp.sig(pg_temp.k('g_a4'))).invalidated_at IS NOT NULL, '⑨ 解除すると値を変えられる（署名は無効になる）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑩ ロック: 未解決クエリがあればかけない。値・Visit・症例・クエリ・SDV・署名を拒否。解除は別の人の承認
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.mon');
INSERT INTO k VALUES ('q2', pg_temp.raise(11, 2, 'monitor', pg_temp.f(11, pg_temp.k('a5'), 'DM'), 'DM', 'SEX'));
INSERT INTO k VALUES ('n_a5', sdv_record(11, pg_temp.f(11, pg_temp.k('a5'), 'DM')));
INSERT INTO k SELECT 'sdv_a5', id FROM sdv_records WHERE study_id = 11 AND item_data_id = pg_temp.d(11, pg_temp.k('a5'), 'DM', 'SEX');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'subject', pg_temp.k('a5'), 'lock', '架空のデータ固定')$$, '55000',
                     '⑩ 未解決（open）のクエリがあればロックできない（決定 8）', 'OPEN_QUERIES%1 件%');
INSERT INTO k VALUES ('fz5', lock_apply(11, 'subject', pg_temp.k('a5'), 'freeze', '架空のフリーズ'));
SELECT pg_temp.ok(pg_temp.k('fz5') IS NOT NULL, '⑩ フリーズは未解決のクエリがあってもかけられる');
SELECT pg_temp.fails($$SELECT subject_transfer(11, pg_temp.k('a5'), (SELECT study_site_id FROM subjects WHERE id = pg_temp.k('a5')),
                                              pg_temp.ss(11, '02'), '架空の転院（フリーズ中）')$$, '55000',
                     '⑩ フリーズ中の症例は施設を移せない（DS-05 4.1）', 'FORM_FROZEN%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.msg(11, pg_temp.k('q2'), 'answer', '架空の回答です。');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT lock_apply(11, 'subject', pg_temp.k('a5'), 'lock', '架空のデータ固定')$$, '55000',
                     '⑩ 回答済み（answered）も未解決', 'OPEN_QUERIES%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.msg(11, pg_temp.k('q2'), 'close', '架空の確認', 'resolved');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('lk5', lock_apply(11, 'subject', pg_temp.k('a5'), 'lock', '架空のデータ固定'));
SELECT pg_temp.ok(edc_lock_level(11, pg_temp.k('a5'), pg_temp.f(11, pg_temp.k('a5'), 'DM')) = 'lock'
                  AND (SELECT count(*) FROM data_locks WHERE study_id = 11 AND subject_id = pg_temp.k('a5') AND released_at IS NULL) = 2
                  AND pg_temp.audits(11, 'data.lock') = 1,
                  '⑩ クエリが閉じればロックでき、フリーズの上にロックが重なる。監査証跡 data.lock');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a5'), 'DM'), 'DM', 'SEX', 'F')$$, '55000', '⑩ ロック中は値を変えられない', 'FORM_LOCKED%');
SELECT pg_temp.fails($$SELECT pg_temp.ev(11, pg_temp.k('a5'), 'AELOG')$$, '55000', '⑩ ロック中は Visit を開けない', 'FORM_LOCKED%');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() WHERE study_id = 11 AND id = pg_temp.k('a5')$$, '55000',
                     '⑩ ロック中は症例の状態を変えられない', 'FORM_LOCKED%');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a2'), 'DM'), 'DM', 'BRTHDAT', '1971-01-01');
SELECT pg_temp.ok((SELECT value = '1971-01-01' FROM item_data WHERE study_id = 11 AND id = pg_temp.d(11, pg_temp.k('a2'), 'DM', 'BRTHDAT')),
                  '⑩ ほかの症例は変えられる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.fails($$SELECT pg_temp.raise(11, 3, 'monitor', pg_temp.f(11, pg_temp.k('a5'), 'VS'), 'VS', 'SYSBP')$$, '55000', '⑩ ロック中はクエリを出せない', 'FORM_LOCKED%');
SELECT pg_temp.fails($$SELECT sdv_record(11, pg_temp.f(11, pg_temp.k('a5'), 'VS'))$$, '55000', '⑩ ロック中は SDV を記録できない', 'FORM_LOCKED%');
SELECT pg_temp.fails($$SELECT sdv_revoke(11, pg_temp.k('sdv_a5'), '架空の取り消し')$$, '55000', '⑩ ロック中は SDV を取り消せない', 'FORM_LOCKED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a5'), pg_temp.reauth('s.inv'))$$, '55000', '⑩ ロック中は署名できない', 'FORM_LOCKED%');
COMMIT;
-- フォームのロックは症例単位の署名も止める
BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('lk4', lock_apply(11, 'form', pg_temp.f(11, pg_temp.k('a4'), 'DM'), 'lock', '架空のフォーム固定'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('a4'), pg_temp.reauth('s.inv'))$$, '55000',
                     '⑩ ロック中のフォームがある症例には症例単位で署名できない', 'FORM_LOCKED%フォーム%');
COMMIT;
-- 解除: 申請 → 別の人の承認・却下
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT lock_release(11, pg_temp.k('lk5'), '架空の理由')$$, '55000', '⑩ ロックは理由だけでは解除できない', 'UNLOCK_APPROVAL_REQUIRED%');
INSERT INTO k VALUES ('rq1', lock_release_request(11, pg_temp.k('lk5'), '架空の訂正が必要なため'));
SELECT pg_temp.fails($$SELECT lock_release_request(11, pg_temp.k('lk5'), '架空の理由')$$, '55000', '⑩ 承認待ちの申請は 1 件だけ', 'UNLOCK_REQUEST_PENDING%');
SELECT pg_temp.fails($$SELECT lock_release_decide(11, pg_temp.k('rq1'), true, '架空の承認')$$, '42501', '⑩ form.unlock_approve がなければ承認できない', '%form.unlock_approve%');
SELECT pg_temp.ok(pg_temp.audits(11, 'data.unlock_request') = 1, '⑩ 監査証跡 data.unlock_request');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm2');
SELECT pg_temp.fails($$SELECT lock_release_decide(11, pg_temp.k('rq1'), false, 'x')$$, '23514', '⑩ 承認・却下にはコメントが要る');
SELECT lock_release_decide(11, pg_temp.k('rq1'), false, '架空: 訂正の必要はない');
SELECT pg_temp.ok((SELECT decision = 'reject' AND decided_by = pg_temp.uid('s.dm2') FROM data_lock_releases WHERE id = pg_temp.k('rq1'))
                  AND edc_lock_level(11, pg_temp.k('a5'), NULL) = 'lock' AND pg_temp.audits(11, 'data.unlock_reject') = 1,
                  '⑩ 却下するとロックのまま。却下した人と監査証跡 data.unlock_reject が残る');
SELECT pg_temp.fails($$SELECT lock_release_decide(11, pg_temp.k('rq1'), true, '架空の承認')$$, '55000', '⑩ 決定済みの申請は決め直せない');
INSERT INTO k VALUES ('rq2', lock_release_request(11, pg_temp.k('lk5'), '架空の再申請'));
SELECT pg_temp.fails($$SELECT lock_release_decide(11, pg_temp.k('rq2'), true, '架空の承認')$$, '42501', '⑩ 申請者本人は承認できない', '%本人%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon', 'mcp');
SELECT pg_temp.fails($$SELECT lock_release_decide(11, pg_temp.k('rq2'), true, '架空の承認')$$, '42501', '⑩ MCP からは承認できない', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.qa');
SELECT lock_release_decide(11, pg_temp.k('rq2'), true, '架空の承認: 訂正を認める');
SELECT pg_temp.ok((SELECT released_by = pg_temp.uid('s.qa') AND release_reason = '架空の再申請' FROM data_locks WHERE id = pg_temp.k('lk5'))
                  AND edc_lock_level(11, pg_temp.k('a5'), NULL) = 'freeze' AND pg_temp.audits(11, 'data.unlock_approve') = 1,
                  '⑩ 別の人が承認するとロックが外れ、フリーズは残る（承認した人・監査証跡 data.unlock_approve）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a5'), 'DM'), 'DM', 'SEX', 'F')$$, '55000', '⑩ フリーズが残っていれば値は変えられない', 'FORM_FROZEN%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT lock_release(11, pg_temp.k('fz5'), '架空のフリーズ解除');
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('a5'), 'DM'), 'DM', 'SEX', 'F');
SELECT pg_temp.ok((SELECT value = 'F' FROM item_data WHERE study_id = 11 AND id = pg_temp.d(11, pg_temp.k('a5'), 'DM', 'SEX')), '⑩ すべて外れると値を変えられる');
COMMIT;
-- Visit を閉じて戻す（DS-05 7.1）もフリーズ・ロック中はできない（event_instances_lock_guard が閉じる関数の削除も見る）
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('a5ae', pg_temp.ev(11, pg_temp.k('a5'), 'AELOG'));
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('fz5b', lock_apply(11, 'subject', pg_temp.k('a5'), 'freeze', '架空の閉じる前のフリーズ'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT event_instance_close(11, pg_temp.k('a5ae'))$$, '55000',
                     '⑩ フリーズ中はフォームのない Visit も閉じて戻せない（DS-05 7.1）', 'FORM_FROZEN%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT lock_release(11, pg_temp.k('fz5b'), '架空のフリーズ解除');
SELECT pg_temp.ctx('s.crc');
SELECT event_instance_close(11, pg_temp.k('a5ae'));
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM event_instances WHERE study_id = 11 AND id = pg_temp.k('a5ae')),
                  '⑩ フリーズが外れれば閉じて戻せる');
COMMIT;
-- 試験の単位（試験 12）
BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('st12f', lock_apply(12, 'study', NULL, 'freeze', '架空の中間解析のためのフリーズ'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.fails($$SELECT pg_temp.case(12, '01')$$, '55000', '⑩ 試験のフリーズ中は症例を登録できない', 'FORM_FROZEN%');
SELECT pg_temp.fails($$SELECT pg_temp.setv(12, pg_temp.f(12, pg_temp.k('b1'), 'VS'), 'VS', 'SYSBP', '111')$$, '55000', '⑩ 試験のフリーズはすべての症例に効く', 'FORM_FROZEN%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
INSERT INTO k VALUES ('q3', pg_temp.raise(12, 3, 'monitor', pg_temp.f(12, pg_temp.k('b1'), 'VS'), 'VS', 'DIABP'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$SELECT lock_apply(12, 'study', NULL, 'lock', '架空のデータ固定')$$, '55000', '⑩ 試験に未解決のクエリがあれば試験をロックできない', 'OPEN_QUERIES%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.msg(12, pg_temp.k('q3'), 'cancel', '架空の取り消し');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('st12l', lock_apply(12, 'study', NULL, 'lock', '架空のデータ固定'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.fails($$SELECT pg_temp.raise(12, 4, 'monitor', pg_temp.f(12, pg_temp.k('b1'), 'VS'), 'VS', 'DIABP')$$, '55000', '⑩ 試験のロック中はクエリを出せない', 'FORM_LOCKED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('rq3', lock_release_request(12, pg_temp.k('st12l'), '架空のデータ固定の取り消し'));
SELECT pg_temp.ctx('s.qa');
SELECT lock_release_decide(12, pg_temp.k('rq3'), true, '架空の承認');
SELECT pg_temp.ctx('s.dm');
SELECT lock_release(12, pg_temp.k('st12f'), '架空のフリーズ解除');
SELECT pg_temp.ok(edc_lock_level(12, pg_temp.k('b1'), NULL) IS NULL, '⑩ 試験の単位も同じ流れで解除できる');
COMMIT;
RESET ROLE;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.fails($$UPDATE data_locks SET reason = '架空の書き換え' WHERE id = pg_temp.k('lk5')$$, '42501', '⑩ フリーズ・ロックの記録は書き換えられない', '%ほかは変えられません%');
SELECT pg_temp.fails($$UPDATE data_locks SET released_at = now(), released_by = 1, release_reason = '架空' WHERE id = pg_temp.k('lk5')$$, '42501',
                     '⑩ 解除は 1 回だけ', '%記録済み%');
SELECT pg_temp.fails($$UPDATE data_lock_releases SET decided_by = pg_temp.uid('s.qa') WHERE id = pg_temp.k('rq1')$$, '42501', '⑩ 決定は書き換えられない', '%記録済み%');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$INSERT INTO data_lock_releases (study_id, lock_id, request_reason, requested_by, request_id, decided_at, decision, decide_comment,
                                                       decided_by, decide_request_id)
                       VALUES (11, pg_temp.k('lk5'), '架空の理由', pg_temp.uid('s.qa'), 'req_' || repeat('0', 26), now(), 'approve', '架空の承認',
                               pg_temp.uid('s.qa'), 'req_' || repeat('0', 26))$$, '23514', '⑩ 申請者と承認者が同じ記録は表の制約でも拒否する');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑪ 緊急キーオープンの署名（DS-09 の関数の置き換え）。試験 9 の施設 01 の割付済み症例
-- ---------------------------------------------------------------------
RESET ROLE;
INSERT INTO k SELECT 'u1', a.subject_id FROM allocations a JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
  JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
 WHERE a.study_id = 9 AND ss.site_code = '01' ORDER BY a.seq LIMIT 1;
SELECT pg_temp.newsess('r.inv');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'rand_emergency_unblind'
                                 AND pg_get_function_identity_arguments(oid) LIKE '%timestamp%'),
                  '⑪ 再認証の日時を受け取る旧版の関数は残っていない');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('r.inv');
INSERT INTO k VALUES ('ru', pg_temp.reauth('r.inv', 'id_password'));
COMMIT;
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('r.inv');
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('u1'), '架空の重篤な有害事象のため', 0)$$, '42501',
                     '⑪ 再認証の記録がなければ開示しない', 'REAUTH_REQUIRED%');
INSERT INTO kt SELECT 'arm', u.out_arm FROM rand_emergency_unblind(9, pg_temp.k('u1'), '架空の重篤な有害事象のため', pg_temp.k('ru')) u;
SELECT pg_temp.fails($$SELECT rand_emergency_unblind(9, pg_temp.k('u1'), '架空の重篤な有害事象のため', pg_temp.k('ru'))$$, '42501',
                     '⑪ 同じ再認証で 2 回は開示しない', 'REAUTH_REQUIRED%');
SELECT pg_temp.ok((SELECT count(*) FROM signatures WHERE study_id = 9 AND meaning = 'emergency_unblind') >= 1,
                  '⑪ 非盲検の接続から緊急キーオープンの署名が読める');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT v FROM kt WHERE name = 'arm')
                  = (SELECT x.arm FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                      WHERE a.study_id = 9 AND a.subject_id = pg_temp.k('u1')),
                  '⑪ 再認証の記録で開示でき、群が返る');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(g.target_type = 'unblinding_event' AND g.signer_id = pg_temp.uid('r.inv')
                                               AND g.reauth_id = pg_temp.k('ru') AND g.reauth_kind = 'id_password'
                                               AND g.target_ref = (SELECT allocation_no FROM allocations WHERE study_id = 9 AND subject_id = pg_temp.k('u1'))
                                               AND g.content_sha256 = sig_content_sha256(9, 'unblinding_event', g.target_id)
                                               AND u.reauth_at = r.verified_at AND u.subject_id = pg_temp.k('u1'))
                     FROM signatures g JOIN unblinding_events u ON u.study_id = g.study_id AND u.id = g.target_id
                     JOIN signature_reauths r ON r.id = g.reauth_id
                    WHERE g.study_id = 9 AND g.meaning = 'emergency_unblind'),
                  '⑪ 署名（意味 = 緊急キーオープン）が残り、開示の記録の再認証日時は再認証の記録と同じ。署名を使わない試験でも残る');
SELECT pg_temp.ok((SELECT new_value ->> 'reauth_id' = pg_temp.k('ru')::text FROM audit_events
                    WHERE study_id = 9 AND action = 'subject.emergency_unblind' ORDER BY seq DESC LIMIT 1)
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 9 AND action = 'signature.sign') = 1,
                  '⑪ 監査証跡に開示（再認証の記録の ID）と署名が残る');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑫ 状態の一覧（form_states）。ロック > フリーズ > 署名済み > SDV 済み > クエリあり > 入力完了 > 入力中 > 未入力
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('fz2', lock_apply(11, 'form', pg_temp.f(11, pg_temp.k('a2'), 'VS'), 'freeze', '架空のフリーズ'));
SELECT pg_temp.ctx('s.mon');
SELECT sdv_record(12, pg_temp.f(12, pg_temp.k('b1'), 'VS'));
INSERT INTO k VALUES ('q5', pg_temp.raise(12, 5, 'monitor', pg_temp.f(12, pg_temp.k('b1'), 'DM'), 'DM', 'SEX'));
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('c2', pg_temp.case(13, '01', false));
SELECT pg_temp.ctx('s.inv2');
INSERT INTO k VALUES ('a3ae', pg_temp.fi(11, pg_temp.ev(11, pg_temp.k('a3'), 'AELOG'), 'AE'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.ok((pg_temp.fs(11, pg_temp.k('a4'), 'DM')).display_status = 'locked', '⑫ ロック中のフォーム → locked');
SELECT pg_temp.ok((pg_temp.fs(11, pg_temp.k('a2'), 'VS')).display_status = 'frozen', '⑫ フリーズ中のフォーム → frozen');
SELECT pg_temp.ok((pg_temp.fs(11, pg_temp.k('a1'), 'DM')).display_status = 'signed' AND (pg_temp.fs(11, pg_temp.k('a1'), 'DM')).signature_status = 'signed',
                  '⑫ 症例単位の署名が有効な症例のフォーム → signed');
SELECT pg_temp.ok((pg_temp.fs(12, pg_temp.k('b1'), 'VS')).display_status = 'sdv_done' AND (pg_temp.fs(12, pg_temp.k('b1'), 'VS')).signature_status = 'not_required',
                  '⑫ 署名の対象外で SDV がすべて済み → sdv_done');
SELECT pg_temp.ok((pg_temp.fs(12, pg_temp.k('b1'), 'DM')).display_status = 'query_open' AND (pg_temp.fs(12, pg_temp.k('b1'), 'DM')).open_queries = 1,
                  '⑫ 未解決のクエリがある → query_open');
SELECT pg_temp.ok((pg_temp.fs(11, pg_temp.k('a3'), 'DM')).display_status = 'complete' AND (pg_temp.fs(11, pg_temp.k('a3'), 'DM')).signature_status = 'unsigned',
                  '⑫ 入力完了で署名・SDV が済んでいない → complete（署名は unsigned）');
SELECT pg_temp.ok((pg_temp.fs(13, pg_temp.k('c2'), 'VS')).display_status = 'in_progress', '⑫ 値があり入力完了でない → in_progress');
SELECT pg_temp.ok((SELECT display_status FROM form_states WHERE study_id = 11 AND form_instance_id = pg_temp.k('a3ae')) = 'not_started',
                  '⑫ 値のないフォーム → not_started');
SELECT pg_temp.ok((pg_temp.fs(11, pg_temp.k('a4'), 'VS')).signature_status = 'invalidated' AND (pg_temp.fs(11, pg_temp.k('a4'), 'VS')).lock_level IS NULL,
                  '⑫ 署名が無効になった症例 → invalidated（要再署名）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ テスト症例の削除で署名・SDV・フリーズとロック・解除の申請も消える
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('t1', pg_temp.case(11, '01', true, 'TEST-001'));
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('t1sig', sig_sign(11, 'subject', pg_temp.k('t1'), pg_temp.reauth('s.inv')));
SELECT pg_temp.ctx('s.mon');
SELECT pg_temp.ok(sdv_record(11, pg_temp.f(11, pg_temp.k('t1'), 'DM')) = 2
                  AND NOT edc_sdv_full_subject(11, pg_temp.k('t1'), 100) AND edc_sdv_full_subject(11, pg_temp.k('a5'), 100),
                  '⑬ テスト症例は「最初の n 例」に数えない');
SELECT pg_temp.ctx('s.dm');
INSERT INTO k VALUES ('t1lk', lock_apply(11, 'subject', pg_temp.k('t1'), 'lock', '架空のテスト'));
SELECT lock_release_request(11, pg_temp.k('t1lk'), '架空のテストの解除');
-- 試験の単位のフリーズはテスト症例の削除では消えない。Visit の削除のロックの守りは閉じて戻す関数だけに効く（DS-05 7.1）
INSERT INTO k VALUES ('st11f', lock_apply(11, 'study', NULL, 'freeze', '架空の試験のフリーズ（テスト症例の削除の確かめ）'));
SELECT pg_temp.ok(uat_purge_test_subjects(11) = 1, '⑬ テスト症例を削除できる（症例のロック中・試験のフリーズ中でも）');
SELECT lock_release(11, pg_temp.k('st11f'), '架空の試験のフリーズの解除');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM signatures WHERE study_id = 11 AND subject_id = pg_temp.k('t1'))
                  AND NOT EXISTS (SELECT 1 FROM sdv_records WHERE study_id = 11 AND subject_id = pg_temp.k('t1'))
                  AND NOT EXISTS (SELECT 1 FROM data_locks WHERE study_id = 11 AND subject_id = pg_temp.k('t1'))
                  AND NOT EXISTS (SELECT 1 FROM data_lock_releases WHERE study_id = 11 AND subject_id = pg_temp.k('t1'))
                  AND EXISTS (SELECT 1 FROM signatures WHERE study_id = 11 AND subject_id = pg_temp.k('a1')),
                  '⑬ 署名・SDV・フリーズとロック・解除の申請も消え、本番の症例の記録は残る');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑭ まとめての署名（決定 11、2026-12-09）: 1 回の再認証で選んだ対象に署名する。1 件でも満たさなければ何も署名しない
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('m1', pg_temp.case(11, '01'));
INSERT INTO k VALUES ('m2', pg_temp.case(11, '01'));
INSERT INTO k VALUES ('m3', pg_temp.case(11, '01', false));   -- VS が入力中
INSERT INTO k VALUES ('m5', pg_temp.case(11, '01'));
INSERT INTO k VALUES ('m6', pg_temp.case(11, '01'));
SELECT pg_temp.ctx('s.inv2');
INSERT INTO k VALUES ('m4', pg_temp.case(11, '02'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('rb1', pg_temp.reauth('s.inv'));
INSERT INTO k VALUES ('mg5', sig_sign(11, 'subject', pg_temp.k('m5'), pg_temp.reauth('s.inv')));
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m1'), pg_temp.k('m3')], pg_temp.k('rb1'))$$, '55000',
                     '⑭ 入力完了でない症例が 1 例でもあれば、まとめての署名は何も署名しない', 'SIGNATURE_TARGET_INCOMPLETE%');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m1'), pg_temp.k('m4')], pg_temp.k('rb1'))$$, '42501',
                     '⑭ 別の施設の症例を含めば署名しない', '%form.sign%');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m1'), pg_temp.k('m5')], pg_temp.k('rb1'))$$, '55000',
                     '⑭ 有効な署名がある症例を含めば署名しない', 'ALREADY_SIGNED%');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[]::bigint[], pg_temp.k('rb1'))$$, '23514', '⑭ 対象が 0 件なら署名しない');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m1'), pg_temp.k('m1')], pg_temp.k('rb1'))$$, '23514',
                     '⑭ 同じ対象を重ねて指定できない');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m1'), NULL], pg_temp.k('rb1'))$$, '23514', '⑭ 空の対象は指定できない');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', (SELECT array_agg(g::bigint) FROM generate_series(1, 101) g), pg_temp.k('rb1'))$$, '23514',
                     '⑭ 101 件以上はまとめて署名しない');
SELECT pg_temp.ok((SELECT consumed_at IS NULL FROM signature_reauths WHERE id = pg_temp.k('rb1'))
                  AND NOT EXISTS (SELECT 1 FROM signatures WHERE study_id = 11 AND subject_id IN (pg_temp.k('m1'), pg_temp.k('m2'))),
                  '⑭ 署名しなかったときは何も残らず、再認証の記録も使われない');
INSERT INTO k SELECT 'mb' || o, x FROM unnest(sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m2'), pg_temp.k('m1')], pg_temp.k('rb1')))
                                       WITH ORDINALITY u(x, o);
SELECT pg_temp.ok((SELECT count(*) = 2 AND count(DISTINCT reauth_id) = 1 AND bool_and(reauth_id = pg_temp.k('rb1'))
                          AND bool_and(content_sha256 = sig_content_sha256(11, 'subject', target_id))
                          AND bool_and(signer_id = pg_temp.uid('s.inv') AND meaning = 'responsibility' AND reauth_kind = 'password'
                                       AND invalidated_at IS NULL)
                     FROM signatures WHERE id IN (pg_temp.k('mb1'), pg_temp.k('mb2'))),
                  '⑭ 1 回の再認証で 2 例に署名し、症例ごとに内容のハッシュ・署名者・意味・再認証が残る');
SELECT pg_temp.ok((SELECT target_id FROM signatures WHERE id = pg_temp.k('mb1')) = least(pg_temp.k('m1'), pg_temp.k('m2')),
                  '⑭ 症例の順に確かめて署名する（ロックの順をそろえる）');
SELECT pg_temp.ok((SELECT consumed_at IS NOT NULL FROM signature_reauths WHERE id = pg_temp.k('rb1')), '⑭ 再認証の記録は 1 回で消費される');
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and((new_value ->> 'batch_size')::int = 2) FROM audit_events
                    WHERE study_id = 11 AND action = 'signature.sign'
                      AND (new_value ->> 'signature_id')::bigint IN (pg_temp.k('mb1'), pg_temp.k('mb2'))),
                  '⑭ 監査証跡 signature.sign は症例ごとに残り、まとめた件数が入る');
SELECT pg_temp.ok((SELECT NOT (new_value ? 'batch_size') FROM audit_events WHERE study_id = 11 AND action = 'signature.sign'
                    AND (new_value ->> 'signature_id')::bigint = pg_temp.k('mg5')),
                  '⑭ 1 件の署名の監査証跡には件数を書かない');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m6')], pg_temp.k('rb1'))$$, '42501',
                     '⑭ 使った再認証でもう一度まとめて署名できない', 'REAUTH_REQUIRED%');
SELECT pg_temp.fails($$SELECT sig_sign(11, 'subject', pg_temp.k('m6'), pg_temp.k('rb1'))$$, '42501',
                     '⑭ まとめての署名に使った再認証は 1 件の署名にも使えない', 'REAUTH_REQUIRED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
SELECT pg_temp.setv(11, pg_temp.f(11, pg_temp.k('m1'), 'VS'), 'VS', 'SYSBP', '131');
SELECT pg_temp.ok((pg_temp.sig(pg_temp.k('mb1'))).invalidated_at IS NOT NULL AND (pg_temp.sig(pg_temp.k('mb2'))).invalidated_at IS NULL,
                  '⑭ まとめて署名した後も、値の変更はその症例の署名だけを無効にする');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM sig_verify(11) v WHERE v.signature_id IN (pg_temp.k('mb1'), pg_temp.k('mb2'), pg_temp.k('mg5'))),
                  '⑭ まとめて署名した記録も、今の内容と一致する（sig_verify）');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m6')], 0)$$, '42501',
                     '⑭ form.sign がなければまとめて署名できない', '%form.sign%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv', 'mcp');
SELECT pg_temp.fails($$SELECT sig_sign_batch(11, 'subject', ARRAY[pg_temp.k('m6')], 0)$$, '42501', '⑭ MCP からはまとめて署名できない', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('n1', pg_temp.case(12, '01'));
INSERT INTO k VALUES ('n1ae', pg_temp.ae(12, pg_temp.k('n1'), ARRAY['架空の頭痛,N']));
INSERT INTO k VALUES ('n2', pg_temp.case(12, '01'));
INSERT INTO k VALUES ('n2ae', pg_temp.ae(12, pg_temp.k('n2'), ARRAY['架空の倦怠感,N']));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
SELECT pg_temp.fails($$SELECT sig_sign_batch(12, 'form_instance', ARRAY[pg_temp.k('n1ae'), pg_temp.f(12, pg_temp.k('n2'), 'DM')], pg_temp.reauth('s.inv'))$$,
                     '55000', '⑭ フォーム単位の試験で forms にないフォームを含めば署名しない', 'SIGNATURE_NOT_APPLICABLE%');
SELECT pg_temp.fails($$SELECT sig_sign_batch(12, 'subject', ARRAY[pg_temp.k('n1')], pg_temp.reauth('s.inv'))$$, '55000',
                     '⑭ フォーム単位の試験では症例にまとめて署名しない', 'SIGNATURE_NOT_APPLICABLE%');
INSERT INTO kt VALUES ('nb', cardinality(sig_sign_batch(12, 'form_instance', ARRAY[pg_temp.k('n2ae'), pg_temp.k('n1ae')], pg_temp.reauth('s.inv'))));
SELECT pg_temp.ok((SELECT v FROM kt WHERE name = 'nb') = '2'
                  AND (SELECT count(*) FROM signatures WHERE study_id = 12 AND target_type = 'form_instance' AND invalidated_at IS NULL
                         AND target_id IN (pg_temp.k('n1ae'), pg_temp.k('n2ae'))) = 2,
                  '⑭ フォーム単位の試験では、選んだフォームにまとめて署名できる（関数の書いた行は次の文で確かめる）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑮ 症例の日付（DS-05 4.2）: 状態が変わらず治療終了日だけが変わっても、症例の署名は無効になる。
--    完了（画面で）の症例の治療終了のフォームの入力完了を取り消すと、状態は完了のまま治療終了日が消える。
--    フォームの入力完了の取り消しは値を変えないので、症例の行の変化で無効にする。試験 13（⑧ で署名を有効にした）の
--    治療終了日を、このテストだけ DM の BRTHDAT に割り当てる（spec の検査では使わない割り当て）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.uat_spec(13, pg_temp.spec('EX-013', '{"signatures": {"enabled": true}, "sdv": {"enabled": true},
                                                     "subjects": {"treatment_end": "DM.BRTHDAT"}}'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
INSERT INTO k VALUES ('c3', pg_temp.case(13, '01'));
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() WHERE study_id = 13 AND id = pg_temp.k('c3');
SELECT set_config('app.reason', '架空: 治療終了日を入れる', true);
UPDATE item_data SET value = pg_temp.today()::text, value_date_lo = pg_temp.today(), value_date_hi = pg_temp.today()
 WHERE study_id = 13 AND form_instance_id = pg_temp.f(13, pg_temp.k('c3'), 'DM') AND item_oid = 'BRTHDAT';
SELECT set_config('app.reason', '', true);
SELECT pg_temp.ok((SELECT status = 'treatment_ended' AND treatment_ended_on = pg_temp.today() FROM subjects WHERE study_id = 13 AND id = pg_temp.k('c3')),
                  '⑮ 準備: 入力完了のフォームの値で治療終了（観察中）になる');
UPDATE subjects SET status = 'completed', ended_on = pg_temp.today() WHERE study_id = 13 AND id = pg_temp.k('c3');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.inv');
INSERT INTO k VALUES ('c3sig', sig_sign(13, 'subject', pg_temp.k('c3'), pg_temp.reauth('s.inv')));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('s.crc');
UPDATE form_instances SET entry_status = 'in_progress' WHERE study_id = 13 AND id = pg_temp.f(13, pg_temp.k('c3'), 'DM');
SELECT pg_temp.ok((SELECT status = 'completed' AND treatment_ended_on IS NULL FROM subjects WHERE study_id = 13 AND id = pg_temp.k('c3'))
                  AND (SELECT invalidated_at IS NOT NULL AND invalidated_reason LIKE '症例の状態・日付の変更（completed → completed）'
                         FROM signatures WHERE id = pg_temp.k('c3sig')),
                  '⑮ 完了のまま治療終了日だけが消えても、症例の署名は無効になる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑯ キーオープン（DS-09 決定 21・8.1）: 試験単位のロックの間に申請（署名）→ 別の人が承認（署名）。取り消せない。
--    試験 9（割付済み）と試験 13（割付なし）。k.dm・k.dm2 = 申請（rand.key_open_request・form.lock）、
--    k.lead = 承認（rand.key_open_approve・form.unlock_approve）、k.nop = 権限なし
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO users (login, email, name_ja, name_en, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'Fictional ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['k.dm', 'k.dm2', 'k.lead', 'k.nop']) AS l;
INSERT INTO roles (study_id, code, name_ja, permissions, blinded)
SELECT s, r.code, r.name, r.perms, true
  FROM unnest(ARRAY[9, 13]) s
 CROSS JOIN (VALUES ('K_DM', '架空 キーオープンの申請', '{study.read,form.lock,rand.key_open_request}'::text[]),
                    ('K_LEAD', '架空 キーオープンの承認', '{study.read,form.unlock_approve,rand.key_open_approve}'),
                    ('K_NOP', '架空 閲覧', '{study.read}')) r(code, name, perms);
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), s, NULL, (SELECT r.id FROM roles r WHERE r.study_id = s AND r.code = v.r), 1
  FROM unnest(ARRAY[9, 13]) s
 CROSS JOIN (VALUES ('k.dm', 'K_DM'), ('k.dm2', 'K_DM'), ('k.lead', 'K_LEAD'), ('k.nop', 'K_NOP')) v(u, r);
COMMIT;
RESET ROLE;
SELECT pg_temp.newsess(l) FROM unnest(ARRAY['k.dm', 'k.dm2', 'k.lead', 'k.nop']) l;
SET ROLE edc_app;

BEGIN;
SELECT pg_temp.ctx('k.dm');
INSERT INTO k VALUES ('kr0', pg_temp.reauth('k.dm', 'id_password'));
SELECT pg_temp.fails($$SELECT key_open_request(9, '架空の最終解析のため', pg_temp.k('kr0'))$$, '55000',
                     '⑯ 試験単位のロックがなければ申請できない', 'KEY_OPEN_NOT_LOCKED%');
SELECT pg_temp.fails($$SELECT key_open_request(13, '架空の最終解析のため', pg_temp.k('kr0'))$$, '55000',
                     '⑯ 割付のない試験は申請できない', 'KEY_OPEN_NO_ALLOCATIONS%');
SELECT pg_temp.fails($$SELECT key_open_request(9, ' 架', pg_temp.k('kr0'))$$, '23514', '⑯ 理由は 2 文字以上', '%理由%');
SELECT pg_temp.fails($$SELECT key_open_request(9, repeat('架', 1001), pg_temp.k('kr0'))$$, '23514', '⑯ 理由は 1000 文字まで', '%理由%');
SELECT pg_temp.ctx('k.dm', 'mcp');
SELECT pg_temp.fails($$SELECT key_open_request(9, '架空の最終解析のため', pg_temp.k('kr0'))$$, '42501', '⑯ 申請は画面だけ（MCP からはできない）', '%画面だけ%');
SELECT pg_temp.ctx('k.nop');
SELECT pg_temp.fails($$SELECT key_open_request(9, '架空の最終解析のため', pg_temp.k('kr0'))$$, '42501',
                     '⑯ rand.key_open_request がなければ申請できない', '%rand.key_open_request%');
SELECT pg_temp.ctx('k.dm');
INSERT INTO k VALUES ('kl1', lock_apply(9, 'study', NULL, 'lock', '架空のデータベースの固定'));
SELECT pg_temp.fails($$SELECT key_open_request(9, '架空の最終解析のため', 0)$$, '42501', '⑯ 署名の再認証がなければ申請できない', 'REAUTH_REQUIRED%');
INSERT INTO k VALUES ('ko1', key_open_request(9, '架空の最終解析のため', pg_temp.k('kr0')));
SELECT pg_temp.ok((SELECT status = 'pending' AND lock_id = pg_temp.k('kl1') AND requested_by = pg_temp.uid('k.dm')
                          AND request_reason = '架空の最終解析のため' AND decided_at IS NULL FROM key_opens WHERE id = pg_temp.k('ko1'))
                  AND (SELECT consumed_at IS NOT NULL FROM signature_reauths WHERE id = pg_temp.k('kr0')),
                  '⑯ ロックの間に申請でき、申請のときのロックを記録し、再認証を使う');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(g.meaning = 'key_open_request' AND g.signer_id = pg_temp.uid('k.dm')
                                               AND g.signer_name = '架空 k.dm (Fictional k.dm)' AND g.reauth_id = pg_temp.k('kr0')
                                               AND g.reauth_kind = 'id_password'
                                               AND g.content_sha256 = sha256(convert_to(key_open_content(9, pg_temp.k('ko1'))::text, 'UTF8')))
                     FROM key_open_signatures g WHERE g.key_open_id = pg_temp.k('ko1'))
                  AND (SELECT c ->> 'study' = 'EX-009' AND c ->> 'reason' = '架空の最終解析のため' AND (c ->> 'lock_id')::bigint = pg_temp.k('kl1')
                              AND c ->> 'requested_by' = 'k.dm'
                         FROM key_open_content(9, pg_temp.k('ko1')) c),
                  '⑯ 申請の署名（意味・氏名・再認証）が残り、内容は申請の変わらない部分（試験・ロック・理由・申請者・日時）の SHA-256');
SELECT pg_temp.ok((SELECT e.reason = '架空の最終解析のため' AND (e.new_value ->> 'lock_id')::bigint = pg_temp.k('kl1')
                          AND e.new_value ->> 'meaning' = 'key_open_request' AND e.target_type = 'key_open' AND e.target_id = pg_temp.k('ko1')
                     FROM audit_events e WHERE e.study_id = 9 AND e.action = 'study.key_open_request'),
                  '⑯ 監査証跡 study.key_open_request に理由・ロック・署名の意味が残る');
INSERT INTO k VALUES ('kr1', pg_temp.reauth('k.dm'));
SELECT pg_temp.fails($$SELECT key_open_request(9, '架空の二重の申請', pg_temp.k('kr1'))$$, '55000', '⑯ 承認待ちがあれば申請できない', 'KEY_OPEN_PENDING%');
SELECT pg_temp.ok((SELECT consumed_at IS NULL FROM signature_reauths WHERE id = pg_temp.k('kr1')), '⑯ 申請できなかったときは再認証を使わない');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko1'), true, '架空の承認', pg_temp.k('kr1'))$$, '42501',
                     '⑯ 申請者は rand.key_open_approve がなければ承認できない', '%rand.key_open_approve%');
COMMIT;

-- 承認・却下の条件
BEGIN;
SELECT pg_temp.ctx('k.lead');
INSERT INTO k VALUES ('kr2', pg_temp.reauth('k.lead', 'id_password'));
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko1'), true, '架', pg_temp.k('kr2'))$$, '23514', '⑯ 承認のコメントは 2 文字以上', '%コメント%');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko1'), true, '架空の承認', NULL)$$, '42501', '⑯ 承認には署名の再認証が要る', 'REAUTH_REQUIRED%');
SELECT pg_temp.fails($$SELECT key_open_withdraw(9, pg_temp.k('ko1'))$$, '42501', '⑯ 承認する人は（申請の権限がなく）取り下げられない', '%rand.key_open_request%');
SELECT pg_temp.ctx('k.nop');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko1'), false, '架空の却下')$$, '42501', '⑯ rand.key_open_approve がなければ却下もできない', '%rand.key_open_approve%');
SELECT pg_temp.ctx('k.lead');
SELECT key_open_decide(9, pg_temp.k('ko1'), false, '架空の却下（理由の書き直し）');
SELECT pg_temp.ok((SELECT status = 'rejected' AND decided_by = pg_temp.uid('k.lead') AND decide_comment = '架空の却下（理由の書き直し）'
                     FROM key_opens WHERE id = pg_temp.k('ko1'))
                  AND NOT EXISTS (SELECT 1 FROM key_open_signatures WHERE key_open_id = pg_temp.k('ko1') AND meaning = 'key_open_approve')
                  AND (SELECT consumed_at IS NULL FROM signature_reauths WHERE id = pg_temp.k('kr2'))
                  AND pg_temp.audits(9, 'study.key_open_reject') = 1 AND edc_key_open_approved(9) IS NULL,
                  '⑯ 却下は署名なし（再認証を使わない）でコメントを残し、監査証跡 study.key_open_reject。キーオープンにはならない');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko1'), true, '架空の承認', pg_temp.k('kr2'))$$, '55000', '⑯ 決定済みの申請は決め直せない', 'KEY_OPEN_STATE%');
COMMIT;

-- 却下の後の申請し直しと、本人だけの取り下げ
BEGIN;
SELECT pg_temp.ctx('k.dm');
INSERT INTO k VALUES ('ko2', key_open_request(9, '架空の最終解析のため（書き直し）', pg_temp.k('kr1')));
SELECT pg_temp.ctx('k.dm2');
SELECT pg_temp.fails($$SELECT key_open_withdraw(9, pg_temp.k('ko2'))$$, '42501', '⑯ 取り下げは申請者本人だけ', 'SOD_VIOLATION%');
SELECT pg_temp.ctx('k.dm');
SELECT key_open_withdraw(9, pg_temp.k('ko2'));
SELECT pg_temp.ok((SELECT status = 'withdrawn' AND decided_by = pg_temp.uid('k.dm') AND decide_comment IS NULL FROM key_opens WHERE id = pg_temp.k('ko2'))
                  AND pg_temp.audits(9, 'study.key_open_withdraw') = 1,
                  '⑯ 却下の後は申請し直せ、承認の前なら申請者が取り下げられる（監査証跡 study.key_open_withdraw）');
SELECT pg_temp.fails($$SELECT key_open_withdraw(9, pg_temp.k('ko2'))$$, '55000', '⑯ 取り下げた申請は取り下げ直せない', 'KEY_OPEN_STATE%');
COMMIT;

-- 申請の後にロックを解除したら、かけ直しても承認できない
BEGIN;
SELECT pg_temp.ctx('k.dm2');
INSERT INTO k VALUES ('kr3', pg_temp.reauth('k.dm2', 'id_password'));
INSERT INTO k VALUES ('ko3', key_open_request(9, '架空の最終解析のため（3 回目）', pg_temp.k('kr3')));
INSERT INTO k VALUES ('kq1', lock_release_request(9, pg_temp.k('kl1'), '架空の追加の修正'));
SELECT pg_temp.ctx('k.lead');
SELECT lock_release_decide(9, pg_temp.k('kq1'), true, '架空の承認（修正のため）');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko3'), true, '架空の承認', pg_temp.k('kr2'))$$, '55000',
                     '⑯ 申請の後にロックが外れたら承認できない', 'KEY_OPEN_NOT_LOCKED%');
SELECT pg_temp.ok((SELECT NOT (new_value ? 'after_key_open') FROM audit_events WHERE study_id = 9 AND action = 'data.unlock_approve'),
                  '⑯ キーオープンの前のロックの解除には「キーオープンの後」の印がない');
SELECT pg_temp.ctx('k.dm');
INSERT INTO k VALUES ('kl2', lock_apply(9, 'study', NULL, 'lock', '架空のデータベースの固定（2 回目）'));
SELECT pg_temp.ctx('k.lead');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko3'), true, '架空の承認', pg_temp.k('kr2'))$$, '55000',
                     '⑯ ロックをかけ直しても、前のロックの間の申請は承認できない', 'KEY_OPEN_NOT_LOCKED%申請の後%');
SELECT pg_temp.ok((SELECT consumed_at IS NULL FROM signature_reauths WHERE id = pg_temp.k('kr2')), '⑯ 承認できなかったときは再認証を使わない');
SELECT pg_temp.ctx('k.dm2');
SELECT key_open_withdraw(9, pg_temp.k('ko3'));
COMMIT;

-- 承認（取り消せない）
BEGIN;
SELECT pg_temp.ctx('k.dm');
INSERT INTO k VALUES ('kr4', pg_temp.reauth('k.dm'));
INSERT INTO k VALUES ('ko4', key_open_request(9, '架空の最終解析のため（4 回目）', pg_temp.k('kr4')));
SELECT pg_temp.ctx('k.lead');
INSERT INTO k VALUES ('kr6', pg_temp.reauth('k.lead'));
SELECT key_open_decide(9, pg_temp.k('ko4'), true, '架空の承認です', pg_temp.k('kr6'));
SELECT pg_temp.ok((SELECT status = 'approved' AND lock_id = pg_temp.k('kl2') AND decided_by = pg_temp.uid('k.lead') AND decide_comment = '架空の承認です'
                     FROM key_opens WHERE id = pg_temp.k('ko4'))
                  AND edc_key_open_approved(9) = pg_temp.k('ko4')
                  AND (SELECT consumed_at IS NOT NULL FROM signature_reauths WHERE id = pg_temp.k('kr6')),
                  '⑯ 別の人が署名の再認証で承認でき、キーオープン済みになる');
SELECT pg_temp.ok((SELECT count(*) = 2 AND count(DISTINCT content_sha256) = 1
                          AND bool_or(meaning = 'key_open_approve' AND signer_id = pg_temp.uid('k.lead') AND reauth_id = pg_temp.k('kr6'))
                     FROM key_open_signatures WHERE key_open_id = pg_temp.k('ko4')),
                  '⑯ 申請と承認の 2 つの署名が同じ内容（SHA-256）に結びつく');
SELECT pg_temp.ok((SELECT e.reason = '架空の承認です' AND e.new_value ->> 'meaning' = 'key_open_approve'
                          AND (e.new_value ->> 'lock_id')::bigint = pg_temp.k('kl2') AND (e.new_value ->> 'requested_by')::bigint = pg_temp.uid('k.dm')
                     FROM audit_events e WHERE e.study_id = 9 AND e.action = 'study.key_open_approve'),
                  '⑯ 監査証跡 study.key_open_approve にコメント・ロック・申請者・署名の意味が残る');
SELECT pg_temp.ok(edc_sig_meaning_text('key_open_request') ->> 'ja' = '試験の全症例の割付群を開くことを申請します'
                  AND edc_sig_meaning_text('key_open_approve') ->> 'ja' = '試験の全症例の割付群を開くことを承認します。取り消せません'
                  AND edc_sig_meaning_text('key_open_approve') ->> 'en' LIKE 'I approve unblinding%cannot be undone',
                  '⑯ 署名の意味の文（申請・承認。日本語と英語）');
SELECT pg_temp.fails($$SELECT key_open_decide(9, pg_temp.k('ko4'), false, '架空の取り消し')$$, '55000', '⑯ 承認は取り消せない（却下に変えられない）', 'KEY_OPEN_STATE%');
SELECT pg_temp.ctx('k.dm2');
INSERT INTO k VALUES ('kr5', pg_temp.reauth('k.dm2'));
SELECT pg_temp.fails($$SELECT key_open_request(9, '架空の 2 回目のキーオープン', pg_temp.k('kr5'))$$, '55000', '⑯ キーオープンは試験に 1 回', 'KEY_OPEN_DONE%');
SELECT pg_temp.ctx('k.dm');
SELECT pg_temp.fails($$SELECT key_open_withdraw(9, pg_temp.k('ko4'))$$, '55000', '⑯ 承認済みは申請者も取り下げられない', 'KEY_OPEN_STATE%');
COMMIT;

-- キーオープンの後もロックは今の手続きで解除でき、記録に「キーオープンの後」と残る
BEGIN;
SELECT pg_temp.ctx('k.dm');
INSERT INTO k VALUES ('kq2', lock_release_request(9, pg_temp.k('kl2'), '架空のキーオープンの後の修正'));
SELECT pg_temp.ctx('k.lead');
SELECT lock_release_decide(9, pg_temp.k('kq2'), true, '架空の承認（キーオープンの後）');
SELECT pg_temp.ok((SELECT (new_value ->> 'after_key_open')::boolean FROM audit_events WHERE study_id = 9 AND action = 'data.unlock_request'
                    ORDER BY seq DESC LIMIT 1)
                  AND (SELECT (new_value ->> 'after_key_open')::boolean FROM audit_events WHERE study_id = 9 AND action = 'data.unlock_approve'
                        ORDER BY seq DESC LIMIT 1)
                  AND (SELECT released_at IS NOT NULL FROM data_locks WHERE id = pg_temp.k('kl2'))
                  AND edc_key_open_approved(9) = pg_temp.k('ko4'),
                  '⑯ キーオープンの後もロックを解除でき（キーオープンはそのまま）、申請と承認の監査証跡に after_key_open が残る');
SELECT pg_temp.ok((SELECT bool_and(NOT (new_value ? 'after_key_open')) FROM audit_events WHERE study_id = 12 AND action LIKE 'data.unlock_%'),
                  '⑯ キーオープンのない試験のロックの解除には印がない');
-- 試験のスコープの外からは見えない
SELECT set_config('app.study_ids', '{11}', true);
SELECT pg_temp.ok((SELECT count(*) FROM key_opens WHERE study_id = 9) = 0 AND (SELECT count(*) FROM key_open_signatures WHERE study_id = 9) = 0,
                  '⑯ キーオープンの記録は試験ごとの RLS で守られる');
COMMIT;

-- 記録の変更・削除の拒否（アプリは書けない。所有者でも決まった列のほかは変えられない）
BEGIN;
SELECT pg_temp.ctx('k.dm');
SELECT pg_temp.fails($$INSERT INTO key_opens (study_id, lock_id, request_reason, requested_by, request_id)
                       VALUES (9, pg_temp.k('kl2'), '架空の直接の申請', pg_temp.uid('k.dm'), 'req_' || repeat('0', 26))$$, '42501',
                     '⑯ アプリは申請を直接書けない（関数だけ）');
SELECT pg_temp.fails($$UPDATE key_opens SET status = 'rejected' WHERE id = pg_temp.k('ko4')$$, '42501', '⑯ アプリは申請の状態を書き換えられない');
SELECT pg_temp.fails($$SELECT edc_key_open_sign(9, pg_temp.k('ko4'), 'key_open_approve', NULL)$$, '42501', '⑯ アプリは署名の部品を呼べない');
COMMIT;
RESET ROLE;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('k.dm');
SELECT pg_temp.fails($$UPDATE key_opens SET status = 'rejected', decide_comment = '架空の書き換え' WHERE id = pg_temp.k('ko4')$$, '42501',
                     '⑯ 承認済みの申請は書き換えられない（取り消せない）', '%記録済み%');
SELECT pg_temp.fails($$UPDATE key_opens SET request_reason = '架空の書き換え' WHERE id = pg_temp.k('ko4')$$, '42501',
                     '⑯ 申請の理由は書き換えられない', '%ほかは変えられません%');
SELECT pg_temp.fails($$DELETE FROM key_opens WHERE id = pg_temp.k('ko4')$$, '42501', '⑯ 申請は消せない', '%追記のみ%');
SELECT pg_temp.fails($$UPDATE key_open_signatures SET signer_name = '架空の書き換え' WHERE key_open_id = pg_temp.k('ko4')$$, '42501',
                     '⑯ キーオープンの署名は書き換えられない', '%追記のみ%');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$INSERT INTO key_opens (study_id, lock_id, request_reason, requested_by, request_id, status, decided_at, decided_by,
                                              decide_comment, decide_request_id)
                       VALUES (13, 0, '架空の理由', pg_temp.uid('k.dm'), 'req_' || repeat('0', 26), 'approved', now(), pg_temp.uid('k.dm'),
                               '架空の承認', 'req_' || repeat('0', 26))$$, '23514', '⑯ 申請者と承認者が同じ記録は表の制約でも拒否する');
SELECT pg_temp.fails($$INSERT INTO key_opens (study_id, lock_id, request_reason, requested_by, request_id, status, decided_at, decided_by,
                                              decide_comment, decide_request_id)
                       VALUES (13, 0, '架空の理由', pg_temp.uid('k.dm'), 'req_' || repeat('0', 26), 'approved', now(), pg_temp.uid('k.lead'),
                               NULL, 'req_' || repeat('0', 26))$$, '23514', '⑯ コメントのない承認は表の制約でも拒否する');
SELECT pg_temp.fails($$INSERT INTO key_opens (study_id, lock_id, request_reason, requested_by, request_id, status, decided_at, decided_by,
                                              decide_comment, decide_request_id)
                       VALUES (9, 0, '架空の理由', pg_temp.uid('k.dm'), 'req_' || repeat('0', 26), 'approved', now(), pg_temp.uid('k.lead'),
                               '架空の承認', 'req_' || repeat('0', 26))$$, '23505', '⑯ 承認済みは試験に 1 件だけ（表の一意の索引）');
SET ROLE edc_app;

RESET ROLE;

-- 監査証跡の連鎖
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('s.dm');
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(11)) AND (SELECT ok FROM audit_verify_chain(12)) AND (SELECT ok FROM audit_verify_chain(13))
                  AND (SELECT ok FROM audit_verify_chain(9)),
                  '署名・SDV・フリーズとロックの監査証跡も連鎖が正しい（試験 9・11・12・13）');
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
