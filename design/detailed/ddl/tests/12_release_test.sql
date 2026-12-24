-- =====================================================================
-- 12_release_test.sql  UAT 展開・公開・移行の DDL のテスト（DS-11 16 章 ①〜⑬）
--
-- 実行: 11_signatures_test.sql の後に 11_release.sql を当ててから（run_tests.ps1）、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。環境は UAT から始める。
--       試験 21（UAT 側: 展開・前提条件・パッケージ・結果の記録）・試験 22（本番側: 取り込み・承認・移行・却下）をこのテストで作る。
--       試験 22 の間は edc_environment を production に切り替え、手で組んだ manifest を取り込む。最後に uat へ戻す。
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
         set_config('app.study_ids', '{21,22}', true),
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

CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
CREATE TEMP TABLE kt (name text PRIMARY KEY, v text);
CREATE TEMP TABLE fsnap (id bigint PRIMARY KEY, updated_at timestamptz, updated_by bigint, lock_version integer, entry_status text,
                         values_sum bigint);
GRANT SELECT, INSERT ON k, kt, fsnap TO edc_app, edc_owner;
GRANT DELETE ON fsnap TO edc_app;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;
CREATE FUNCTION pg_temp.kt(p_name text) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT v FROM kt WHERE name = p_name $$;

-- 試験の定義（架空）: V1 に DM・VS（p_ae なら AE も）。VS.SYSBP のラベルを p_label で変える
CREATE FUNCTION pg_temp.spec(p_oid text, p_pv text, p_label text DEFAULT 'SBP', p_ae boolean DEFAULT false) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'spec_version', '0.1',
    'study', jsonb_build_object('oid', p_oid, 'name', '架空試験 ' || p_oid,
                                'protocol', jsonb_build_object('number', 'P-' || p_oid, 'version', p_pv),
                                'regulatory_category', 'non_gcp', 'blinding', 'open', 'languages', '["ja"]'::jsonb,
                                'signatures', '{"enabled": true, "level": "subject"}'::jsonb),
    'codelists', '[{"oid": "CL.SEX", "items": [{"code": "M"}, {"code": "F"}]}]'::jsonb,
    'events', jsonb_build_array(jsonb_build_object('oid', 'V1', 'type', 'scheduled',
                                                   'forms', CASE WHEN p_ae THEN '["DM", "VS", "AE"]'::jsonb ELSE '["DM", "VS"]'::jsonb END)),
    'forms', jsonb_build_array(
               '{"oid": "DM", "item_groups": [{"oid": "DM", "items": [{"oid": "BRTHDAT"}, {"oid": "SEX", "codelist": "CL.SEX"}]}]}'::jsonb,
               jsonb_build_object('oid', 'VS', 'item_groups', jsonb_build_array(jsonb_build_object('oid', 'VS', 'items',
                 jsonb_build_array(jsonb_build_object('oid', 'SYSBP', 'label', p_label), '{"oid": "DIABP"}'::jsonb)))))
             || CASE WHEN p_ae THEN '[{"oid": "AE", "item_groups": [{"oid": "AE", "repeating": true, "items": [{"oid": "AETERM"}]}]}]'::jsonb
                     ELSE '[]'::jsonb END,
    'edit_checks', '[{"oid": "EC.VS.001", "target": "VS.SYSBP", "assert": "VS.SYSBP < 250", "message": "架空の範囲"}]'::jsonb)
$$;
CREATE FUNCTION pg_temp.yaml(p_spec jsonb) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'yaml: ' || p_spec::text $$;
-- ロール（OI-A11）を spec に足す。準備のロール（R_REQ・R_APP・R_ENT・R_INV・R_DM）に対して
--   p_roles: new = R_ENT・R_INV を施設単位に、R_INV の名前を変え、R_DM を使用終了にし、R_MON を足す（R_REQ は権限の並びだけ違う）
--            back = new の R_DM の使用終了を外す、missing = new から R_DM を除く、conflict = R_DM（全施設の付与あり）を施設単位にする
CREATE FUNCTION pg_temp.access(p_spec jsonb, p_roles text) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT p_spec
         || jsonb_build_object('roles',
              '[{"code": "R_REQ", "name": "架空 定義担当", "permissions": ["release.request", "spec.define"]},
                {"code": "R_APP", "name": "架空 公開承認", "permissions": ["release.approve"]}]'::jsonb
              || CASE p_roles WHEN 'conflict' THEN
                   '[{"code": "R_ENT", "name": "架空 入力担当", "permissions": ["data.entry", "query.read", "query.answer"]},
                     {"code": "R_INV", "name": "架空 責任医師", "permissions": ["data.entry", "form.sign", "query.read", "query.answer"]},
                     {"code": "R_DM", "name": "架空 DM", "site_scoped": true, "permissions": ["query.read", "query.raise", "form.lock"]}]'::jsonb
                 ELSE
                   '[{"code": "R_ENT", "name": "架空 入力担当", "site_scoped": true, "permissions": ["data.entry", "query.read", "query.answer"]},
                     {"code": "R_INV", "name": {"ja": "架空 責任医師（PI）", "en": "Fictional PI"}, "site_scoped": true,
                      "permissions": ["data.entry", "form.sign", "query.read", "query.answer"]}]'::jsonb
                   || CASE p_roles
                        WHEN 'new' THEN '[{"code": "R_DM", "name": "架空 DM", "permissions": ["query.read", "query.raise", "form.lock"],
                                           "retired": {"reason": "架空: DM の作業は R_MON に移す"}}]'::jsonb
                        WHEN 'back' THEN '[{"code": "R_DM", "name": "架空 DM", "permissions": ["query.read", "query.raise", "form.lock"]}]'::jsonb
                        ELSE '[]'::jsonb END
                   || '[{"code": "R_MON", "name": "架空 モニター", "permissions": ["query.read", "query.raise"]}]'::jsonb
                 END)
$$;
-- 試験のロールの状態（コード:有効:施設単位:英名）
CREATE FUNCTION pg_temp.roles_state(p_study bigint) RETURNS text[]
LANGUAGE sql STABLE AS $$
  SELECT array_agg(code || ':' || active || ':' || site_scoped || ':' || coalesce(name_en, '-') ORDER BY code COLLATE "C")
    FROM roles WHERE study_id = p_study
$$;

-- 下書きの改訂を作る（アプリの spec_apply の代わり。作成者は文脈の利用者）
CREATE FUNCTION pg_temp.draft(p_study bigint, p_spec jsonb) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  ds integer;
  d  bigint;
BEGIN
  SELECT coalesce(max(seq), 0) + 1 INTO ds FROM study_versions WHERE study_id = p_study AND kind = 'draft';
  INSERT INTO study_versions (study_id, kind, seq, based_on_id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
  VALUES (p_study, 'draft', ds, (SELECT id FROM study_versions WHERE study_id = p_study AND kind = 'draft' AND seq = ds - 1),
          '0.1', pg_temp.yaml(p_spec), p_spec, sha256(convert_to(pg_temp.yaml(p_spec), 'UTF8')), sha256(convert_to(p_spec::text, 'UTF8')),
          '架空の定義の改訂 ' || ds)
  RETURNING id INTO d;
  RETURN d;
END $$;
-- 要素（内容の文字列のハッシュ）
CREATE FUNCTION pg_temp.el(p_study bigint, p_ver bigint, p_key text, p_content text, p_origin text DEFAULT NULL) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO spec_elements (study_id, version_id, element_key, element_kind, content_sha256, declared_origin)
  VALUES (p_study, p_ver, p_key, split_part(p_key, ':', 1), sha256(convert_to(p_content, 'UTF8')), p_origin);
$$;
-- 承認のレビュー（改訂の未レビューの要素すべて）
CREATE FUNCTION pg_temp.approve(p_study bigint, p_ver bigint) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  rid bigint;
BEGIN
  INSERT INTO spec_reviews (study_id, version_id, result) VALUES (p_study, p_ver, 'approved') RETURNING id INTO rid;
  INSERT INTO spec_review_items (study_id, review_id, element_key, content_sha256)
  SELECT s.study_id, rid, s.element_key, e.content_sha256
    FROM spec_element_review_status s JOIN spec_elements e USING (study_id, version_id, element_key)
   WHERE s.study_id = p_study AND s.version_id = p_ver AND s.needs_review;
  RETURN rid;
END $$;
-- UAT の試行を終える（不一致の数を指定）
CREATE FUNCTION pg_temp.trial(p_study bigint, p_mismatches integer) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  r bigint;
BEGIN
  INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (p_study, 'uat_trial', edc_study_version_id(p_study)) RETURNING id INTO r;
  UPDATE check_runs SET status = 'running' WHERE id = r;
  UPDATE check_runs SET status = 'done', evaluated = 5, mismatches = p_mismatches WHERE id = r;
  RETURN r;
END $$;
CREATE FUNCTION pg_temp.pre(p_study bigint, p_ver bigint, p_name text) RETURNS boolean
LANGUAGE sql STABLE AS $$ SELECT ok FROM release_preconditions(p_study, p_ver) WHERE name = p_name $$;
CREATE FUNCTION pg_temp.pkg(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'pkg_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.uat(p_study bigint, p_seq integer) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_versions WHERE study_id = p_study AND kind = 'uat' AND seq = p_seq $$;
CREATE FUNCTION pg_temp.pub(p_study bigint, p_label text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_versions WHERE study_id = p_study AND kind = 'published' AND version_label = p_label $$;
CREATE FUNCTION pg_temp.audits(p_study bigint, p_action text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT count(*) FROM audit_events WHERE study_id = p_study AND action = p_action $$;

-- MCP の plan（release_plan）を作り apply する（plan の番号を返す）
CREATE FUNCTION pg_temp.mcp_apply(p_study bigint, p_n integer, p_tool text DEFAULT 'release_plan') RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  p mcp_plans;
BEGIN
  INSERT INTO mcp_plans (study_id, number, tool, input, base, changes, validation, applicable, client)
  VALUES (p_study, 'pln_R' || lpad(p_n::text, 25, '0'), p_tool, '{"target": "uat"}', '{}', '[]', '{"errors": [], "warnings": []}', true,
          'test-client 0.0')
  RETURNING * INTO p;
  RETURN (mcp_plan_apply(p_study, p.number, p.digest)).number;
END $$;

-- セッションと署名の再認証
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
CREATE FUNCTION pg_temp.ss(p_study bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = '01' $$;
CREATE FUNCTION pg_temp.ev(p_study bigint, p_subject bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM event_instances WHERE study_id = p_study AND subject_id = p_subject AND event_oid = 'V1' $$;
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
CREATE FUNCTION pg_temp.setv(p_study bigint, p_fi bigint, p_group text, p_item text, p_value text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('app.reason', '架空の転記ミスの訂正', true);
  UPDATE item_data SET value = p_value WHERE study_id = p_study AND form_instance_id = p_fi AND group_oid = p_group AND row_no = 1 AND item_oid = p_item;
  PERFORM set_config('app.reason', '', true);
END $$;
-- 症例を登録し V1 の DM・VS を入れて入力完了にする（p_no が TEST- ならテスト症例）
CREATE FUNCTION pg_temp.case(p_study bigint, p_no text DEFAULT 'X') RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  s  bigint;
  e  bigint;
  f1 bigint;
  f2 bigint;
BEGIN
  IF p_no LIKE 'TEST-%' THEN
    INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status) VALUES (p_study, pg_temp.ss(p_study), p_no, true, 'enrolled')
    RETURNING id INTO s;
  ELSE
    INSERT INTO subjects (study_id, study_site_id, subject_no, is_test) VALUES (p_study, pg_temp.ss(p_study), p_no, false)
    RETURNING id INTO s;
  END IF;
  INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (p_study, s, 'V1') RETURNING id INTO e;
  f1 := pg_temp.fi(p_study, e, 'DM');
  PERFORM pg_temp.put(p_study, f1, 'DM', 1, 'BRTHDAT', '1970-01-01');
  PERFORM pg_temp.put(p_study, f1, 'DM', 1, 'SEX', 'M');
  PERFORM pg_temp.done(p_study, f1);
  f2 := pg_temp.fi(p_study, e, 'VS');
  PERFORM pg_temp.put(p_study, f2, 'VS', 1, 'SYSBP', '120');
  PERFORM pg_temp.put(p_study, f2, 'VS', 1, 'DIABP', '80');
  PERFORM pg_temp.done(p_study, f2);
  RETURN s;
END $$;
CREATE FUNCTION pg_temp.f(p_study bigint, p_subject bigint, p_form text) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT fi.id FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = p_study AND ei.subject_id = p_subject AND fi.form_oid = p_form ORDER BY fi.id LIMIT 1
$$;
CREATE FUNCTION pg_temp.fver(p_study bigint, p_subject bigint, p_form text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT study_version_id FROM form_instances WHERE study_id = p_study AND id = pg_temp.f(p_study, p_subject, p_form) $$;
-- フォームの記録と値の写し（付け替えの前後の比較用）
CREATE FUNCTION pg_temp.snap(p_study bigint) RETURNS void
LANGUAGE sql AS $$
  DELETE FROM fsnap;
  INSERT INTO fsnap
  SELECT fi.id, fi.updated_at, fi.updated_by, fi.lock_version, fi.entry_status,
         (SELECT coalesce(sum(d.version), 0) + count(d.*) FROM item_data d WHERE d.study_id = fi.study_id AND d.form_instance_id = fi.id)
    FROM form_instances fi WHERE fi.study_id = p_study;
$$;
-- 写しと比べて、版と lock_version（+1）のほかが変わっていないフォームの数
CREATE FUNCTION pg_temp.same_but_version(p_study bigint, p_form text) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT count(*) FROM form_instances fi JOIN fsnap s ON s.id = fi.id
   WHERE fi.study_id = p_study AND fi.form_oid = p_form
     AND fi.updated_at = s.updated_at AND fi.updated_by = s.updated_by AND fi.entry_status = s.entry_status
     AND fi.lock_version = s.lock_version + 1
     AND s.values_sum = (SELECT coalesce(sum(d.version), 0) + count(d.*) FROM item_data d WHERE d.study_id = fi.study_id AND d.form_instance_id = fi.id)
$$;
CREATE FUNCTION pg_temp.qraise(p_study bigint, p_n integer, p_fi bigint, p_group text, p_item text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text)
  VALUES (p_study, 'qry_' || lpad(p_n::text, 26, '0'), 'dm', p_fi, p_group, 1, p_item, '{"ja": "架空の確認です。ご確認ください。"}')
  RETURNING id
$$;

-- 本番が受け取る manifest（UAT で作ったものの代わりに手で組む）。p_extra で一部を差し替える
CREATE FUNCTION pg_temp.mf(p_n integer, p_expected text, p_base text, p_spec jsonb, p_changes jsonb, p_authors jsonb,
                           p_extra jsonb DEFAULT '{}') RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT (jsonb_build_object(
    'format', 'edcpkg/1',
    'package', pg_temp.pkg(p_n),
    'study', jsonb_build_object('oid', p_spec #>> '{study,oid}'),
    'version', jsonb_build_object('expected_label', p_expected, 'base_label', p_base, 'uat_seq', p_n, 'draft_seq', p_n,
                                  'protocol_version', p_spec #>> '{study,protocol,version}'),
    'files', jsonb_build_object('spec.yaml', encode(sha256(convert_to(pg_temp.yaml(p_spec), 'UTF8')), 'hex'),
                                'spec.json', encode(sha256(convert_to(p_spec::text, 'UTF8')), 'hex')),
    'requested_by', 'rel.dev',
    'requested_at', '2026-12-03T00:00:00Z',
    'authors', p_authors,
    'note', '架空の公開 ' || p_expected,
    'uat_trial', '{"check_run_id": 1, "evaluated": 5, "mismatches": 0}'::jsonb,
    'reviews', '{"count": 0, "reviewers": []}'::jsonb,
    'protocol_document', jsonb_build_object('version', p_spec #>> '{study,protocol,version}', 'documents', '[]'::jsonb),
    'changes', p_changes,
    'recheck', jsonb_path_exists(p_changes, '$[*] ? (@.migration == "recheck")')) || p_extra)::text
$$;
CREATE FUNCTION pg_temp.imp(p_manifest text, p_spec jsonb, p_yaml text DEFAULT NULL) RETURNS bigint
LANGUAGE sql AS $$
  SELECT release_import(22, p_manifest, coalesce(p_yaml, pg_temp.yaml(p_spec)), p_spec::text,
                        'arn:aws:kms:ap-northeast-1:000000000000:key/fictional', 'release-inbox/22/' || md5(p_manifest) || '.edcpkg')
$$;
CREATE FUNCTION pg_temp.cr(p_n integer) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT change_request_id FROM release_imports WHERE package_no = pg_temp.pkg(p_n) $$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 21（UAT 側）・22（本番側）・施設・ロールと付与
--   rel.dev  定義の作成者・公開の申請者（release.request）。試験 22 では承認の権限も持つ（申請者は承認できないことを試す）
--   rel.dev2 定義の作成者（release.request）。試験 22 では承認の権限も持つ（作成者は承認できないことを試す）
--   rel.rev  AI 支援要素のレビュー担当   rel.app  本番の承認者（release.approve）
--   rel.crc  施設の入力担当   rel.inv  責任医師（form.sign）   rel.dm  DM（query.raise・form.lock）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO users (login, email, name_ja, name_en, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'Fictional ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['rel.dev', 'rel.dev2', 'rel.rev', 'rel.app', 'rel.crc', 'rel.inv', 'rel.dm']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (21, 'EX-021', '架空試験 21', 'non_gcp', 'open', 10, 'setup'),
  (22, 'EX-022', '架空試験 22', 'non_gcp', 'open', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(21) >= 1 AND edc_create_study_partitions(22) >= 1, '準備 試験 21・22 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded)
SELECT s, r.code, r.name, r.perms, true
  FROM unnest(ARRAY[21, 22]) s
 CROSS JOIN (VALUES ('R_REQ', '架空 定義担当', '{spec.define,release.request}'::text[]),
                    ('R_APP', '架空 公開承認', '{release.approve}'),
                    ('R_ENT', '架空 入力担当', '{data.entry,query.read,query.answer}'),
                    ('R_INV', '架空 責任医師', '{data.entry,form.sign,query.read,query.answer}'),
                    ('R_DM', '架空 DM', '{query.read,query.raise,form.lock}')) r(code, name, perms);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('rel.dm');
INSERT INTO study_sites (study_id, site_code, name_ja) SELECT s, '01', '架空公開病院A' FROM unnest(ARRAY[21, 22]) s;
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), s, CASE WHEN v.site THEN (SELECT site_id FROM study_sites WHERE study_id = s AND name_ja = '架空公開病院A') END,
       (SELECT r.id FROM roles r WHERE r.study_id = s AND r.code = v.r), 1
  FROM unnest(ARRAY[21, 22]) s
 CROSS JOIN (VALUES ('rel.dev', false, 'R_REQ'), ('rel.dev2', false, 'R_REQ'), ('rel.app', false, 'R_APP'),
                    ('rel.crc', true, 'R_ENT'), ('rel.inv', true, 'R_INV'), ('rel.dm', false, 'R_DM')) v(u, site, r);
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(u), 22, NULL, (SELECT r.id FROM roles r WHERE r.study_id = 22 AND r.code = 'R_APP'), 1
  FROM unnest(ARRAY['rel.dev', 'rel.dev2']) u;
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE study_id IN (21, 22)) = 14, '準備 付与 14 件');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('rel.dm');
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling'
 WHERE study_id IN (21, 22);
COMMIT;
RESET ROLE;
SELECT pg_temp.newsess(l) FROM unnest(ARRAY['rel.dev', 'rel.dev2', 'rel.app', 'rel.inv']) l;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ① UAT 版・公開版はアプリが直接作れない（決定 8）。下書きは作れる
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.dev');
INSERT INTO k VALUES ('r1', pg_temp.draft(21, pg_temp.spec('EX-021', '1.0')));
SELECT pg_temp.el(21, pg_temp.k('r1'), 'study', 'S1');
SELECT pg_temp.el(21, pg_temp.k('r1'), 'form:DM', 'DM1', 'ai');
SELECT pg_temp.el(21, pg_temp.k('r1'), 'form:VS', 'VS1');
SELECT pg_temp.ok((SELECT kind = 'draft' AND seq = 1 FROM study_versions WHERE id = pg_temp.k('r1')), '① 下書きの改訂はアプリが作れる');
SELECT pg_temp.fails($$INSERT INTO study_versions (study_id, kind, seq, based_on_id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
                       SELECT 21, 'uat', 1, id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, '架空の直接の展開'
                         FROM study_versions WHERE id = pg_temp.k('r1')$$, '42501',
                     '① アプリは UAT 版を直接作れない', '%UAT 展開・公開の関数だけ%');
SELECT pg_temp.fails($$INSERT INTO study_versions (study_id, kind, seq, version_label, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
                       SELECT 21, 'published', 1, 'v1.0', spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, '架空の直接の公開'
                         FROM study_versions WHERE id = pg_temp.k('r1')$$, '42501',
                     '① アプリは公開版を直接作れない', '%UAT 展開・公開の関数だけ%');
COMMIT;

-- ---------------------------------------------------------------------
-- ② UAT 展開: 権限・経路・環境・版のつながり・フォームの即時の付け替え・監査証跡
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.crc');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の初回展開')$$, '42501', '② release.request がなければ展開できない',
                     '%release.request%');
SELECT pg_temp.ctx('rel.dev');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '短い')$$, '23514', '② リリースの説明は 5 文字以上');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の初回展開', '{"key": "form:DM"}')$$, '23514',
                     '② 変更の一覧は配列', 'RELEASE_CHANGES_INVALID%');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の初回展開', '[{"key": "form:DM", "op": "move", "summary": "x"}]')$$, '23514',
                     '② 変更の op は add・change・remove', 'RELEASE_CHANGES_INVALID%');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の初回展開')$$, '23514',
                     '② 未レビューの AI 支援要素がある下書きは UAT に展開できない（DS-03 決定 14）', '%未レビューの AI 支援要素が 1 件%');
SELECT pg_temp.ctx('rel.rev');
SELECT pg_temp.approve(21, pg_temp.k('r1'));
SELECT pg_temp.ctx('rel.dev');
INSERT INTO k VALUES ('u1', release_deploy_uat(21, NULL, '架空の初回展開'));
SELECT pg_temp.ok((SELECT kind = 'uat' AND seq = 1 AND based_on_id = pg_temp.k('r1') AND created_by = pg_temp.uid('rel.dev')
                          AND change_reason = '架空の初回展開' AND channel = 'web'
                          AND (spec_json, yaml_sha256, json_sha256) = (SELECT spec_json, yaml_sha256, json_sha256 FROM study_versions WHERE id = pg_temp.k('r1'))
                     FROM study_versions WHERE id = pg_temp.k('u1')),
                  '② 最新の下書きから UAT 版 #1 を作る（spec・ハッシュを写し、説明が変更理由）');
SELECT pg_temp.ok(edc_study_version_id(21) = pg_temp.k('u1') AND edc_study_spec(21) #>> '{study,oid}' = 'EX-021',
                  '② UAT の入力に使う版は最新の UAT 版');
-- テスト症例を入れる（UAT 版 #1）
SELECT pg_temp.ctx('rel.crc');
INSERT INTO k VALUES ('t1', pg_temp.case(21, 'TEST-001'));
SELECT pg_temp.ok(pg_temp.fver(21, pg_temp.k('t1'), 'DM') = pg_temp.k('u1'), '② フォームは UAT 版 #1 で作られる');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('rel.dev2');
INSERT INTO k VALUES ('r2', pg_temp.draft(21, pg_temp.spec('EX-021', '1.0', 'SBP 収縮期')));
SELECT pg_temp.el(21, pg_temp.k('r2'), 'study', 'S1');
SELECT pg_temp.el(21, pg_temp.k('r2'), 'form:DM', 'DM1', 'ai');
SELECT pg_temp.el(21, pg_temp.k('r2'), 'form:VS', 'VS2');
SELECT pg_temp.snap(21);
INSERT INTO k VALUES ('u2', release_deploy_uat(21, pg_temp.k('r2'), '架空の 2 回目の展開',
                                               '[{"key": "form:VS", "op": "change", "summary": "SYSBP のラベル"}]'));
SELECT pg_temp.ok((SELECT seq = 2 AND based_on_id = pg_temp.k('r2') AND created_by = pg_temp.uid('rel.dev2') FROM study_versions WHERE id = pg_temp.k('u2')),
                  '② 指定した下書きから UAT 版 #2 を作る');
SELECT pg_temp.ok(pg_temp.fver(21, pg_temp.k('t1'), 'DM') = pg_temp.k('u2') AND pg_temp.fver(21, pg_temp.k('t1'), 'VS') = pg_temp.k('u2'),
                  '② UAT のフォームは展開の中で即時に新しい UAT 版へ付け替わる');
SELECT pg_temp.ok(pg_temp.same_but_version(21, 'DM') = 1 AND pg_temp.same_but_version(21, 'VS') = 1,
                  '② 付け替えで値・入力状態・入力者・更新日時は変わらず、lock_version だけ 1 上がる');
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(status = 'done' AND forms_migrated = 1 AND held_form_ids = '{}')
                          AND bool_and(changed = (form_oid = 'VS') AND migration IS NULL)
                     FROM release_migrations WHERE study_id = 21 AND version_id = pg_temp.k('u2')),
                  '② UAT 展開の移行の記録は OID ごとに done（変更のある OID の印。公開前は分類なし）');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(new_value ->> 'forms' = '2' AND new_value ->> 'draft_seq' = '2' AND new_value ->> 'uat_seq' = '2'
                                               AND reason = '架空の 2 回目の展開')
                     FROM audit_events WHERE study_id = 21 AND action = 'release.deploy_uat' AND target_id = pg_temp.k('u2'))
                  AND pg_temp.audits(21, 'release.migrate_form') = 2,
                  '② 監査証跡 release.deploy_uat（改訂・番号・付け替えたフォーム数）と OID ごとの release.migrate_form');
-- 下書き r3（rel.dev。内容は r2 と同じ）
SELECT pg_temp.ctx('rel.dev');
INSERT INTO k VALUES ('r3', pg_temp.draft(21, pg_temp.spec('EX-021', '1.0', 'SBP 収縮期')));
SELECT pg_temp.el(21, pg_temp.k('r3'), 'study', 'S1');
SELECT pg_temp.el(21, pg_temp.k('r3'), 'form:DM', 'DM1', 'ai');
SELECT pg_temp.el(21, pg_temp.k('r3'), 'form:VS', 'VS2');
COMMIT;

-- MCP: release_plan を apply する中だけで展開できる
BEGIN;
SELECT pg_temp.ctx('rel.dev', 'mcp');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の MCP の展開')$$, '42501', '② MCP からは plan の apply の外では展開できない',
                     '%release_plan%');
SELECT pg_temp.mcp_apply(21, 1, 'spec_plan');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の MCP の展開')$$, '42501', '② spec_plan の apply の中では展開できない',
                     '%release_plan%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev', 'mcp');
SELECT pg_temp.snap(21);
SELECT pg_temp.mcp_apply(21, 2);
INSERT INTO k VALUES ('u3', release_deploy_uat(21, NULL, '架空の MCP の展開'));
SELECT pg_temp.ok((SELECT seq = 3 AND based_on_id = pg_temp.k('r3') AND channel = 'mcp' AND origin = 'ai_assisted'
                          AND mcp_plan_id = 'pln_R' || lpad('2', 25, '0')
                     FROM study_versions WHERE id = pg_temp.k('u3'))
                  AND pg_temp.same_but_version(21, 'DM') = 1 AND pg_temp.fver(21, pg_temp.k('t1'), 'VS') = pg_temp.k('u3'),
                  '② MCP（release_plan の apply）で展開でき、経路・plan が版に残り、フォームも付け替わる');
COMMIT;

-- 本番側の関数は UAT では使えない
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT release_import(21, '{}', 'x', '{}', 'k', 's')$$, '42501', '② 取り込みは本番でだけ', '%本番でだけ%');
SELECT pg_temp.fails($$SELECT release_migrate_form(21, pg_temp.k('u3'), 'DM')$$, '42501', '② 移行の関数は本番でだけ', '%本番でだけ%');
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$SELECT release_approve(21, 1, 0)$$, '42501', '② 承認は本番でだけ', '%本番でだけ%');
SELECT pg_temp.fails($$SELECT release_reject(21, 1, '架空の却下の理由')$$, '42501', '② 却下は本番でだけ', '%本番でだけ%');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ 前提条件（AI 支援要素のレビュー、試行、原本、最新の UAT 版）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.dev');
SELECT pg_temp.ok(pg_temp.pre(21, pg_temp.k('u3'), 'latest_uat') AND NOT pg_temp.pre(21, pg_temp.k('u2'), 'latest_uat'),
                  '③ latest_uat: 申請する UAT 版が最新か');
SELECT pg_temp.ok(pg_temp.pre(21, pg_temp.k('u3'), 'ai_reviewed')
                  AND (SELECT detail ->> 'unreviewed' = '0' FROM release_preconditions(21, pg_temp.k('u3')) WHERE name = 'ai_reviewed'),
                  '③ ai_reviewed: もとの下書きの AI 支援要素がレビュー済みなら満たす（未レビューの下書きは UAT に展開できない。②）');
SELECT pg_temp.ok(NOT pg_temp.pre(21, pg_temp.k('u3'), 'uat_trial'), '③ uat_trial: 試行がなければ満たさない');
SELECT pg_temp.ok(NOT pg_temp.pre(21, pg_temp.k('u3'), 'protocol_document'), '③ protocol_document: 原本がなければ満たさない');
SELECT pg_temp.ok(pg_temp.pre(21, pg_temp.k('u3'), 'no_pending_package') AND pg_temp.pre(21, pg_temp.k('u3'), 'study_open'),
                  '③ no_pending_package・study_open は満たす');
SELECT pg_temp.fails(format($$SELECT release_build_package(21, %L, pg_temp.k('u3'), '架空の初回公開')$$, pg_temp.pkg(1)), '55000',
                     '③ 前提条件を満たさなければパッケージを作れない（満たさない条件を一覧する）',
                     'RELEASE_PRECONDITION%: protocol_document, uat_trial');
-- 試行: 不一致があれば満たさない
INSERT INTO k VALUES ('trial_ng', pg_temp.trial(21, 1));
SELECT pg_temp.ok(NOT pg_temp.pre(21, pg_temp.k('u3'), 'uat_trial'), '③ uat_trial: 最後に終わった試行に不一致があれば満たさない');
-- 原本: 検査待ちでは満たさない
INSERT INTO protocol_documents (study_id, doc_kind, protocol_version, file_name, content_type, byte_size, sha256, storage_key)
VALUES (21, 'protocol', '1.0', 'protocol_EX-021_v1.0.pdf', 'application/pdf', 1000, sha256(convert_to('架空の原本 1.0', 'UTF8')), 'protocols/21/a');
SELECT pg_temp.ok(NOT pg_temp.pre(21, pg_temp.k('u3'), 'protocol_document'), '③ protocol_document: 検査待ちの原本では満たさない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev');
UPDATE protocol_documents SET scan_status = 'clean' WHERE storage_key = 'protocols/21/a';
INSERT INTO k VALUES ('trial_ok', pg_temp.trial(21, 0));
SELECT pg_temp.ok(pg_temp.pre(21, pg_temp.k('u3'), 'protocol_document') AND pg_temp.pre(21, pg_temp.k('u3'), 'uat_trial'),
                  '③ 検査済みの原本と、不一致 0 件の最後の試行で満たす');
SELECT pg_temp.ok((SELECT bool_and(ok) FROM release_preconditions(21, pg_temp.k('u3'))), '③ すべての前提条件を満たす');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ パッケージ: manifest の内容・作成者・番号、一度に 1 件、送付と結果は 1 回だけ、番号の照合、UAT 側の公開版
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.crc');
SELECT pg_temp.fails(format($$SELECT release_build_package(21, %L, pg_temp.k('u3'), '架空の初回公開')$$, pg_temp.pkg(1)), '42501',
                     '④ release.request がなければパッケージを作れない', '%release.request%');
SELECT pg_temp.ctx('rel.dev');
SELECT pg_temp.fails($$SELECT release_build_package(21, 'pkg_x', pg_temp.k('u3'), '架空の初回公開')$$, '23514', '④ パッケージ ID は pkg_ ＋ ULID');
SELECT pg_temp.fails(format($$SELECT release_build_package(21, %L, pg_temp.k('u3'), '架空の初回公開',
                              '[{"key": "item:VS", "op": "change", "summary": "x"}]')$$, pg_temp.pkg(1)), '23514',
                     '④ 変更のキーは要素のキーの形', 'RELEASE_CHANGES_INVALID%');
INSERT INTO kt VALUES ('m1', release_build_package(21, pg_temp.pkg(1), pg_temp.k('u3'), '架空の初回公開')::text);
SELECT pg_temp.ok((SELECT m ->> 'format' = 'edcpkg/1' AND m ->> 'package' = pg_temp.pkg(1) AND m #>> '{study,oid}' = 'EX-021'
                          AND m #>> '{version,expected_label}' = 'v1.0' AND m #> '{version,base_label}' = 'null'::jsonb
                          AND m #>> '{version,uat_seq}' = '3' AND m #>> '{version,draft_seq}' = '3' AND m #>> '{version,protocol_version}' = '1.0'
                          AND m #>> '{files,spec.yaml}' = encode(v.yaml_sha256, 'hex') AND m #>> '{files,spec.json}' = encode(v.json_sha256, 'hex')
                          AND m ->> 'requested_by' = 'rel.dev' AND m ->> 'note' = '架空の初回公開'
                          AND m -> 'changes' = '[]'::jsonb AND m -> 'recheck' = 'false'::jsonb
                     FROM (SELECT pg_temp.kt('m1')::jsonb AS m) x, study_versions v WHERE v.id = pg_temp.k('u3')),
                  '④ manifest: 形式・パッケージ・試験・番号（最初は v1.0、基準なし）・UAT 版と下書きの番号・ファイルのハッシュ・申請者・説明');
SELECT pg_temp.ok((SELECT m -> 'authors' = '["rel.dev", "rel.dev2"]'::jsonb
                          AND m #>> '{reviews,count}' = '1' AND m #> '{reviews,reviewers}' = '["rel.rev"]'::jsonb
                          AND m #>> '{uat_trial,check_run_id}' = pg_temp.k('trial_ok')::text AND m #>> '{uat_trial,mismatches}' = '0'
                          AND m #>> '{protocol_document,version}' = '1.0'
                          AND m #>> '{protocol_document,documents,0,sha256}' = encode(sha256(convert_to('架空の原本 1.0', 'UTF8')), 'hex')
                          AND (m #> '{protocol_document,documents,0}') ? 'document_date' -- 本番で原本を登録するとき（2026-12-14）
                     FROM (SELECT pg_temp.kt('m1')::jsonb AS m) x),
                  '④ manifest: 作成者（前の公開版より後の全改訂の人・重複なし・昇順）・レビュー・最後の試行・原本');
SELECT pg_temp.ok((SELECT uat_version_id = pg_temp.k('u3') AND base_version_id IS NULL AND expected_label = 'v1.0' AND created_by = pg_temp.uid('rel.dev')
                          AND sent_at IS NULL AND result IS NULL FROM release_packages WHERE package_no = pg_temp.pkg(1))
                  AND pg_temp.audits(21, 'release.package_build') = 1,
                  '④ パッケージの記録と監査証跡 release.package_build');
SELECT pg_temp.fails(format($$SELECT release_build_package(21, %L, pg_temp.k('u3'), '架空の 2 件目')$$, pg_temp.pkg(2)), '55000',
                     '④ 結果を記録していないパッケージがあれば次は作れない（一度に 1 件）', 'RELEASE_PRECONDITION%no_pending_package%');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'published', 'v1.0', NULL)$$, pg_temp.pkg(1)), '55000',
                     '④ 送付を記録していないパッケージは公開済みにできない', 'RELEASE_NOT_SENT%');
SELECT pg_temp.fails(format($$SELECT release_package_sent(21, %L, 'xyz', 'key-1', 'inbox/1')$$, pg_temp.pkg(1)), '23514',
                     '④ 送付の SHA-256 は 16 進 64 桁');
SELECT release_package_sent(21, pg_temp.pkg(1), repeat('ab', 32), 'arn:aws:kms:ap-northeast-1:000000000000:key/uat', 'release-inbox/21/1.edcpkg');
SELECT pg_temp.ok((SELECT manifest_sha256 = decode(repeat('ab', 32), 'hex') AND sent_by = pg_temp.uid('rel.dev') AND sent_at IS NOT NULL
                     FROM release_packages WHERE package_no = pg_temp.pkg(1))
                  AND pg_temp.audits(21, 'release.package_send') = 1,
                  '④ 送付（manifest の SHA-256・鍵 ID・保存キー）と監査証跡 release.package_send');
SELECT pg_temp.fails(format($$SELECT release_package_sent(21, %L, %L, 'key-2', 'inbox/2')$$, pg_temp.pkg(1), repeat('cd', 32)), '55000',
                     '④ 送付は 1 回だけ');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'published', 'v1.1', NULL)$$, pg_temp.pkg(1)), '23514',
                     '④ 本番の番号が manifest と違えば記録できない', 'RELEASE_LABEL_MISMATCH%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev', 'mcp');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'published', 'v1.0', NULL)$$, pg_temp.pkg(1)), '42501',
                     '④ 結果の記録は画面だけ');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev');
INSERT INTO k VALUES ('p1', release_package_record_result(21, pg_temp.pkg(1), 'published', 'v1.0', '本番の承認記録と照合済み'));
SELECT pg_temp.ok((SELECT kind = 'published' AND seq = 1 AND version_label = 'v1.0' AND based_on_id = pg_temp.k('u3')
                          AND (spec_json, json_sha256) = (SELECT spec_json, json_sha256 FROM study_versions WHERE id = pg_temp.k('u3'))
                     FROM study_versions WHERE id = pg_temp.k('p1'))
                  AND (SELECT result = 'published' AND result_label = 'v1.0' AND published_version_id = pg_temp.k('p1')
                         FROM release_packages WHERE package_no = pg_temp.pkg(1)),
                  '④ published の記録で UAT 側の公開版 v1.0 を作る（もとは UAT 版 #3）');
SELECT pg_temp.ok(edc_study_version_id(21) = pg_temp.k('u3'), '④ UAT の入力は最新の UAT 版のまま（決定 9）');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'rejected', NULL, '架空の取り消し')$$, pg_temp.pkg(1)), '55000',
                     '④ 結果の記録は 1 回だけ');
SELECT pg_temp.ok(pg_temp.pre(21, pg_temp.k('u3'), 'no_pending_package'), '④ 結果を記録すれば次のパッケージを作れる');
SELECT pg_temp.ok((SELECT result_source = 'manual' AND result_receipt_sha256 IS NULL AND result_key_id IS NULL AND result_decided_by IS NULL
                          AND result_decided_at IS NULL FROM release_packages WHERE package_no = pg_temp.pkg(1)),
                  '④ 画面で人が記録した結果は manual（結果の知らせの列は空）');
-- 公開版と同じ中身（変更 0 件）の申請は作れない（2026-12-13 のユーザーの選択）
SELECT pg_temp.ok(NOT pg_temp.pre(21, pg_temp.k('u3'), 'has_changes'), '④ has_changes: 公開版と同じ中身の UAT 版は満たさない');
SELECT pg_temp.fails(format($$SELECT release_build_package(21, %L, pg_temp.k('u3'), '架空の同じ中身の申請')$$, pg_temp.pkg(98)), '55000',
                     '④ 公開版と同じ中身（変更 0 件）のパッケージは作れない', 'RELEASE_PRECONDITION%has_changes%');
SELECT pg_temp.fails($$SELECT release_result_sent(21, 1, repeat('1a', 32), 'local:prod', 'incoming/x')$$, '42501',
                     '④ 結果の知らせの送付の記録は本番だけ', '%本番でだけ%');
COMMIT;

-- 2 回目: 公開版がある試験では分類が要る。作成者は前の公開版より後の改訂だけ。却下の記録と作り直し
BEGIN;
SELECT pg_temp.ctx('rel.dev2');
INSERT INTO k VALUES ('r4', pg_temp.draft(21, pg_temp.spec('EX-021', '1.0', 'SBP（mmHg）')));
SELECT pg_temp.el(21, pg_temp.k('r4'), 'study', 'S1');
SELECT pg_temp.el(21, pg_temp.k('r4'), 'form:DM', 'DM1', 'ai');
SELECT pg_temp.el(21, pg_temp.k('r4'), 'form:VS', 'VS4');
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空の 4 回目の展開', '[{"key": "item:VS.SYSBP", "op": "change", "summary": "ラベル"}]')$$,
                     '23514', '④ 公開版がある試験では変更の分類（migration）が要る', 'RELEASE_CHANGES_INVALID%');
INSERT INTO k VALUES ('u4', release_deploy_uat(21, NULL, '架空の 4 回目の展開',
                      '[{"key": "item:VS.SYSBP", "op": "change", "migration": "relabel", "summary": "SYSBP のラベル"}]'));
SELECT pg_temp.ok((SELECT array_agg(form_oid || ':' || changed || ':' || coalesce(migration, '-') ORDER BY form_oid)
                     FROM release_migrations WHERE study_id = 21 AND version_id = pg_temp.k('u4')) = ARRAY['DM:false:-', 'VS:true:relabel'],
                  '④ 公開版がある試験の UAT 展開では、OID ごとの分類を移行の記録に残す');
INSERT INTO k VALUES ('trial4', pg_temp.trial(21, 0));
INSERT INTO kt VALUES ('m2', release_build_package(21, pg_temp.pkg(2), pg_temp.k('u4'), '架空の 2 回目の公開',
                       '[{"key": "item:VS.SYSBP", "op": "change", "migration": "relabel", "summary": "SYSBP のラベル"}]')::text);
SELECT pg_temp.ok((SELECT m #>> '{version,expected_label}' = 'v1.1' AND m #>> '{version,base_label}' = 'v1.0'
                          AND m -> 'authors' = '["rel.dev2"]'::jsonb AND m #>> '{reviews,count}' = '0'
                          AND m #>> '{changes,0,migration}' = 'relabel' AND m ->> 'requested_by' = 'rel.dev2'
                     FROM (SELECT pg_temp.kt('m2')::jsonb AS m) x)
                  AND (SELECT base_version_id = pg_temp.k('p1') FROM release_packages WHERE package_no = pg_temp.pkg(2)),
                  '④ 2 回目: 番号 v1.1（副番号）、基準 v1.0、作成者は前の公開版より後の改訂の人だけ');
SELECT release_package_sent(21, pg_temp.pkg(2), repeat('01', 32), 'arn:aws:kms:ap-northeast-1:000000000000:key/uat', 'release-inbox/21/2.edcpkg');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'rejected', NULL, '却下')$$, pg_temp.pkg(2)), '23514',
                     '④ 却下の記録にはコメント（5 文字以上）が要る');
-- 本番の結果の知らせ（2026-12-13 のユーザーの選択。決定 10 の変更）: システムだけが記録する
SELECT pg_temp.fails(format($$SELECT release_package_receive_result(21, %L, 'rejected', NULL, '本番で却下（架空の理由）', %L, 'local:prod',
                                                                    'rel.app', now())$$, pg_temp.pkg(2), repeat('0e', 32)), '42501',
                     '④ 結果の知らせの記録はシステムだけ（画面の経路ではできない）', '%経路 web%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails(format($$SELECT release_package_receive_result(21, %L, 'rejected', NULL, '本番で却下（架空の理由）', 'xyz', 'local:prod',
                                                                    'rel.app', now())$$, pg_temp.pkg(2)), '23514',
                     '④ 結果の知らせの本文の SHA-256 は 16 進 64 桁');
SELECT pg_temp.fails(format($$SELECT release_package_receive_result(21, %L, 'rejected', NULL, '本番で却下（架空の理由）', %L, 'local:prod',
                                                                    'rel app', now())$$, pg_temp.pkg(2), repeat('0e', 32)), '23514',
                     '④ 結果の知らせの決めた人はログイン ID の形');
INSERT INTO kt VALUES ('rcv2', coalesce(release_package_receive_result(21, pg_temp.pkg(2), 'rejected', NULL, '本番で却下（架空の理由）',
                                                                       repeat('0e', 32), 'local:prod', 'rel.app', now())::text, 'null'));
SELECT pg_temp.ok(pg_temp.kt('rcv2') = 'null'
                  AND (SELECT result = 'rejected' AND result_source = 'receipt' AND result_decided_by = 'rel.app' AND result_key_id = 'local:prod'
                              AND result_receipt_sha256 = decode(repeat('0e', 32), 'hex') AND result_decided_at IS NOT NULL
                              AND result_by = coalesce(pg_temp.uid('system'), 1)
                         FROM release_packages WHERE package_no = pg_temp.pkg(2))
                  AND (SELECT count(*) FROM study_versions WHERE study_id = 21 AND kind = 'published') = 1,
                  '④ 結果の知らせの却下をシステムが記録する（receipt・決めた人・鍵・本文の SHA-256）。公開版は作らない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev2');
INSERT INTO kt VALUES ('m3', release_build_package(21, pg_temp.pkg(3), pg_temp.k('u4'), '架空の 2 回目の公開（再申請）',
                       '[{"key": "item:VS.SYSBP", "op": "change", "migration": "relabel", "summary": "SYSBP のラベル"}]')::text);
SELECT pg_temp.ok((pg_temp.kt('m3')::jsonb) #>> '{version,expected_label}' = 'v1.1', '④ 却下を記録すれば作り直せる（番号は同じ v1.1）');
SELECT release_package_sent(21, pg_temp.pkg(3), repeat('02', 32), 'arn:aws:kms:ap-northeast-1:000000000000:key/uat', 'release-inbox/21/3.edcpkg');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails(format($$SELECT release_package_receive_result(21, %L, 'published', 'v1.2', NULL, %L, 'local:prod', 'rel.app', now())$$,
                            pg_temp.pkg(3), repeat('0f', 32)), '23514', '④ 結果の知らせの番号が manifest と違えば記録しない',
                     'RELEASE_LABEL_MISMATCH%');
INSERT INTO k VALUES ('p2', release_package_receive_result(21, pg_temp.pkg(3), 'published', 'v1.1', NULL, repeat('0f', 32), 'local:prod',
                                                           'rel.app', now()));
SELECT pg_temp.ok((SELECT seq = 2 AND version_label = 'v1.1' AND based_on_id = pg_temp.k('u4') FROM study_versions WHERE id = pg_temp.k('p2'))
                  AND (SELECT result_source = 'receipt' AND published_version_id = pg_temp.k('p2') FROM release_packages WHERE package_no = pg_temp.pkg(3))
                  AND pg_temp.audits(21, 'release.package_result') = 3
                  AND (SELECT new_value ->> 'source' = 'receipt' AND new_value ->> 'decided_by' = 'rel.app' AND channel = 'system'
                         FROM audit_events WHERE study_id = 21 AND action = 'release.package_result' AND target_ref = pg_temp.pkg(3)),
                  '④ 結果の知らせの公開で UAT 側の公開版 v1.1 を作り、監査証跡 release.package_result に記録の方法と決めた人を残す');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev2');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'rejected', NULL, '架空の手での記録')$$, pg_temp.pkg(3)), '55000',
                     '④ 結果の知らせで記録したものは画面で記録し直せない', 'RELEASE_RESULT_RECORDED%');
SELECT pg_temp.ok(NOT pg_temp.pre(21, pg_temp.k('u4'), 'has_changes'), '④ has_changes: 公開した UAT 版は、次の公開の申請に使えない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ 番号の規則（決定 4、10 章）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ok(edc_release_next_label(NULL, NULL, '1.0') = 'v1.0' AND edc_release_next_label('v1.0', '1.0', '1.0') = 'v1.1'
                  AND edc_release_next_label('v1.9', '1.0', '2.0') = 'v2.0' AND edc_release_next_label('v2.0', '2.0', '2.0') = 'v2.1'
                  AND edc_release_next_label('v1.2', '1.0', NULL) = 'v2.0',
                  '⑧ 最初は v1.0、protocol.version が変われば主番号、同じなら副番号');
SELECT pg_temp.fails($$SELECT edc_release_next_label('v1.999', '1.0', '1.0')$$, '54000', '⑧ 副番号は 999 まで');
SELECT pg_temp.fails($$SELECT edc_release_next_label('v999.3', '1.0', '2.0')$$, '54000', '⑧ 主番号は 999 まで');
SELECT pg_temp.fails($$SELECT edc_release_next_label('1.0', '1.0', '1.0')$$, '23514', '⑧ 前の番号の形が不正');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ ロールを spec から写す（OI-A11）: UAT 展開で写す。後の確認に響かないよう、このブロックは取り消す
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.dev2');
SELECT pg_temp.fails($$SELECT edc_release_sync_access(21, '{}', false, NULL)$$, '42501', '⑬ アプリは同期の関数を直接呼べない');
SELECT pg_temp.draft(21, pg_temp.access(pg_temp.spec('EX-021', '1.0', 'SBP（mmHg）'), 'missing'));
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空のロールの展開')$$, '23514',
                     '⑬ 試験にあって spec にないロールがあれば展開しない（ロールは消さず retired にする）', 'RELEASE_ACCESS_INVALID%R_DM%');
SELECT pg_temp.draft(21, pg_temp.access(pg_temp.spec('EX-021', '1.0', 'SBP（mmHg）'), 'conflict'));
SELECT pg_temp.fails($$SELECT release_deploy_uat(21, NULL, '架空のロールの展開')$$, '55000',
                     '⑬ 全施設の付与があるロールは施設単位にできない', 'RELEASE_ACCESS_CONFLICT%R_DM%');
SELECT pg_temp.ok(pg_temp.roles_state(21) = ARRAY['R_APP:true:false:-', 'R_DM:true:false:-', 'R_ENT:true:false:-', 'R_INV:true:false:-',
                                                  'R_REQ:true:false:-'],
                  '⑬ 展開できなければ、ロールを変えない');
SELECT pg_temp.draft(21, pg_temp.access(pg_temp.spec('EX-021', '1.0', 'SBP（mmHg）'), 'new'));
INSERT INTO k VALUES ('u13', release_deploy_uat(21, NULL, '架空のロールの展開'));
SELECT pg_temp.ok(pg_temp.roles_state(21) = ARRAY['R_APP:true:false:-', 'R_DM:false:false:-', 'R_ENT:true:true:-', 'R_INV:true:true:Fictional PI',
                                                  'R_MON:true:false:-', 'R_REQ:true:false:-'],
                  '⑬ UAT 展開で spec のロールを写す（追加・施設単位・名前・使用終了。権限の並びだけの違いは変えない）');
SELECT pg_temp.ok(pg_temp.audits(21, 'role.create') = 1 AND pg_temp.audits(21, 'role.update') = 2 AND pg_temp.audits(21, 'role.deactivate') = 1
                  AND (SELECT old_value = '{"active": true}' AND new_value = '{"active": false}' AND reason = 'UAT#5 の展開' AND target_ref = 'R_DM'
                         FROM audit_events WHERE study_id = 21 AND action = 'role.deactivate')
                  AND (SELECT old_value = '{"name_en": null, "name_ja": "架空 責任医師", "site_scoped": false}'
                              AND new_value = '{"name_en": "Fictional PI", "name_ja": "架空 責任医師（PI）", "site_scoped": true}'
                         FROM audit_events WHERE study_id = 21 AND action = 'role.update' AND target_ref = 'R_INV'),
                  '⑬ 監査証跡 role.create 1・role.update 2・role.deactivate 1（変わった項目だけ、理由は展開）');
SELECT pg_temp.fails(format($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (%s, 21, %s, %s)$$,
                            pg_temp.uid('rel.rev'), (SELECT id FROM roles WHERE study_id = 21 AND code = 'R_ENT'), pg_temp.uid('rel.dev2')),
                     '23514', '⑬ 施設単位にしたロールは全施設に付与できない', '%施設単位%');
SELECT pg_temp.fails(format($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by) VALUES (%s, 21, %s, %s)$$,
                            pg_temp.uid('rel.rev'), (SELECT id FROM roles WHERE study_id = 21 AND code = 'R_DM'), pg_temp.uid('rel.dev2')),
                     '23514', '⑬ 使用終了にしたロールは付与できない', '%無効%');
SELECT pg_temp.ok((SELECT count(*) FROM access_effective_permissions WHERE study_id = 21 AND login = 'rel.crc') = 3
                  AND (SELECT count(*) FROM access_effective_permissions WHERE study_id = 21 AND login = 'rel.dm') = 0,
                  '⑬ 付与は残り、使用終了のロールの付与は効かない');
SELECT pg_temp.draft(21, pg_temp.access(pg_temp.spec('EX-021', '1.0', 'SBP（mmHg）'), 'back'));
INSERT INTO k VALUES ('u14', release_deploy_uat(21, NULL, '架空のロールの展開 2'));
SELECT pg_temp.ok((pg_temp.roles_state(21))[2] = 'R_DM:true:false:-' AND pg_temp.audits(21, 'role.update') = 3,
                  '⑬ retired を外せばロールは有効に戻る');
SELECT pg_temp.draft(21, pg_temp.spec('EX-021', '1.0', 'SBP（mmHg）'));
INSERT INTO k VALUES ('u15', release_deploy_uat(21, NULL, '架空のロールの展開 3'));
SELECT pg_temp.ok((pg_temp.roles_state(21))[5] = 'R_MON:true:false:-' AND pg_temp.audits(21, 'role.update') = 3,
                  '⑬ roles のない spec ではロールを変えない');
ROLLBACK;
RESET ROLE;

-- =====================================================================
-- ここから本番（試験 22）
-- =====================================================================
UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;

BEGIN;
SELECT pg_temp.ctx('rel.dev');
SELECT pg_temp.fails($$SELECT pg_temp.draft(22, pg_temp.spec('EX-022', '1.0'))$$, '42501', '① 本番には下書きを作れない', '%本番には下書き%');
SELECT pg_temp.fails($$SELECT release_deploy_uat(22, NULL, '架空の本番での展開')$$, '42501', '② 本番では UAT 展開できない', '%本番では行えません%');
SELECT pg_temp.fails(format($$SELECT release_build_package(22, %L, 1, '架空の本番での申請')$$, pg_temp.pkg(9)), '42501',
                     '② 本番ではパッケージを作れない', '%本番では行えません%');
SELECT pg_temp.fails(format($$SELECT release_package_record_result(21, %L, 'rejected', NULL, '架空の本番での記録')$$, pg_temp.pkg(3)), '42501',
                     '② 本番では結果を記録しない', '%本番では行えません%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ 取り込み: 経路、manifest の形、ハッシュ、試験、基準、番号、重複、影響の集計
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO kt VALUES ('s10', pg_temp.spec('EX-022', '1.0')::text);
INSERT INTO kt VALUES ('m11', pg_temp.mf(11, 'v1.0', NULL, pg_temp.kt('s10')::jsonb, '[]', '["REL.DEV2"]'));
SELECT pg_temp.fails($$SELECT pg_temp.imp('not json', pg_temp.kt('s10')::jsonb)$$, '23514', '⑤ manifest が JSON でなければ取り込まない',
                     'RELEASE_MANIFEST_INVALID%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(11, 'v1.0', NULL, pg_temp.kt('s10')::jsonb, '[]', '[]', '{"note": "短い", "format": "x"}'),
                                          pg_temp.kt('s10')::jsonb)$$, '23514',
                     '⑤ manifest の不正なキーを示して取り込まない', 'RELEASE_MANIFEST_INVALID%format, note');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.kt('m11'), pg_temp.kt('s10')::jsonb, 'yaml: 改ざん')$$, '23514',
                     '⑤ spec.yaml のハッシュが manifest と違えば取り込まない', 'RELEASE_HASH_MISMATCH%');
SELECT pg_temp.fails($$SELECT release_import(22, pg_temp.kt('m11'), pg_temp.yaml(pg_temp.kt('s10')::jsonb), pg_temp.kt('s10') || ' ',
                                             'key', 'inbox/x')$$, '23514',
                     '⑤ spec.json のバイト列が 1 バイトでも違えば取り込まない', 'RELEASE_HASH_MISMATCH%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(11, 'v1.0', NULL, pg_temp.spec('EX-021', '1.0'), '[]', '[]'), pg_temp.spec('EX-021', '1.0'))$$,
                     '23514', '⑤ 別の試験のパッケージは取り込まない', 'RELEASE_STUDY_MISMATCH%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(11, 'v1.1', 'v1.0', pg_temp.kt('s10')::jsonb, '[]', '[]'), pg_temp.kt('s10')::jsonb)$$,
                     '55000', '⑤ 基準が本番の最新の公開版と違えば取り込まない（UAT 側の記録の取り違え）', 'RELEASE_BASE_MISMATCH%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(11, 'v1.1', NULL, pg_temp.kt('s10')::jsonb, '[]', '[]'), pg_temp.kt('s10')::jsonb)$$,
                     '55000', '⑤ 番号が本番で決めた番号と違えば取り込まない', 'RELEASE_BASE_MISMATCH%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.kt('m11'), pg_temp.kt('s10')::jsonb)$$, '42501', '⑤ 取り込みはワーカー（経路 system）だけ',
                     '%経路 web%');
SELECT pg_temp.fails($$INSERT INTO change_requests (study_id, kind, payload, payload_sha256, change_reason)
                       VALUES (22, 'publish', '{}', sha256('x'::bytea), '架空の直接の公開申請')$$, '42501',
                     '⑤ 公開の申請はアプリが直接作れない（取り込みだけ）', '%公開の申請は取り込み%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO k VALUES ('cr11', pg_temp.imp(pg_temp.kt('m11'), pg_temp.kt('s10')::jsonb));
SELECT pg_temp.ok((SELECT kind = 'publish' AND status = 'pending' AND requested_by = 1 AND channel = 'system'
                          AND payload = pg_temp.kt('m11')::jsonb AND payload_sha256 = sha256(convert_to(pg_temp.kt('m11'), 'UTF8'))
                          AND summary ->> 'version_label' = 'v1.0' AND change_reason = '架空の公開 v1.0'
                     FROM change_requests WHERE id = pg_temp.k('cr11')),
                  '⑤ 取り込むと公開の申請（承認待ち。payload は manifest、ハッシュは受け取った原文）を作る');
SELECT pg_temp.ok((SELECT version_label = 'v1.0' AND base_version_id IS NULL AND manifest_text = pg_temp.kt('m11')
                          AND manifest_sha256 = sha256(convert_to(pg_temp.kt('m11'), 'UTF8'))
                          AND json_sha256 = sha256(convert_to(pg_temp.kt('s10'), 'UTF8')) AND spec_json = pg_temp.kt('s10')::jsonb
                          AND key_id LIKE 'arn:aws:kms:%' AND published_version_id IS NULL
                          AND impact #>> '{total,study_forms}' = '0'
                     FROM release_imports WHERE change_request_id = pg_temp.k('cr11'))
                  AND pg_temp.audits(22, 'release.import') = 1,
                  '⑤ 取り込みの記録（manifest の原文と SHA-256、spec、鍵 ID、番号、影響）と監査証跡 release.import');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.kt('m11'), pg_temp.kt('s10')::jsonb)$$, '55000', '⑤ 同じパッケージは 1 回だけ',
                     'RELEASE_DUPLICATE%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(12, 'v1.0', NULL, pg_temp.kt('s10')::jsonb, '[]', '[]'), pg_temp.kt('s10')::jsonb)$$,
                     '55000', '⑤ 承認待ちの公開の申請があれば次を取り込まない', 'RELEASE_PENDING%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 承認: 直接の更新の拒否、職務分離、権限、画面だけ、再認証、署名の記録、公開版、移行の記録
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'approved' WHERE id = pg_temp.k('cr11')$$, '42501',
                     '⑥ 公開の申請を直接 approved に更新できない', '%release_approve%');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'rejected', decision_comment = '架空の直接の却下' WHERE id = pg_temp.k('cr11')$$, '42501',
                     '⑥ 公開の申請を直接 rejected に更新できない', '%release_reject%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), 0)$$, '42501', '⑥ 申請者は承認できない（ログイン ID で照合）',
                     'SOD_VIOLATION%rel.dev%');
SELECT pg_temp.ctx('rel.dev2');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), 0)$$, '42501',
                     '⑥ 定義の作成者は承認できない（大文字・小文字を区別しない）', 'SOD_VIOLATION%rel.dev2%');
COMMIT;
-- メールの変更でログイン ID を変えた申請者も承認できない（前の ID で照合。DS-02 3.1。2026-12-19。試したら戻す）
BEGIN;
SELECT pg_temp.ctx('rel.dev');
UPDATE users SET email = 'Rel.Dev.New@example.invalid', login = 'rel.dev.new@example.invalid' WHERE login = 'rel.dev';
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), 0)$$, '42501',
                     '⑥ ログイン ID を変えた申請者も承認できない（前のログイン ID で照合）', 'SOD_VIOLATION%rel.dev.new@example.invalid%');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('rel.crc');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), 0)$$, '42501', '⑥ release.approve がなければ承認できない',
                     '%release.approve%');
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), 0)$$, '42501', '⑥ 再認証の記録がなければ承認できない', 'REAUTH_REQUIRED%');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), pg_temp.reauth('rel.app', 'password'))$$, '42501',
                     '⑥ セッションで最初の署名には ID とパスワードの再認証が要る', 'REAUTH_REQUIRED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.app', 'mcp');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), 0)$$, '42501', '⑥ MCP からは承認できない（画面だけ）', '%経路 mcp%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.app');
INSERT INTO k VALUES ('ra1', pg_temp.reauth('rel.app', 'id_password'));
INSERT INTO k VALUES ('v10', release_approve(22, pg_temp.k('cr11'), pg_temp.k('ra1'), '架空の承認コメント'));
SELECT pg_temp.ok((SELECT kind = 'published' AND seq = 1 AND version_label = 'v1.0' AND based_on_id IS NULL AND created_by = pg_temp.uid('rel.app')
                          AND channel = 'web' AND spec_json = pg_temp.kt('s10')::jsonb
                          AND json_sha256 = sha256(convert_to(pg_temp.kt('s10'), 'UTF8'))
                          AND yaml_sha256 = sha256(convert_to(pg_temp.yaml(pg_temp.kt('s10')::jsonb), 'UTF8'))
                          AND change_reason = '架空の公開 v1.0'
                     FROM study_versions WHERE id = pg_temp.k('v10')),
                  '⑥ 承認で本番の公開版 v1.0 を作る（spec・ハッシュはパッケージのまま）');
SELECT pg_temp.ok((SELECT meaning = 'approval' AND signer_id = pg_temp.uid('rel.app') AND signer_login = 'rel.app'
                          AND signer_name = '架空 rel.app (Fictional rel.app)' AND version_id = pg_temp.k('v10') AND version_label = 'v1.0'
                          AND reauth_id = pg_temp.k('ra1') AND reauth_kind = 'id_password' AND comment = '架空の承認コメント'
                          AND content_sha256 = sha256(convert_to(jsonb_build_object(
                                'package', pg_temp.pkg(11), 'manifest_sha256', encode(sha256(convert_to(pg_temp.kt('m11'), 'UTF8')), 'hex'),
                                'version_label', 'v1.0', 'impact', (SELECT impact FROM release_imports WHERE package_no = pg_temp.pkg(11)))::text, 'UTF8'))
                     FROM release_approvals WHERE change_request_id = pg_temp.k('cr11')),
                  '⑥ 承認の電子署名（意味・署名者の ID と氏名・内容のハッシュ・再認証・コメント）を release_approvals に残す');
SELECT pg_temp.ok(edc_sig_meaning_text('approval') ->> 'ja' = '承認', '⑥ 署名の意味の文言は「承認」');
SELECT pg_temp.ok((SELECT status = 'approved' AND decided_by = pg_temp.uid('rel.app') AND decision_comment = '架空の承認コメント'
                     FROM change_requests WHERE id = pg_temp.k('cr11'))
                  AND (SELECT published_version_id = pg_temp.k('v10') FROM release_imports WHERE package_no = pg_temp.pkg(11))
                  AND (SELECT consumed_at IS NOT NULL FROM signature_reauths WHERE id = pg_temp.k('ra1')),
                  '⑥ 申請は approved（決定者・コメント）、取り込みに公開版の ID、再認証は消費済み');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM release_migrations WHERE study_id = 22) AND edc_study_version_id(22) = pg_temp.k('v10')
                  AND (SELECT count(*) = 1 AND bool_and(new_value ->> 'version_label' = 'v1.0' AND new_value ->> 'reauth_kind' = 'id_password'
                                                    AND new_value ->> 'content_sha256' IS NOT NULL AND channel = 'web')
                         FROM audit_events WHERE study_id = 22 AND action = 'release.approve'),
                  '⑥ フォームがなければ移行はない。本番の入力に使う版は最新の公開版。監査証跡 release.approve');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr11'), pg_temp.reauth('rel.app'))$$, '55000', '⑥ 決定済みの申請は承認できない');
COMMIT;
-- UAT への結果の知らせの送付の記録（2026-12-13）
BEGIN;
SELECT pg_temp.ctx('rel.crc');
SELECT pg_temp.fails($$SELECT release_result_sent(22, pg_temp.k('cr11'), repeat('1a', 32), 'local:prod', 'incoming/EX-022/x.edcres')$$, '42501',
                     '⑥ 結果の知らせの送付の記録には release.approve が要る', '%release.approve%');
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$SELECT release_result_sent(22, pg_temp.k('cr11'), 'xyz', 'local:prod', 'incoming/EX-022/x.edcres')$$, '23514',
                     '⑥ 結果の知らせの SHA-256 は 16 進 64 桁');
SELECT release_result_sent(22, pg_temp.k('cr11'), repeat('1a', 32), 'local:prod', 'incoming/EX-022/x.edcres');
SELECT pg_temp.ok((SELECT result_sha256 = decode(repeat('1a', 32), 'hex') AND result_key_id = 'local:prod' AND result_sent_by = pg_temp.uid('rel.app')
                          AND result_sent_at IS NOT NULL AND result_storage_key = 'incoming/EX-022/x.edcres'
                     FROM release_imports WHERE change_request_id = pg_temp.k('cr11'))
                  AND pg_temp.audits(22, 'release.result_send') = 1,
                  '⑥ 承認の後に結果の知らせの送付を記録する（本文の SHA-256・鍵・置き場所。監査証跡 release.result_send）');
SELECT pg_temp.fails($$SELECT release_result_sent(22, pg_temp.k('cr11'), repeat('1b', 32), 'local:prod', 'incoming/EX-022/y.edcres')$$, '55000',
                     '⑥ 結果の知らせの送付の記録は 1 回だけ', 'RELEASE_RESULT_SENT%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT release_package_receive_result(22, 'pkg_' || lpad('11', 26, '0'), 'published', 'v1.0', NULL, repeat('1a', 32),
                                                             'local:prod', 'rel.app', now())$$, '42501',
                     '⑥ 結果の知らせの記録は UAT だけ（本番では行えない）', '%本番では行えません%');
COMMIT;

-- 本番のデータ（v1.0）: 症例 3 例。s2 は症例をフリーズ、s3 は署名してから VS をロック
BEGIN;
SELECT pg_temp.ctx('rel.crc');
INSERT INTO k VALUES ('s1', pg_temp.case(22));
INSERT INTO k VALUES ('s2', pg_temp.case(22));
INSERT INTO k VALUES ('s3', pg_temp.case(22));
SELECT pg_temp.ok((SELECT array_agg(subject_no ORDER BY id) FROM subjects WHERE study_id = 22) = ARRAY['01-001', '01-002', '01-003']
                  AND pg_temp.fver(22, pg_temp.k('s3'), 'VS') = pg_temp.k('v10'),
                  '準備 本番の症例 3 例（フォームは公開版 v1.0）');
SELECT pg_temp.ctx('rel.inv');
INSERT INTO k VALUES ('sig3', sig_sign(22, 'subject', pg_temp.k('s3'), pg_temp.reauth('rel.inv', 'id_password')));
SELECT pg_temp.ctx('rel.dm');
SELECT lock_apply(22, 'subject', pg_temp.k('s2'), 'freeze', '架空の中間解析');
SELECT lock_apply(22, 'form', pg_temp.f(22, pg_temp.k('s3'), 'VS'), 'lock', '架空の固定');
COMMIT;

-- 2 回目の公開（v1.1）: 分類が要る、移行できない変更は取り込まない、影響の集計
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO kt VALUES ('s11', pg_temp.spec('EX-022', '1.0', 'SBP（mmHg）', true)::text);
INSERT INTO kt VALUES ('c11', '[{"key": "item:VS.SYSBP", "op": "change", "migration": "constraint", "summary": "範囲の変更"},
                               {"key": "check:EC.VS.001", "op": "change", "migration": "recheck", "summary": "チェックの変更"},
                               {"key": "form:AE", "op": "add", "migration": "add", "summary": "AE の追加"},
                               {"key": "codelist:CL.SEX", "op": "change", "migration": "relabel", "summary": "表示名"}]');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(12, 'v1.1', 'v1.0', pg_temp.kt('s11')::jsonb,
                                                     '[{"key": "item:VS.SYSBP", "op": "change", "summary": "x"}]', '[]'), pg_temp.kt('s11')::jsonb)$$,
                     '23514', '⑤ 公開版がある試験では変更に分類が要る', 'RELEASE_CHANGES_INVALID%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(12, 'v1.1', 'v1.0', pg_temp.kt('s11')::jsonb,
                                                     '[{"key": "item:VS.SYSBP", "op": "change", "migration": "not_allowed", "summary": "型の変更"}]', '[]'),
                                          pg_temp.kt('s11')::jsonb)$$,
                     '55000', '⑤ 移行できない変更があれば取り込まない', 'RELEASE_NOT_MIGRATABLE%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(12, 'v1.1', 'v1.0', pg_temp.kt('s11')::jsonb, pg_temp.kt('c11')::jsonb, '[]',
                                                     '{"recheck": false}'), pg_temp.kt('s11')::jsonb)$$,
                     '23514', '⑤ manifest の recheck が変更の一覧と合わなければ取り込まない', 'RELEASE_CHANGES_INVALID%recheck%');
INSERT INTO kt VALUES ('m12', pg_temp.mf(12, 'v1.1', 'v1.0', pg_temp.kt('s11')::jsonb, pg_temp.kt('c11')::jsonb, '["rel.dev2"]'));
INSERT INTO k VALUES ('cr12', pg_temp.imp(pg_temp.kt('m12'), pg_temp.kt('s11')::jsonb));
SELECT pg_temp.ok((SELECT impact -> 'forms' = jsonb_build_array(
                            jsonb_build_object('form_oid', 'AE', 'migration', 'add', 'forms', 0, 'subjects', 0, 'frozen', 0, 'locked', 0),
                            jsonb_build_object('form_oid', 'DM', 'migration', 'relabel', 'forms', 3, 'subjects', 3, 'frozen', 1, 'locked', 0),
                            jsonb_build_object('form_oid', 'VS', 'migration', 'recheck', 'forms', 3, 'subjects', 3, 'frozen', 1, 'locked', 1))
                     FROM release_imports WHERE package_no = pg_temp.pkg(12)),
                  '⑤ 影響の集計: 変更のある OID ごとの分類（強い方。チェック・コードリストはその項目のフォーム）・フォーム数・症例数・フリーズ中・ロック中');
SELECT pg_temp.ok((SELECT impact -> 'total' = '{"changed_forms": 6, "changed_subjects": 3, "frozen": 2, "locked": 1,
                                                "study_forms": 6, "study_subjects": 3, "recheck": true}'::jsonb
                          AND version_label = 'v1.1' AND base_version_id = pg_temp.k('v10')
                     FROM release_imports WHERE package_no = pg_temp.pkg(12)),
                  '⑤ 影響の集計: 合計と試験全体のフォーム数・症例数、基準は v1.0、番号は v1.1');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$SELECT release_result_sent(22, pg_temp.k('cr12'), repeat('1c', 32), 'local:prod', 'incoming/EX-022/z.edcres')$$, '55000',
                     '⑥ 承認か却下が決まっていない申請の結果の知らせは送れない');
INSERT INTO k VALUES ('v11', release_approve(22, pg_temp.k('cr12'), pg_temp.reauth('rel.app')));
SELECT pg_temp.ok((SELECT seq = 2 AND version_label = 'v1.1' FROM study_versions WHERE id = pg_temp.k('v11'))
                  AND (SELECT reauth_kind = 'password' FROM release_approvals WHERE version_id = pg_temp.k('v11')),
                  '⑥ 2 回目の承認（同じセッションの 2 回目の署名はパスワードだけ）');
SELECT pg_temp.ok((SELECT array_agg(form_oid || ':' || status || ':' || changed || ':' || coalesce(migration, '-') ORDER BY form_oid)
                     FROM release_migrations WHERE study_id = 22 AND version_id = pg_temp.k('v11')) = ARRAY['DM:pending:true:relabel', 'VS:pending:true:recheck'],
                  '⑥ 既存のフォームがある OID ごとに移行の記録を pending で作る（分類つき）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 移行: 入力の停止、新しいフォームは入力できる、付け替え、値・入力者は変わらない、フリーズ・ロック中も付け替え、
--          署名は有効のまま、終われば入力できる、移行中は次を取り込めない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.crc');
SELECT pg_temp.fails($$SELECT pg_temp.setv(22, pg_temp.f(22, pg_temp.k('s1'), 'DM'), 'DM', 'SEX', 'F')$$, '55000',
                     '⑦ 付け替えていないフォームの値は入力できない', 'RELEASE_MIGRATING%');
SELECT pg_temp.fails($$UPDATE form_instances SET entry_status = 'in_progress' WHERE id = pg_temp.f(22, pg_temp.k('s1'), 'VS')$$, '55000',
                     '⑦ 付け替えていないフォームの入力完了も変えられない', 'RELEASE_MIGRATING%');
INSERT INTO k VALUES ('ae1', pg_temp.fi(22, pg_temp.ev(22, pg_temp.k('s1')), 'AE'));
SELECT pg_temp.put(22, pg_temp.k('ae1'), 'AE', 1, 'AETERM', '架空の頭痛');
SELECT pg_temp.ok((SELECT study_version_id = pg_temp.k('v11') FROM form_instances WHERE id = pg_temp.k('ae1')),
                  '⑦ 新しいフォーム（AE）は最新の公開版で作られ、入力できる');
SELECT pg_temp.ctx('rel.dm');
SELECT pg_temp.ok(pg_temp.qraise(22, 1, pg_temp.f(22, pg_temp.k('s1'), 'DM'), 'DM', 'SEX') IS NOT NULL, '⑦ 移行中もクエリは出せる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(13, 'v1.2', 'v1.1', pg_temp.kt('s11')::jsonb, '[]', '[]'), pg_temp.kt('s11')::jsonb)$$,
                     '55000', '⑦ 移行が終わるまで次のパッケージは取り込まない', 'RELEASE_MIGRATION_PENDING%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dm');
SELECT pg_temp.fails($$SELECT release_migrate_form(22, pg_temp.k('v11'), 'DM')$$, '42501', '⑦ 移行はワーカー（経路 system）だけ', '%経路 web%');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$UPDATE form_instances SET study_version_id = (SELECT id FROM study_versions WHERE study_id = 22 AND version_label = 'v1.1')
                        WHERE study_id = 22 AND form_oid = 'DM'$$, '42501',
                     '⑦ 関数の外からは版を付け替えられない（所有者の関数だけ）', '%UAT 展開・移行の関数だけ%');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.snap(22);
SELECT pg_temp.ok(release_migrate_form(22, pg_temp.k('v11'), 'DM') = 3, '⑦ DM の 3 件を付け替える');
SELECT pg_temp.ok((SELECT bool_and(study_version_id = pg_temp.k('v11')) FROM form_instances WHERE study_id = 22 AND form_oid = 'DM')
                  AND pg_temp.same_but_version(22, 'DM') = 3,
                  '⑦ 付け替えで値・入力状態・入力者・更新日時は変わらず、lock_version だけ 1 上がる');
SELECT pg_temp.ok((SELECT status = 'done' AND forms_migrated = 3 AND held_form_ids = ARRAY[pg_temp.f(22, pg_temp.k('s2'), 'DM')] AND done_at IS NOT NULL
                     FROM release_migrations WHERE study_id = 22 AND version_id = pg_temp.k('v11') AND form_oid = 'DM'),
                  '⑦ フリーズ中のフォームも付け替え、その ID を残す（自動計算をやり直さない一覧。決定 3）');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(form_oid = 'DM' AND new_value ->> 'forms' = '3' AND new_value ->> 'held' = '1'
                                               AND new_value ->> 'migration' = 'relabel' AND channel = 'system')
                     FROM audit_events WHERE study_id = 22 AND action = 'release.migrate_form'),
                  '⑦ 監査証跡 release.migrate_form（OID・分類・件数・フリーズ・ロック中の件数）');
SELECT pg_temp.fails($$SELECT release_migrate_form(22, pg_temp.k('v11'), 'DM')$$, '55000', '⑦ 同じ OID の移行は 1 回だけ');
INSERT INTO k VALUES ('mvs', release_migrate_form(22, pg_temp.k('v11'), 'VS'));
SELECT pg_temp.ok(pg_temp.k('mvs') = 3
                  AND (SELECT held_form_ids = ARRAY[pg_temp.f(22, pg_temp.k('s2'), 'VS'), pg_temp.f(22, pg_temp.k('s3'), 'VS')]
                         FROM release_migrations WHERE study_id = 22 AND version_id = pg_temp.k('v11') AND form_oid = 'VS'),
                  '⑦ ロック中・フリーズ中の VS も付け替える');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.crc');
SELECT pg_temp.ok((SELECT invalidated_at IS NULL FROM signatures WHERE id = pg_temp.k('sig3')) AND NOT EXISTS (SELECT 1 FROM sig_verify(22)),
                  '⑦ 付け替えでは署名は無効にならず、内容のハッシュも変わらない');
SELECT pg_temp.setv(22, pg_temp.f(22, pg_temp.k('s1'), 'DM'), 'DM', 'SEX', 'F');
SELECT pg_temp.ok((SELECT value = 'F' AND version = 2 FROM item_data WHERE id = (SELECT id FROM item_data WHERE study_id = 22 AND item_oid = 'SEX'
                     AND form_instance_id = pg_temp.f(22, pg_temp.k('s1'), 'DM'))),
                  '⑦ 付け替えが終われば入力できる');
SELECT pg_temp.fails($$SELECT pg_temp.setv(22, pg_temp.f(22, pg_temp.k('s2'), 'DM'), 'DM', 'SEX', 'F')$$, '55000',
                     '⑦ フリーズ中のフォームは付け替えの後もフリーズのまま', 'FORM_FROZEN%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ 却下（職務分離はかけない）。却下しても公開版は作らず、基準は変わらない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO kt VALUES ('s12', pg_temp.spec('EX-022', '1.0', 'SBP v1.2', true)::text);
INSERT INTO kt VALUES ('m14', pg_temp.mf(14, 'v1.2', 'v1.1', pg_temp.kt('s12')::jsonb,
                                         '[{"key": "item:VS.SYSBP", "op": "change", "migration": "relabel", "summary": "ラベル"}]', '["rel.dev2"]'));
INSERT INTO k VALUES ('cr14', pg_temp.imp(pg_temp.kt('m14'), pg_temp.kt('s12')::jsonb));
SELECT pg_temp.ok((SELECT version_label = 'v1.2' FROM release_imports WHERE package_no = pg_temp.pkg(14)), '⑨ 移行が終われば次を取り込める');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dev2');
SELECT pg_temp.fails($$SELECT release_reject(22, pg_temp.k('cr14'), '却下')$$, '23514', '⑨ 却下の理由は 5 文字以上');
SELECT release_reject(22, pg_temp.k('cr14'), '架空の理由で差し戻し（作成者が止める）');
SELECT pg_temp.ok((SELECT status = 'rejected' AND decided_by = pg_temp.uid('rel.dev2') FROM change_requests WHERE id = pg_temp.k('cr14'))
                  AND (SELECT published_version_id IS NULL FROM release_imports WHERE package_no = pg_temp.pkg(14))
                  AND (SELECT count(*) FROM study_versions WHERE study_id = 22 AND kind = 'published') = 2
                  AND pg_temp.audits(22, 'release.reject') = 1,
                  '⑨ 作成者でも却下できる。申請は rejected、取り込みの記録は残り、公開版は作らない。監査証跡 release.reject');
SELECT pg_temp.ctx('rel.app');
SELECT pg_temp.fails($$SELECT release_approve(22, pg_temp.k('cr14'), pg_temp.reauth('rel.app'))$$, '55000', '⑨ 却下した申請は承認できない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.kt('m14'), pg_temp.kt('s12')::jsonb)$$, '55000', '⑨ 却下したパッケージは取り込み直せない',
                     'RELEASE_DUPLICATE%');
INSERT INTO kt VALUES ('s20', pg_temp.spec('EX-022', '2.0', 'SBP v2', true)::text);
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(15, 'v1.2', 'v1.1', pg_temp.kt('s20')::jsonb, '[]', '[]'), pg_temp.kt('s20')::jsonb)$$,
                     '55000', '⑧ プロトコルの版が変わったのに副番号のパッケージは取り込まない', 'RELEASE_BASE_MISMATCH%v2.0%');
INSERT INTO k VALUES ('cr15', pg_temp.imp(pg_temp.mf(15, 'v2.0', 'v1.1', pg_temp.kt('s20')::jsonb, '[]', '[]'), pg_temp.kt('s20')::jsonb));
SELECT pg_temp.ok((SELECT version_label = 'v2.0' AND base_version_id = pg_temp.k('v11') FROM release_imports WHERE package_no = pg_temp.pkg(15)),
                  '⑧ 却下の後も基準は v1.1。プロトコルの版が変われば主番号 v2.0');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑩ 版の履歴と承認記録のビュー
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.dm');
SELECT pg_temp.ok((SELECT array_agg(version_label || ':' || package_no || ':' || approver_login || ':' || requested_by || ':'
                                    || migrations_done || '/' || migrations_total ORDER BY seq)
                     FROM release_version_history WHERE study_id = 22)
                  = ARRAY['v1.0:' || pg_temp.pkg(11) || ':rel.app:rel.dev:0/0', 'v1.1:' || pg_temp.pkg(12) || ':rel.app:rel.dev:2/2'],
                  '⑩ 本番: 公開版ごとに番号・パッケージ・承認者・申請者・移行の状態');
SELECT pg_temp.ok((SELECT approver_name = '架空 rel.app (Fictional rel.app)' AND approved_at IS NOT NULL AND approval_sha256 ~ '^[0-9a-f]{64}$'
                          AND manifest_sha256 = encode(sha256(convert_to(pg_temp.kt('m12'), 'UTF8')), 'hex')
                          AND authors = '["rel.dev2"]'::jsonb AND impact_total ->> 'changed_forms' = '6'
                     FROM release_version_history WHERE study_id = 22 AND version_label = 'v1.1'),
                  '⑩ 本番: 承認者の氏名・署名日時・内容のハッシュ、manifest の SHA-256、作成者、影響の合計');
SELECT pg_temp.ok((SELECT array_agg(kind || ':' || seq || ':' || coalesce(version_label, '-') || ':' || coalesce(draft_seq::text, '-') || ':'
                                    || coalesce(package_no, '-') || ':' || migrations_done || '/' || migrations_total ORDER BY kind DESC, seq)
                     FROM release_version_history WHERE study_id = 21)
                  = ARRAY['uat:1:-:1:-:0/0', 'uat:2:-:2:-:2/2', 'uat:3:-:3:-:2/2', 'uat:4:-:4:-:2/2',
                          'published:1:v1.0:-:' || pg_temp.pkg(1) || ':0/0', 'published:2:v1.1:-:' || pg_temp.pkg(3) || ':0/0'],
                  '⑩ UAT: UAT 版（もとの下書きの改訂・移行）と UAT 側の公開版（パッケージ）を並べる');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑪ 記録は書き換えられない（所有者・スーパーユーザーでもトリガが拒否する）
-- ---------------------------------------------------------------------
SELECT pg_temp.fails($$UPDATE release_approvals SET comment = '書き換え'$$, '42501', '⑪ 承認の署名は書き換えられない');
SELECT pg_temp.fails($$DELETE FROM release_approvals$$, '42501', '⑪ 承認の署名は消せない');
SELECT pg_temp.fails($$UPDATE release_imports SET version_label = 'v9.9' WHERE package_no = 'pkg_' || lpad('11', 26, '0')$$, '42501',
                     '⑪ 取り込みの記録は書き換えられない');
SELECT pg_temp.fails($$UPDATE release_imports SET published_version_id = NULL WHERE package_no = 'pkg_' || lpad('11', 26, '0')$$, '42501',
                     '⑪ 公開版の ID は 1 回だけ');
SELECT pg_temp.fails($$UPDATE release_imports SET result_key_id = 'local:other' WHERE package_no = 'pkg_' || lpad('11', 26, '0')$$, '42501',
                     '⑪ 結果の知らせの送付の記録は書き換えられない', '%送付は記録済み%');
SELECT pg_temp.fails($$UPDATE release_migrations SET forms_migrated = 99 WHERE study_id = 22 AND form_oid = 'DM'$$, '42501',
                     '⑪ 終わった移行は書き換えられない');
SELECT pg_temp.fails($$UPDATE release_packages SET manifest = '{}' WHERE package_no = 'pkg_' || lpad('1', 26, '0')$$, '42501',
                     '⑪ パッケージの manifest は書き換えられない');
SELECT pg_temp.fails($$UPDATE release_packages SET result_comment = '書き換え' WHERE package_no = 'pkg_' || lpad('2', 26, '0')$$, '42501',
                     '⑪ 記録した結果は書き換えられない', '%結果は記録済み%');
SELECT pg_temp.fails($$UPDATE release_packages SET result_source = 'manual' WHERE package_no = 'pkg_' || lpad('2', 26, '0')$$, '42501',
                     '⑪ 記録の方法（結果の知らせ）も書き換えられない', '%結果は記録済み%');
SELECT pg_temp.fails($$DELETE FROM release_packages$$, '42501', '⑪ パッケージは消せない');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('rel.dev');
SELECT pg_temp.fails($$INSERT INTO release_packages (study_id, package_no, uat_version_id, expected_label, manifest, created_by, channel, request_id)
                       VALUES (21, 'pkg_' || lpad('99', 26, '0'), pg_temp.uat(21, 4), 'v9.0', '{}', 1, 'web', edc_ctx('request_id'))$$, '42501',
                     '⑪ アプリはパッケージの表に直接書けない');
SELECT pg_temp.fails($$UPDATE release_migrations SET status = 'done'$$, '42501', '⑪ アプリは移行の記録を直接書き換えられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ 監査証跡の連鎖
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.dm');
SELECT pg_temp.ok(pg_temp.audits(21, 'release.deploy_uat') = 4 AND pg_temp.audits(21, 'release.package_build') = 3
                  AND pg_temp.audits(21, 'release.package_send') = 3 AND pg_temp.audits(21, 'release.migrate_form') = 6
                  AND pg_temp.audits(22, 'release.import') = 4 AND pg_temp.audits(22, 'release.approve') = 2
                  AND pg_temp.audits(22, 'release.migrate_form') = 2,
                  '⑫ 監査証跡の件数（展開 4・パッケージ 3・送付 3・UAT の移行 6、取り込み 4・承認 2・本番の移行 2）');
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(21)) AND (SELECT ok FROM audit_verify_chain(22)),
                  '⑫ UAT 展開・公開・移行の監査証跡も連鎖が正しい（試験 21・22）');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id IN (21, 22) AND action LIKE 'role.%') = 0,
                  '⑫ roles のない spec の展開・承認では、ロールを変えない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ ロール（本番）: 取り込みで書かずに確かめて影響に入れ、承認で写す（OI-A11）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('rel.dev2');
SELECT release_reject(22, pg_temp.k('cr15'), '架空: ロールの変更を含めて出し直す');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
INSERT INTO kt VALUES ('s21', pg_temp.access(pg_temp.spec('EX-022', '2.0', 'SBP v2', true), 'new')::text);
INSERT INTO kt VALUES ('s21x', pg_temp.access(pg_temp.spec('EX-022', '2.0', 'SBP v2', true), 'missing')::text);
INSERT INTO kt VALUES ('s21y', pg_temp.access(pg_temp.spec('EX-022', '2.0', 'SBP v2', true), 'conflict')::text);
INSERT INTO kt VALUES ('c21', '[{"key": "role:R_MON", "op": "add", "migration": "add", "summary": "架空のロールの追加"},
                               {"key": "role:R_DM", "op": "change", "migration": "retire", "summary": "架空のロールの使用終了"}]');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(16, 'v2.0', 'v1.1', pg_temp.kt('s21x')::jsonb, pg_temp.kt('c21')::jsonb, '["rel.dev2"]'),
                                          pg_temp.kt('s21x')::jsonb)$$, '23514',
                     '⑬ 取り込みで、試験にあって spec にないロールを止める（承認の前に分かる）', 'RELEASE_ACCESS_INVALID%R_DM%');
SELECT pg_temp.fails($$SELECT pg_temp.imp(pg_temp.mf(16, 'v2.0', 'v1.1', pg_temp.kt('s21y')::jsonb, pg_temp.kt('c21')::jsonb, '["rel.dev2"]'),
                                          pg_temp.kt('s21y')::jsonb)$$, '55000',
                     '⑬ 取り込みで、全施設の付与があるロールを施設単位にする変更を止める', 'RELEASE_ACCESS_CONFLICT%R_DM%');
INSERT INTO kt VALUES ('m16', pg_temp.mf(16, 'v2.0', 'v1.1', pg_temp.kt('s21')::jsonb, pg_temp.kt('c21')::jsonb, '["rel.dev2"]'));
INSERT INTO k VALUES ('cr16', pg_temp.imp(pg_temp.kt('m16'), pg_temp.kt('s21')::jsonb));
SELECT pg_temp.ok((SELECT impact -> 'access' = '{"roles": [{"code": "R_ENT", "op": "update", "changed": ["site_scoped"], "grants": 1},
                                                          {"code": "R_INV", "op": "update", "changed": ["name_en", "name_ja", "site_scoped"], "grants": 1},
                                                          {"code": "R_DM", "op": "deactivate", "changed": ["active"], "grants": 1},
                                                          {"code": "R_MON", "op": "create", "grants": 0}]}'::jsonb
                          AND impact -> 'forms' = '[]'::jsonb
                     FROM release_imports WHERE package_no = pg_temp.pkg(16)),
                  '⑬ 取り込みの影響にロールの変更を入れる（有効な付与の数。フォームには属さない）');
SELECT pg_temp.ok(pg_temp.roles_state(22) = ARRAY['R_APP:true:false:-', 'R_DM:true:false:-', 'R_ENT:true:false:-', 'R_INV:true:false:-',
                                                  'R_REQ:true:false:-'],
                  '⑬ 取り込みではまだ写さない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.app');
INSERT INTO k VALUES ('v20', release_approve(22, pg_temp.k('cr16'), pg_temp.reauth('rel.app')));
SELECT pg_temp.ok(pg_temp.roles_state(22) = ARRAY['R_APP:true:false:-', 'R_DM:false:false:-', 'R_ENT:true:true:-', 'R_INV:true:true:Fictional PI',
                                                  'R_MON:true:false:-', 'R_REQ:true:false:-'],
                  '⑬ 承認で spec のロールを写す');
SELECT pg_temp.ok(pg_temp.audits(22, 'role.create') = 1 AND pg_temp.audits(22, 'role.update') = 2 AND pg_temp.audits(22, 'role.deactivate') = 1
                  AND (SELECT bool_and(actor_login = 'rel.app' AND channel = 'web' AND reason = 'v2.0 の公開の承認') FROM audit_events
                        WHERE study_id = 22 AND action LIKE 'role.%'),
                  '⑬ 監査証跡は承認者の操作として残る（理由は公開の承認）');
SELECT pg_temp.ok((SELECT count(*) FROM access_effective_permissions WHERE study_id = 22 AND role_code = 'R_DM') = 0
                  AND (SELECT count(*) FROM access_effective_permissions WHERE study_id = 22 AND role_code = 'R_ENT') > 0,
                  '⑬ 使用終了にしたロールの付与は効かず、ほかの付与は効く');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('rel.dm');
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(22)), '⑬ ロールの変更の後も監査証跡の連鎖が正しい（試験 22）');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';

\warn '結果: すべて合格'
