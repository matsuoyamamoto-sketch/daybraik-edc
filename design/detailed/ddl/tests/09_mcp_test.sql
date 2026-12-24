-- =====================================================================
-- 09_mcp_test.sql  MCP の DDL のテスト（DS-08 12 章 ①〜⑧、⑨ プロトコル原本の受け渡し（DS-03 決定 16。2026-12-14）、
--                  ⑩ 本人確認待ちの招待（DS-02 9.2。2026-12-19））
--
-- 実行: 00〜07 の DDL と 03〜08 のテストを適用したデータベースに 08_mcp.sql を当ててから（run_tests.ps1 の edc_modules）、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。環境は 08 のテストのあとの UAT。
--       試験 8 をこのテストで作る。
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

-- 文脈。MCP でも plan の ID は空（apply の関数が入れる）
CREATE FUNCTION pg_temp.ctx(p_login text, p_ids text, p_channel text DEFAULT 'web') RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, true),
         set_config('app.study_ids', p_ids, true),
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

-- 下書きと UAT 版を作る（08_queries_test.sql と同じ）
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

CREATE FUNCTION pg_temp.subj(p_study bigint, p_no text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM subjects WHERE study_id = p_study AND subject_no = p_no $$;
CREATE FUNCTION pg_temp.ss(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;
-- 施設の ID（付与が使う site_id）。施設名から（2026-12-16 に施設マスタをなくし、施設は試験ごとに持つ）
CREATE FUNCTION pg_temp.site(p_name text, p_study bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT site_id FROM study_sites WHERE name_ja = p_name AND study_id = p_study $$;
CREATE FUNCTION pg_temp.ev(p_study bigint, p_no text, p_event text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (p_study, pg_temp.subj(p_study, p_no), p_event) RETURNING id
$$;
CREATE FUNCTION pg_temp.fi(p_study bigint, p_ev bigint, p_form text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  VALUES (p_study, p_ev, p_form, edc_study_version_id(p_study)) RETURNING id
$$;
CREATE FUNCTION pg_temp.grow(p_study bigint, p_fi bigint, p_group text, p_row integer DEFAULT 1) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (p_study, p_fi, p_group, p_row) RETURNING id
$$;

CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
GRANT SELECT, INSERT ON k TO edc_app, edc_unblinded;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;

-- plan の番号・行・digest（架空の ULID）
CREATE FUNCTION pg_temp.pn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'pln_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.p(p_n integer) RETURNS mcp_plans
LANGUAGE sql STABLE AS $$ SELECT * FROM mcp_plans WHERE study_id = 8 AND number = pg_temp.pn(p_n) $$;
CREATE FUNCTION pg_temp.pdg(p_n integer) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT digest FROM mcp_plans WHERE study_id = 8 AND number = pg_temp.pn(p_n) $$;

-- plan を作る（中身は架空）
CREATE FUNCTION pg_temp.plan(p_n integer, p_tool text, p_applicable boolean DEFAULT true) RETURNS text
LANGUAGE sql AS $$
  INSERT INTO mcp_plans (study_id, number, tool, input, base, changes, validation, applicable, client)
  VALUES (8, pg_temp.pn(p_n), p_tool, jsonb_build_object('study', 'EX-008', 'n', p_n), '{}',
          '[{"op": "add", "what": "架空"}]', '{"errors": [], "warnings": []}', p_applicable, 'test-client 0.0')
  RETURNING number
$$;

-- apply する（plan の番号を返す）
CREATE FUNCTION pg_temp.apply(p_n integer, p_digest text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $$ SELECT (mcp_plan_apply(8, pg_temp.pn(p_n), coalesce(p_digest, pg_temp.pdg(p_n)))).number $$;

-- AI の下書きを作る（症例 01-001 の DM.SEX。根拠は BRTHDAT の版 1）
CREATE FUNCTION pg_temp.draft(p_n integer) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO query_drafts (study_id, number, form_instance_id, group_oid, row_no, item_oid, text, reason, evidence, evidence_versions)
  VALUES (8, 'qdr_8' || lpad(p_n::text, 25, '0'), pg_temp.k('dm1'), 'DM', 1, 'SEX', '{"ja": "架空の下書きの文面です。ご確認ください。"}',
          '架空の判断理由: 生年月日と比べて確認が必要です', '[{"point": "架空", "value_seen": "架空"}]',
          jsonb_build_array(jsonb_build_object('fi', pg_temp.k('dm1'), 'g', 'DM', 'r', 1, 'i', 'BRTHDAT', 'v', 1)))
  RETURNING id
$$;

-- 施設の一括申請を作る
CREATE FUNCTION pg_temp.request() RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO change_requests (study_id, kind, summary, payload, payload_sha256, change_reason)
  VALUES (8, 'site_bulk', '{"add": 1}', '[{"site": "09", "name": {"ja": "架空病院"}}]',
          sha256(convert_to('[{"site":"09"}]', 'UTF8')), '架空の施設を追加するため')
  RETURNING id
$$;

-- 読み取りを記録する（症例番号で渡す）
CREATE FUNCTION pg_temp.rd(p_tool text, p_nos text[], p_count boolean DEFAULT true)
RETURNS TABLE (subjects_today integer, warning boolean, first_warning boolean)
LANGUAGE sql AS $$
  SELECT * FROM mcp_record_read(8, p_tool, '{"study": "EX-008"}',
                                ARRAY(SELECT pg_temp.subj(8, n) FROM unnest(p_nos) n), '["SCR/DM"]', p_count, 'test-client 0.0')
$$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 8（1 日の目安 2 例）・施設・UAT 版・ロールと付与・症例 4 例
--   m.dm   DM（data.read_ai・query.read・query.draft・site.manage）  m.dm2 同じロールの別の DM
--   m.mon  モニター（query.read だけ）  m.crc  施設 01 の CRC（data.entry）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['m.dm', 'm.dm2', 'm.mon', 'm.crc', 'm.pi']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status, mcp_daily_read_warn) VALUES
  (8, 'EX-008', '架空試験 8', 'non_gcp', 'open', 10, 'setup', 2);
SELECT pg_temp.ok(edc_create_study_partitions(8) >= 1, '準備 試験 8 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES
  (8, 'M_DM',  '架空 データマネージャー', '{study.read,data.read_ai,query.read,query.draft,site.manage}'),
  (8, 'M_MON', '架空 モニター',           '{study.read,query.read}'),
  (8, 'M_CRC', '架空 CRC',               '{data.entry,query.read,query.answer}');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (8, '01', '架空MCP病院');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (8, 'M_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('m.pi'), ss.study_id, ss.site_id, r.id, 1
  FROM study_sites ss JOIN roles r ON r.study_id = ss.study_id AND r.code = 'M_PI'
 WHERE ss.study_id = 8;
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 8;
INSERT INTO k VALUES ('ver', pg_temp.uat_spec(8, $j${
  "study": {"oid": "EX-008"},
  "events": [{"oid": "SCR", "type": "scheduled", "forms": ["DM"]}],
  "forms": [{"oid": "DM", "item_groups": [{"oid": "DM", "items": [{"oid": "BRTHDAT"}, {"oid": "SEX"}]}]}]}$j$::jsonb));
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('m.dm'), 8, NULL::bigint, id, 1 FROM roles WHERE study_id = 8 AND code = 'M_DM'
UNION ALL
SELECT pg_temp.uid('m.dm2'), 8, NULL, id, 1 FROM roles WHERE study_id = 8 AND code = 'M_DM'
UNION ALL
SELECT pg_temp.uid('m.mon'), 8, NULL, id, 1 FROM roles WHERE study_id = 8 AND code = 'M_MON'
UNION ALL
SELECT pg_temp.uid('m.crc'), 8, pg_temp.site('架空MCP病院', 8), id, 1 FROM roles WHERE study_id = 8 AND code = 'M_CRC';
COMMIT;

BEGIN;
SELECT pg_temp.ctx('m.crc', '{8}');
INSERT INTO subjects (study_id, study_site_id, subject_no) SELECT 8, pg_temp.ss(8, '01'), 'X' FROM generate_series(1, 4);
INSERT INTO k VALUES ('dm1', pg_temp.fi(8, pg_temp.ev(8, '01-001', 'SCR'), 'DM'));
SELECT pg_temp.grow(8, pg_temp.k('dm1'), 'DM');
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES
  (8, pg_temp.k('dm1'), 'DM', 1, 'BRTHDAT', '1960-01-01');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 8) = 4, '準備 症例 4 例と根拠の値');
COMMIT;

-- ---------------------------------------------------------------------
-- ① plan の作成（DB が作成者・環境・効果・期限・digest を入れる）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
INSERT INTO mcp_plans (study_id, number, tool, input, base, changes, validation, applicable,
                       env, effect, digest, created_by, created_at, expires_at, request_id, applied_at, applied_request_id)
VALUES (8, pg_temp.pn(1), 'query_draft_plan', '{"study": "EX-008"}', '{}', '[{"op": "add"}]', '{"errors": []}', true,
        'production', 'direct', 'sha256:' || repeat('0', 64), 1, now() - interval '1 day', now() + interval '1 day',
        'req_' || repeat('9', 26), now(), 'req_' || repeat('9', 26));
SELECT pg_temp.ok((SELECT created_by = pg_temp.uid('m.dm') AND env = 'uat' AND effect = 'draft' AND created_at = now()
                          AND expires_at = now() + interval '30 minutes' AND request_id = current_setting('app.request_id')
                          AND applied_at IS NULL AND applied_request_id IS NULL AND applied_xid IS NULL
                     FROM mcp_plans WHERE study_id = 8 AND number = pg_temp.pn(1)),
                  '① 作成者・環境・効果・期限（30 分）・request_id は DB が入れ、アプリの値は使わない');
SELECT pg_temp.ok((SELECT digest = 'sha256:' || encode(sha256(convert_to(mcp_plan_canonical(p), 'UTF8')), 'hex')
                     FROM mcp_plans p WHERE study_id = 8 AND number = pg_temp.pn(1)),
                  '① digest は DB が内容の正規形から計算する');
SELECT pg_temp.plan(2, 'query_draft_plan');
SELECT pg_temp.plan(3, 'site_plan');
SELECT pg_temp.plan(4, 'query_draft_plan');
SELECT pg_temp.plan(5, 'query_draft_plan', false);
SELECT pg_temp.plan(6, 'query_draft_plan');
SELECT pg_temp.plan(7, 'query_draft_plan');
SELECT pg_temp.plan(8, 'site_plan');
SELECT pg_temp.ok((pg_temp.p(3)).effect = 'direct' AND pg_temp.pdg(2) <> pg_temp.pdg(4),
                  '① UAT の施設の plan は即時反映（direct）。内容が違えば digest も違う');
SELECT pg_temp.fails($$SELECT pg_temp.plan(9, 'whoami')$$, '23514', '① plan を作るツールでなければ作れない', '%plan を作るツール%');
SELECT pg_temp.fails($$SELECT pg_temp.plan(9, 'query_draft_apply')$$, '23514', '① apply のツール名では作れない');
SELECT pg_temp.fails($$SELECT pg_temp.plan(9, 'spec_plan')$$, '42501', '① 権限（spec.define）がなければ作れない', '%spec.define%');
SELECT pg_temp.fails($$SELECT pg_temp.plan(2, 'query_draft_plan')$$, '23505', '① 同じ番号の plan は作れない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
SELECT pg_temp.fails($$SELECT pg_temp.plan(9, 'query_draft_plan')$$, '42501', '① plan は MCP からだけ作れる', '%MCP%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.mon', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.plan(9, 'query_draft_plan')$$, '42501', '① query.draft がなければ下書きの plan を作れない', '%query.draft%');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.plan(9, 'spec_plan')$$, '42501', '① 本番で公開しないツール（spec_plan）は plan を作れない',
                     'NOT_AVAILABLE_IN_ENV%');
SELECT pg_temp.plan(20, 'site_plan');
SELECT pg_temp.ok((pg_temp.p(20)).env = 'production' AND (pg_temp.p(20)).effect = 'request',
                  '① 本番の施設の plan は申請（request）になる（URS-MCP-004）');
SELECT pg_temp.fails($$SELECT pg_temp.apply(2)$$, 'P0002', '① UAT で作った plan は本番では見つからない（環境が違う）', 'PLAN_NOT_FOUND%');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ② plan は変えられず、消せない（DS-08 決定 3）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$UPDATE mcp_plans SET applicable = true WHERE study_id = 8 AND number = pg_temp.pn(5)$$, '42501',
                     '② アプリは plan を更新できない（UPDATE の権限がない）');
SELECT pg_temp.fails($$DELETE FROM mcp_plans WHERE study_id = 8 AND number = pg_temp.pn(5)$$, '42501',
                     '② アプリは plan を消せない');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$UPDATE mcp_plans SET changes = '[]' WHERE study_id = 8 AND number = pg_temp.pn(6)$$, '42501',
                     '② 所有者でも plan の内容は変えられない', '%内容は変えられません%');
SELECT pg_temp.fails($$UPDATE mcp_plans SET applied_at = now(), applied_request_id = 'req_' || repeat('1', 26)
                       WHERE study_id = 8 AND number = pg_temp.pn(6)$$, '23514',
                     '② 適用の印は 3 つの列をそろえて付ける（mp_applied）');
SELECT pg_temp.fails($$DELETE FROM mcp_plans WHERE study_id = 8 AND number = pg_temp.pn(6)$$, '42501',
                     '② 所有者でも plan は消せない（保存期間まで残す）');
SELECT pg_temp.fails($$TRUNCATE mcp_plans$$, '42501', '② TRUNCATE もできない');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ③ apply（MCP 設計書 7 章 4 の確認。失敗したら何も変わらない）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.apply(99, 'sha256:' || repeat('0', 64))$$, 'P0002', '③ ない plan は PLAN_NOT_FOUND', 'PLAN_NOT_FOUND%');
SELECT pg_temp.fails($$SELECT pg_temp.apply(6, 'sha256:' || repeat('0', 64))$$, '23514', '③ digest が違えば PLAN_DIGEST_MISMATCH',
                     'PLAN_DIGEST_MISMATCH%');
SELECT pg_temp.fails($$SELECT pg_temp.apply(5)$$, '55000', '③ エラーのある plan は PLAN_NOT_APPLICABLE', 'PLAN_NOT_APPLICABLE%');
-- 同じ文の中では関数の変更が見えないため、apply と確認は文を分ける
INSERT INTO k VALUES ('apply1_ok', (pg_temp.apply(1) = pg_temp.pn(1))::int);
SELECT pg_temp.ok(pg_temp.k('apply1_ok') = 1 AND current_setting('app.mcp_plan_id') = pg_temp.pn(1)
                  AND (pg_temp.p(1)).applied_at IS NOT NULL AND (pg_temp.p(1)).applied_xid = pg_current_xact_id()
                  AND (pg_temp.p(1)).applied_request_id = current_setting('app.request_id'),
                  '③ apply すると適用の印が付き、このトランザクションの plan の ID が入る');
SELECT pg_temp.draft(1);
SELECT pg_temp.ok((SELECT mcp_plan_id = pg_temp.pn(1) FROM query_drafts WHERE study_id = 8 AND number = 'qdr_8' || lpad('1', 25, '0'))
                  AND (SELECT mcp_plan_id = pg_temp.pn(1) AND channel = 'mcp' AND origin = 'ai_assisted'
                         FROM audit_events WHERE study_id = 8 AND action = 'query_draft.create'),
                  '③ apply の中の変更には plan の ID が付き、監査証跡にも残る');
SELECT pg_temp.fails($$SELECT pg_temp.apply(1)$$, '55000', '③ 同じトランザクションでも 2 回は apply できない', 'PLAN_ALREADY_APPLIED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.apply(1)$$, '55000', '③ 適用済みの plan は apply できない（1 回限り）', 'PLAN_ALREADY_APPLIED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.apply(6)$$, '42501', '③ plan を作った人でなければ PLAN_OWNER_MISMATCH', 'PLAN_OWNER_MISMATCH%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
SELECT pg_temp.fails($$SELECT pg_temp.apply(6)$$, '42501', '③ apply は MCP からだけ', '%MCP%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.apply(4);
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.ok((pg_temp.p(4)).applied_at IS NULL, '③ apply したトランザクションが戻れば plan は未適用のまま');
SELECT pg_temp.ok(pg_temp.apply(4) = pg_temp.pn(4), '③ 戻った plan はもう一度 apply できる');
COMMIT;
-- 期限切れ: 作成日時を 31 分前にずらす（テストのためだけに、所有者がトリガを止めて書き換える）
RESET ROLE;
BEGIN;
SET LOCAL session_replication_role = replica;
UPDATE mcp_plans SET created_at = now() - interval '31 minutes', expires_at = now() - interval '1 minute'
 WHERE study_id = 8 AND number = pg_temp.pn(7);
COMMIT;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.apply(7)$$, '55000', '③ 作成から 30 分を過ぎた plan は PLAN_EXPIRED', 'PLAN_EXPIRED%');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ MCP 経路の変更は apply 中の plan の中だけ（DS-08 6.4）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.draft(2)$$, '42501', '④ plan の ID がなければ下書きを作れない', '%plan%');
SELECT set_config('app.mcp_plan_id', pg_temp.pn(2), true);
SELECT pg_temp.fails($$SELECT pg_temp.draft(2)$$, '42501', '④ apply していない plan の ID を入れても作れない', '%apply した plan%');
SELECT set_config('app.mcp_plan_id', pg_temp.pn(1), true);
SELECT pg_temp.fails($$SELECT pg_temp.draft(2)$$, '42501', '④ 前のトランザクションで apply した plan では作れない', '%apply した plan%');
SELECT pg_temp.fails($$SELECT audit_append(8, '[{"action": "x.test", "target_type": "x", "target_ref": "x"}]')$$, '42501',
                     '④ plan なしに経路 mcp の監査証跡は書けない（すべての MCP の変更の最後の網）', '%apply した plan%');
SELECT pg_temp.fails($$SELECT audit_append(0, '[{"action": "x.test", "target_type": "x", "target_ref": "x"}]')$$, '42501',
                     '④ plan なしに経路 mcp の監査証跡を全体の区画にも書けない', '%apply した plan%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.apply(3);
SELECT pg_temp.fails($$SELECT pg_temp.draft(2)$$, '42501', '④ 別のツール（site_plan）の plan では下書きを作れない', 'query_drafts:%');
SELECT pg_temp.request();
SELECT pg_temp.ok((SELECT mcp_plan_id = pg_temp.pn(3) AND channel = 'mcp' FROM change_requests WHERE study_id = 8),
                  '④ site_plan の apply の中なら施設の申請を作れる');
SELECT pg_temp.fails($$SELECT audit_append(0, '[{"action": "x.test", "target_type": "x", "target_ref": "x"}]')$$, '42501',
                     '④ site_plan の apply の中でも全体の区画には書けない（施設マスタをなくした。2026-12-16）', '%apply した plan%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.request()$$, '42501', '④ plan なしに MCP から申請は作れない', '%apply した plan%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.plan(30, 'query_draft_plan');
SELECT pg_temp.apply(30);
SELECT pg_temp.fails($$SELECT audit_append(0, '[{"action": "x.test", "target_type": "x", "target_ref": "x"}]')$$, '42501',
                     '④ site_plan 以外の plan の apply では全体の区画に書けない', '%apply した plan%');
SELECT set_config('app.user_id', pg_temp.uid('m.dm')::text, true);
SELECT pg_temp.fails($$SELECT pg_temp.draft(2)$$, '42501', '④ 他人が apply した plan では作れない', '%apply した plan%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
SELECT pg_temp.ok((SELECT count(*) FROM audit_append(8, '[{"action": "x.test", "target_type": "x", "target_ref": "x"}]')) = 1,
                  '④ 画面の経路の監査証跡には plan は要らない');
COMMIT;
-- UAT のチェックの試行（uat_check_run は読み取りのツール。DS-06 8 章）: 試行の実行記録の依頼と終了だけは plan なしに書ける
BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (8, 'nightly', pg_temp.k('ver'));
INSERT INTO k SELECT 'nightly', max(id) FROM check_runs WHERE study_id = 8 AND kind = 'nightly';
UPDATE check_runs SET status = 'failed', error = '架空の打ち切り' WHERE id = pg_temp.k('nightly');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (8, 'uat_trial', pg_temp.k('ver'));
INSERT INTO k SELECT 'trial', max(id) FROM check_runs WHERE study_id = 8 AND kind = 'uat_trial';
UPDATE check_runs SET status = 'running' WHERE id = pg_temp.k('trial');
UPDATE check_runs SET status = 'done', evaluated = 3 WHERE id = pg_temp.k('trial');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 8 AND target_type = 'check_run' AND target_id = pg_temp.k('trial')
                     AND channel = 'mcp' AND mcp_plan_id IS NULL) = 2,
                  '④ UAT のチェックの試行は plan なしに MCP から依頼・終了でき、監査証跡に経路 mcp で残る');
SELECT pg_temp.fails(format($$SELECT audit_append(8, '[{"action": "check_run.finish", "target_type": "check_run", "target_id": %s}]')$$,
                            pg_temp.k('nightly')), '42501',
                     '④ 試行でない実行の記録を名乗る監査証跡は plan なしに書けない', '%apply した plan%');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (8, 'manual', pg_temp.k('ver'))$$, '42501',
                     '④ MCP からは全例バッチを依頼できない', '%画面から%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ MCP の読み取りの記録（DS-01 8 章の data_read）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.ok((SELECT subjects_today = 2 AND NOT warning AND NOT first_warning FROM pg_temp.rd('form_data_get', '{01-001,01-002}')),
                  '⑤ 返した症例を数える（2 例）');
SELECT pg_temp.ok((SELECT tool = 'form_data_get' AND channel = 'mcp' AND actor_id = pg_temp.uid('m.dm') AND user_agent = 'test-client 0.0'
                          AND filters = '{"study": "EX-008"}' AND returned -> 'forms' = '["SCR/DM"]'
                          AND returned -> 'subject_ids' = to_jsonb(ARRAY[pg_temp.subj(8, '01-001'), pg_temp.subj(8, '01-002')])
                          AND (returned ->> 'subjects_today')::int = 2 AND returned -> 'daily_warning' = 'false'
                          AND NOT (returned::text LIKE '%1960%')
                     FROM access_logs WHERE study_id = 8 AND event = 'data_read' ORDER BY id DESC LIMIT 1),
                  '⑤ アクセスログに、ツール・条件・返した症例 ID とフォーム・その日の症例数を残す（値は残さない）');
SELECT pg_temp.ok((SELECT subjects_today = 2 FROM pg_temp.rd('form_data_get', '{01-002,01-001,01-001}')),
                  '⑤ 同じ日に同じ症例を読んでも数は増えない');
SELECT pg_temp.ok((SELECT subjects_today IS NULL AND NOT warning FROM pg_temp.rd('subject_list', '{01-003,01-004}', false))
                  AND (SELECT subjects FROM mcp_daily_read_totals WHERE study_id = 8 AND user_id = pg_temp.uid('m.dm')) = 2,
                  '⑤ 値を返さないツール（subject_list）は記録するが数えない');
SELECT pg_temp.fails($$SELECT * FROM mcp_record_read(8, 'form_data_get', '{}', ARRAY[pg_temp.subj(8, '01-001') + 100000])$$, '23514',
                     '⑤ 試験にない症例は記録できない', '%ない症例%');
SELECT pg_temp.fails($$SELECT * FROM mcp_record_read(8, 'Form Data', '{}', '{}')$$, '23514', '⑤ ツール名の形を確かめる');
SELECT pg_temp.fails($$INSERT INTO mcp_daily_reads (study_id, user_id, read_date, subject_id)
                       VALUES (8, pg_temp.uid('m.dm'), pg_temp.today(), pg_temp.subj(8, '01-003'))$$, '42501',
                     '⑤ 作業表はアプリから直接書けない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
SELECT pg_temp.fails($$SELECT * FROM pg_temp.rd('form_data_get', '{01-001}')$$, '42501', '⑤ MCP の経路でなければ記録できない', '%MCP%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 1 日の読み取り数の警告（DS-08 決定 2: 止めずに記録し、通知する）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.ok((SELECT subjects_today = 3 AND warning AND first_warning FROM pg_temp.rd('form_data_get', '{01-003}')),
                  '⑥ 目安（2 例）を超えた読み取りは止めずに返し、初めて超えたことを知らせる');
SELECT pg_temp.ok((SELECT returned -> 'daily_warning' = 'true' FROM access_logs
                    WHERE study_id = 8 AND event = 'data_read' ORDER BY id DESC LIMIT 1)
                  AND (SELECT count(*) = 1 AND min((returned ->> 'subjects_today')::int) = 3 AND min((returned ->> 'threshold')::int) = 2
                         FROM access_logs WHERE study_id = 8 AND event = 'mcp_read_warning'),
                  '⑥ アクセスログに印を付け、警告の出来事（mcp_read_warning）を 1 件残す');
SELECT pg_temp.ok((SELECT subjects_today = 4 AND warning AND NOT first_warning FROM pg_temp.rd('data_listing', '{01-004}'))
                  AND (SELECT count(*) FROM access_logs WHERE study_id = 8 AND event = 'mcp_read_warning') = 1
                  AND (SELECT warned_at IS NOT NULL FROM mcp_daily_read_totals WHERE study_id = 8 AND user_id = pg_temp.uid('m.dm')),
                  '⑥ 警告は 1 日 1 回（その後の読み取りにも印は付く）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.ok((SELECT subjects_today = 1 AND NOT warning FROM pg_temp.rd('form_data_get', '{01-001}')),
                  '⑥ 数は利用者ごと');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 作業表の掃除（記録の正は access_logs）
-- ---------------------------------------------------------------------
RESET ROLE;
INSERT INTO mcp_daily_reads (study_id, user_id, read_date, subject_id)
VALUES (8, pg_temp.uid('m.dm'), pg_temp.today() - 10, pg_temp.subj(8, '01-001'));
INSERT INTO mcp_daily_read_totals (study_id, user_id, read_date, subjects)
VALUES (8, pg_temp.uid('m.dm'), pg_temp.today() - 10, 1);
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
INSERT INTO k VALUES ('pruned', mcp_daily_reads_prune(8));
SELECT pg_temp.ok(pg_temp.k('pruned') = 1
                  AND (SELECT count(*) FROM mcp_daily_read_totals WHERE study_id = 8 AND read_date < pg_temp.today()) = 0
                  AND (SELECT count(*) FROM mcp_daily_read_totals WHERE study_id = 8 AND read_date = pg_temp.today()) = 2,
                  '⑦ 古い日の作業表だけを消す（今日の数は残る）');
SELECT pg_temp.fails('SELECT mcp_daily_reads_prune(1)', '42501', '⑦ 試験スコープの外は消せない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ 試験スコープと非盲検の接続
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('m.dm', '{1}', 'mcp');
SELECT pg_temp.ok((SELECT count(*) FROM mcp_plans WHERE study_id = 8) = 0
                  AND (SELECT count(*) FROM mcp_daily_read_totals WHERE study_id = 8) = 0,
                  '⑧ 他の試験の plan・読み取り数は見えない');
SELECT pg_temp.fails($$SELECT pg_temp.apply(6)$$, '42501', '⑧ 試験スコープの外の plan は apply できない');
SELECT pg_temp.ok((SELECT count(*) FROM mcp_plan_tools) = 6, '⑧ plan のツールの一覧はアプリから読める');
COMMIT;
RESET ROLE;
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
SELECT pg_temp.fails('SELECT count(*) FROM mcp_plans', '42501', '⑧ 非盲検の接続は plan を読めない');
SELECT pg_temp.fails($$SELECT mcp_plan_apply(8, 'x', 'y')$$, '42501', '⑧ 非盲検の接続は apply できない');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑨ プロトコル原本の受け渡し（protocol_get の 5 分・1 回かぎりの URL。DS-03 決定 16。2026-12-14）
--   トークン t1〜t5 の SHA-256 で発行する（アプリはトークンを持たず、SHA-256 だけを渡す）
-- ---------------------------------------------------------------------
CREATE FUNCTION pg_temp.tk(p_name text) RETURNS bytea
LANGUAGE sql IMMUTABLE AS $$ SELECT sha256(convert_to('架空のトークン ' || p_name, 'UTF8')) $$;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
INSERT INTO protocol_documents (study_id, doc_kind, protocol_version, file_name, content_type, byte_size, sha256, storage_key) VALUES
  (8, 'protocol', '1.0', 'p.pdf', 'application/pdf', 10, sha256(convert_to('架空の原本 1.0', 'UTF8')), 'protocols/8/p1'),
  (8, 'protocol', '1.0', 'p.docx', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 10,
   sha256(convert_to('架空の原本 1.0 docx', 'UTF8')), 'protocols/8/p2');
INSERT INTO k SELECT 'pd' || right(storage_key, 1), id FROM protocol_documents WHERE study_id = 8;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
UPDATE protocol_documents SET scan_status = 'clean' WHERE id = pg_temp.k('pd1');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}');
SELECT pg_temp.fails($$SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t0'))$$, '42501',
                     '⑨ 画面の経路では URL を作れない', 'PROTOCOL_DOWNLOAD_CHANNEL%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.crc', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t0'))$$, '42501',
                     '⑨ study.read のない利用者は URL を作れない', 'PROTOCOL_DOWNLOAD_PERMISSION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{1}', 'mcp');
SELECT pg_temp.fails($$SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t0'))$$, '23514',
                     '⑨ 試験スコープの外の原本は URL を作れない', 'PROTOCOL_DOWNLOAD_NOT_FOUND%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT protocol_download_issue(pg_temp.k('pd2'), pg_temp.tk('t0'))$$, '55000',
                     '⑨ 検査待ちの原本は URL を作れない', 'PROTOCOL_DOWNLOAD_STATE%');
SELECT pg_temp.ok((SELECT e >= now() + interval '5 minutes' AND e <= clock_timestamp() + interval '5 minutes'
                     FROM (SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t1')) AS e) x),
                  '⑨ MCP の経路で study.read のある利用者は、5 分の期限の URL を作れる');
SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t2'));
SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t4'));
SELECT pg_temp.fails($$SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t1'))$$, '23505', '⑨ 同じトークンは 2 度作れない');
SELECT pg_temp.fails('SELECT count(*) FROM protocol_download_tokens', '42501', '⑨ アプリは URL の表を読めない（関数だけが読み書きする）');
SELECT pg_temp.fails($$UPDATE protocol_download_tokens SET used_at = NULL$$, '42501', '⑨ アプリは URL の表を書けない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t3'));
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT bool_and(expires_at = issued_at + interval '5 minutes' AND used_at IS NULL AND request_id ~ '^req_8')
                     AND count(*) = 4 AND count(*) FILTER (WHERE user_id = pg_temp.uid('m.dm')) = 3
                     FROM protocol_download_tokens WHERE study_id = 8),
                  '⑨ URL は発行した利用者・要求 ID と 5 分の期限で記録する');
UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.ok(protocol_download_issue(pg_temp.k('pd1'), pg_temp.tk('t5')) IS NOT NULL,
                  '⑨ 本番でも URL を作れる（公開パッケージで受け取った原本。2026-12-14 のユーザーの決定）');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';
SET ROLE edc_app;

BEGIN;
SELECT pg_temp.ctx('system', '{}', 'web');
SELECT pg_temp.ok((SELECT user_id = pg_temp.uid('m.dm') AND study_id = 8 FROM protocol_download_lookup(pg_temp.tk('t1'))),
                  '⑨ URL の持ち主と試験を引ける（ログインなしの取り出しの最初）');
SELECT pg_temp.ok((SELECT count(*) FROM protocol_download_lookup(pg_temp.tk('tx'))) = 0, '⑨ 知らない URL は引けない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT * FROM protocol_download_redeem(pg_temp.tk('t1'))$$, '42501',
                     '⑨ URL を発行した利用者のほかの文脈では取り出せない', 'PROTOCOL_DOWNLOAD_CONTEXT%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.ok((SELECT storage_key = 'protocols/8/p1' AND file_name = 'p.pdf'
                          AND sha256 = encode(sha256(convert_to('架空の原本 1.0', 'UTF8')), 'hex')
                     FROM protocol_download_redeem(pg_temp.tk('t1'))),
                  '⑨ 取り出すと原本の保存場所・名前・SHA-256 を返す');
SELECT pg_temp.fails($$SELECT * FROM protocol_download_redeem(pg_temp.tk('t1'))$$, '55000',
                     '⑨ 2 回目は取り出せない（1 回かぎり）', 'PROTOCOL_DOWNLOAD_USED%');
SELECT pg_temp.ok((SELECT count(*) FROM protocol_download_lookup(pg_temp.tk('t1'))) = 0, '⑨ 使った URL は引けない');
SELECT pg_temp.fails($$SELECT * FROM protocol_download_redeem(pg_temp.tk('tx'))$$, '23514', '⑨ 知らない URL は取り出せない',
                     'PROTOCOL_DOWNLOAD_TOKEN%');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM access_logs
                    WHERE study_id = 8 AND event = 'protocol_download' AND actor_id = pg_temp.uid('m.dm') AND channel = 'mcp'
                      AND tool = 'protocol_get' AND filters ->> 'protocol_version' = '1.0' AND filters ->> 'kind' = 'protocol'
                      AND filters ->> 'issued_request_id' ~ '^req_8' AND returned ->> 'file_name' = 'p.pdf'
                      AND returned ->> 'sha256' = encode(sha256(convert_to('架空の原本 1.0', 'UTF8')), 'hex')) = 1,
                  '⑨ 取り出しはアクセスログ protocol_download に 1 件残る');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 8 AND action LIKE 'protocol%') = 0,
                  '⑨ 監査証跡には残さない（原本は変わらないため。ユーザーの決定）');
-- 期限: 発行から 5 分を過ぎた URL（DB の上で 6 分前に発行したことにする）
UPDATE protocol_download_tokens SET issued_at = issued_at - interval '6 minutes', expires_at = expires_at - interval '6 minutes'
 WHERE token_sha256 = pg_temp.tk('t2');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.ok((SELECT count(*) FROM protocol_download_lookup(pg_temp.tk('t2'))) = 0, '⑨ 期限を過ぎた URL は引けない');
SELECT pg_temp.fails($$SELECT * FROM protocol_download_redeem(pg_temp.tk('t2'))$$, '55000', '⑨ 期限（5 分）を過ぎた URL は取り出せない',
                     'PROTOCOL_DOWNLOAD_EXPIRED%');
COMMIT;
-- 発行の後にロールを外した・原本を取り下げた
BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
UPDATE role_assignments SET revoked_at = now(), revoked_by = 1, revoke_reason = '架空の取り消し（テスト）'
 WHERE study_id = 8 AND user_id = pg_temp.uid('m.dm') AND revoked_at IS NULL;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT * FROM protocol_download_redeem(pg_temp.tk('t4'))$$, '42501',
                     '⑨ 発行の後に study.read を外された利用者は取り出せない', 'PROTOCOL_DOWNLOAD_PERMISSION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}');
UPDATE protocol_documents SET withdrawn_at = now(), withdraw_reason = '架空の取り下げ（テスト）' WHERE id = pg_temp.k('pd1');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.fails($$SELECT * FROM protocol_download_redeem(pg_temp.tk('t3'))$$, '55000',
                     '⑨ 発行の後に取り下げた原本は取り出せない', 'PROTOCOL_DOWNLOAD_STATE%');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM protocol_download_tokens WHERE study_id = 8 AND used_at IS NOT NULL) = 1
                  AND (SELECT count(*) FROM access_logs WHERE study_id = 8 AND event = 'protocol_download') = 1,
                  '⑨ 取り出せなかった URL は使った印もアクセスログも残さない');


-- ---------------------------------------------------------------------
-- ⑩ 本人確認待ちの招待（DS-02 9.2。2026-12-19 のユーザーの決定）。AI は行を残すだけ。決めるのは画面で人（user.manage）
--   m.dm2 に試験全体の利用者の管理（M_UM）、m.pi に施設 01 に限った利用者の管理（M_PIUM）を足す
-- ---------------------------------------------------------------------
RESET ROLE;
CREATE FUNCTION pg_temp.pinv(p_email text, p_role text, p_site boolean, p_cr bigint DEFAULT NULL) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO pending_invitations (study_id, email, name_ja, role_id, site_id, reason, change_request_id)
  SELECT 8, p_email, '架空 ' || p_email, r.id, CASE WHEN p_site THEN pg_temp.site('架空MCP病院', 8) END, 'AI で施設の担当者を招待するため', p_cr
    FROM roles r WHERE r.study_id = 8 AND r.code = p_role
  RETURNING id
$$;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{8}', 'system');
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES
  (8, 'M_UM', '架空 利用者の管理', '{study.read,user.manage}'),
  (8, 'M_PIUM', '架空 施設の利用者の管理', '{user.manage}');
INSERT INTO roles (study_id, code, name_ja, permissions, site_scoped) VALUES (8, 'M_SCRC', '架空 施設の CRC', '{data.entry}', true);
INSERT INTO roles (study_id, code, name_ja, permissions, active) VALUES (8, 'M_OLD', '架空 使用終了のロール', '{study.read}', false);
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('m.dm2'), 8, NULL::bigint, id, 1 FROM roles WHERE study_id = 8 AND code = 'M_UM'
UNION ALL
SELECT pg_temp.uid('m.pi'), 8, pg_temp.site('架空MCP病院', 8), id, 1 FROM roles WHERE study_id = 8 AND code = 'M_PIUM';
-- 招待した後のアカウント（Identity::Invite が作るもの。架空）
INSERT INTO users (login, email, name_ja, status) VALUES ('n.crc@example.invalid', 'N.CRC@example.invalid', '架空 新しい CRC', 'invited');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.plan(41, 'user_plan');
SELECT pg_temp.plan(42, 'user_plan');
SELECT pg_temp.plan(43, 'site_plan');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('a@example.invalid', 'M_CRC', true)$$, '42501', '⑩ MCP は apply の外では本人確認待ちを作れない',
                     '%apply した plan%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.apply(43);
SELECT pg_temp.fails($$SELECT pg_temp.pinv('a@example.invalid', 'M_CRC', true)$$, '42501', '⑩ site_plan の apply の中では作れない',
                     '%apply した plan%');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.apply(41);
INSERT INTO k VALUES ('pa', pg_temp.pinv('a@example.invalid', 'M_CRC', true)),
                     ('pn', pg_temp.pinv('n.crc@example.invalid', 'M_CRC', true)),
                     ('pw', pg_temp.pinv('w@example.invalid', 'M_MON', false));
SELECT pg_temp.ok((SELECT channel = 'mcp' AND origin = 'ai_assisted' AND mcp_plan_id = pg_temp.pn(41) AND created_by = pg_temp.uid('m.dm2')
                          AND change_request_id IS NULL AND status = 'pending'
                     FROM pending_invitations WHERE id = pg_temp.k('pa')),
                  '⑩ user_plan の apply の中で本人確認待ちを作れる（経路・AI 支援・plan・作った人は DB が入れる）');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('A@EXAMPLE.invalid', 'M_CRC', true)$$, '23505', '⑩ 同じ人（メールの大小文字は問わない）・ロール・施設の待ちは 1 つ');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('b@example.invalid', 'M_SCRC', false)$$, '23514', '⑩ 施設単位のロールは施設を指定する',
                     '%施設を指定%');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('b@example.invalid', 'M_OLD', false)$$, '23514', '⑩ 使用終了のロールでは作れない',
                     '%使用中のロール%');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'cancelled', cancel_reason = '不要' WHERE id = pg_temp.k('pa')$$, '42501',
                     '⑩ MCP は決められない（招待・取り消しは画面で人）', '%画面で人%');
COMMIT;

-- 画面からは、このトランザクションで本人が承認した利用者の一括の申請からだけ作れる（本番の承認）
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}', 'mcp');
SELECT pg_temp.apply(42);
INSERT INTO change_requests (study_id, kind, summary, payload, payload_sha256, change_reason)
VALUES (8, 'user_bulk', '{"invite": 1}', '{"rows": [], "changes": []}', sha256(convert_to('u', 'UTF8')), 'AI で施設の担当者を招待するため');
INSERT INTO k SELECT 'ucr', id FROM change_requests WHERE study_id = 8 AND kind = 'user_bulk' AND mcp_plan_id = pg_temp.pn(42);
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('c@example.invalid', 'M_MON', false)$$, '42501', '⑩ 画面からは申請なしでは作れない',
                     '%このトランザクションで承認%');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('c@example.invalid', 'M_MON', false, pg_temp.k('ucr'))$$, '42501', '⑩ 承認待ちの申請からは作れない',
                     '%このトランザクションで承認%');
UPDATE change_requests SET status = 'approved' WHERE id = pg_temp.k('ucr');
INSERT INTO k VALUES ('pc', pg_temp.pinv('c@example.invalid', 'M_MON', false, pg_temp.k('ucr')));
SELECT pg_temp.ok((SELECT channel = 'web' AND origin = 'human' AND mcp_plan_id = pg_temp.pn(42) AND change_request_id = pg_temp.k('ucr')
                     FROM pending_invitations WHERE id = pg_temp.k('pc')),
                  '⑩ このトランザクションで承認した申請からは作れる（plan は申請の plan）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}');
SELECT pg_temp.fails($$SELECT pg_temp.pinv('d@example.invalid', 'M_MON', false, pg_temp.k('ucr'))$$, '42501',
                     '⑩ 前のトランザクションで承認した申請からは作れない', '%このトランザクションで承認%');
COMMIT;

-- 決めるのは画面の人で、user.manage（施設の行は施設に限った付与でもよい）
BEGIN;
SELECT pg_temp.ctx('m.mon', '{8}');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'cancelled', cancel_reason = '不要になった' WHERE id = pg_temp.k('pa')$$, '42501',
                     '⑩ user.manage のない人は取り消せない', '%user.manage%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.pi', '{8}');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'cancelled', cancel_reason = '不要になった' WHERE id = pg_temp.k('pw')$$, '42501',
                     '⑩ 施設に限った利用者の管理では、施設のない行を決められない', '%user.manage%');
UPDATE pending_invitations SET status = 'cancelled', cancel_reason = '別の担当者に替えた' WHERE id = pg_temp.k('pa');
SELECT pg_temp.ok((SELECT status = 'cancelled' AND decided_by = pg_temp.uid('m.pi') AND decided_at IS NOT NULL
                     FROM pending_invitations WHERE id = pg_temp.k('pa')),
                  '⑩ 施設に限った利用者の管理で、その施設の行を取り消せる（決めた人・日時は DB が入れる）');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'cancelled', cancel_reason = 'もう一度' WHERE id = pg_temp.k('pa')$$, '55000',
                     '⑩ 決めた行は変えられない', '%決定済み%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{8}');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'cancelled' WHERE id = pg_temp.k('pw')$$, '23514', '⑩ 取り消しは理由と組');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'invited', user_id = pg_temp.uid('n.crc@example.invalid') WHERE id = pg_temp.k('pn')$$,
                     '23514', '⑩ 招待した印は、そのアカウントにこの行のロール・施設の付与があるときだけ', '%付与がありません%');
SELECT pg_temp.fails($$UPDATE pending_invitations SET status = 'invited', user_id = pg_temp.uid('m.crc') WHERE id = pg_temp.k('pn')$$,
                     '23514', '⑩ メールの違うアカウントでは招待した印を付けられない', '%付与がありません%');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('n.crc@example.invalid'), 8, pg_temp.site('架空MCP病院', 8), id, pg_temp.uid('m.dm2') FROM roles WHERE study_id = 8 AND code = 'M_CRC';
UPDATE pending_invitations SET status = 'invited', user_id = pg_temp.uid('n.crc@example.invalid') WHERE id = pg_temp.k('pn');
SELECT pg_temp.ok((SELECT status = 'invited' AND decided_by = pg_temp.uid('m.dm2') FROM pending_invitations WHERE id = pg_temp.k('pn')),
                  '⑩ 同じトランザクションで付与した後なら招待した印を付けられる（メールの大小文字は問わない）');
SELECT pg_temp.fails($$UPDATE pending_invitations SET email = 'x@example.invalid' WHERE id = pg_temp.k('pw')$$, '42501',
                     '⑩ メールなどの中身は変えられない（列の権限）');
SELECT pg_temp.fails($$DELETE FROM pending_invitations WHERE id = pg_temp.k('pw')$$, '42501', '⑩ 行は消せない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('m.dm2', '{}');
SELECT pg_temp.ok((SELECT count(*) FROM pending_invitations) = 0, '⑩ 試験スコープの外の行は見えない');
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
