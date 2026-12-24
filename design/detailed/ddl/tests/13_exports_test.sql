-- =====================================================================
-- 13_exports_test.sql  出力（エクスポート・監査証跡の検索・KRI）の DDL のテスト（DS-12 16 章 ①〜⑫）
--
-- 実行: 12_release_test.sql の後に 12_exports.sql を当ててから（run_tests.ps1）、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。環境は UAT。
--       試験 23（UAT。2 施設・テスト症例 3 例）をこのテストで作る。ワーカーの処理は REPEATABLE READ のトランザクションで再現する。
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

CREATE FUNCTION pg_temp.ctx(p_login text, p_channel text DEFAULT 'web', p_global boolean DEFAULT false) RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, true),
         set_config('app.study_ids', '{23}', true),
         set_config('app.channel', p_channel, true),
         set_config('app.origin', CASE p_channel WHEN 'mcp' THEN 'ai_assisted' WHEN 'system' THEN 'system' ELSE 'human' END, true),
         set_config('app.request_id', 'req_8' || lpad(coalesce(pg_temp.uid(p_login), 1)::text, 25, '0'), true),
         set_config('app.mcp_plan_id', '', true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', CASE WHEN p_global THEN 'on' ELSE 'off' END, true),
         set_config('app.reason', '', true);
$$;

CREATE FUNCTION pg_temp.today() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Tokyo')::date $$;

CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
GRANT SELECT, INSERT ON k TO edc_app, edc_unblinded, edc_owner;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;

-- 出力・クエリの番号（架空の ULID）
CREATE FUNCTION pg_temp.en(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'exp_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.qn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'qry_8' || lpad(p_n::text, 25, '0') $$;
CREATE FUNCTION pg_temp.qid(p_n integer) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM queries WHERE study_id = 23 AND number = pg_temp.qn(p_n) $$;
CREATE FUNCTION pg_temp.job(p_name text) RETURNS export_jobs
LANGUAGE sql STABLE AS $$ SELECT * FROM export_jobs WHERE id = pg_temp.k(p_name) $$;
-- ワーカーが記録するファイルの一覧（架空のハッシュ）
CREATE FUNCTION pg_temp.files(p_rows integer) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_array(jsonb_build_object('name', 'EX-023_export.zip', 'rows', p_rows, 'bytes', 4096, 'sha256', repeat('a', 64)),
                           jsonb_build_object('name', 'manifest.json', 'rows', 0, 'bytes', 512, 'sha256', repeat('b', 64)))
$$;
-- アプリが暗号化したパスワード（Active Record Encryption の形。架空の値。7.7）
CREATE FUNCTION pg_temp.pw() RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT '{"p":"a2FrdQ==","h":{"iv":"a2FrdQ==","at":"a2FrdQ=="}}' $$;
-- 完了の記録（ワーカーがコミットの後に READ COMMITTED の別のトランザクションで呼ぶ。7.3）
CREATE FUNCTION pg_temp.recorded(p_name text) RETURNS boolean
LANGUAGE sql AS $$ SELECT export_record_complete(pg_temp.k(p_name)) $$;
CREATE FUNCTION pg_temp.views(p_tool text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT count(*) FROM access_logs WHERE study_id = 23 AND event = 'audit_view' AND tool = p_tool $$;

-- 試験の定義（架空）。DM の NAME は identifiable、AE は繰り返す行と繰り返さない行、CM は繰り返す行だけ
CREATE FUNCTION pg_temp.spec() RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$ SELECT $j$
{"spec_version": "0.1",
 "study": {"oid": "EX-023", "name": "架空試験 23", "protocol": {"number": "P-EX-023", "version": "1.0"},
           "regulatory_category": "non_gcp", "blinding": "double", "languages": ["ja", "en"],
           "subjects": {"withdrawal_data": "exclude", "treatment_end": "VS.VSDAT"}},
 "codelists": [
   {"oid": "CL.SEX", "items": [{"code": "M"}, {"code": "F"}]},
   {"oid": "CL.NY", "items": [{"code": "Y"}, {"code": "N"}]},
   {"oid": "CL.ECOG", "data_type": "integer", "items": [{"code": 0}, {"code": 1}, {"code": 2}]},
   {"oid": "CL.ROUTE", "items": [{"code": "PO"}, {"code": "IV"}]}],
 "randomization": {"method": "permuted_block", "trigger_event": "RAND",
                   "arms": [{"code": "A", "name": "架空 A"}, {"code": "B", "name": "架空 B"}]},
 "events": [
   {"oid": "SCR", "type": "scheduled", "visitnum": 1, "forms": ["DM"]},
   {"oid": "RAND", "type": "scheduled", "visitnum": 2, "window": {"anchor": "SYS.RANDDT", "target_day": 1}, "forms": ["VS"]},
   {"oid": "W4", "type": "scheduled", "visitnum": 3, "window": {"anchor": "SYS.RANDDT", "target_day": 29, "minus": 3, "plus": 3}, "forms": ["VS"]},
   {"oid": "FU", "type": "scheduled", "visitnum": 4, "repeating": true, "max_repeats": 3,
    "window": {"anchor": "SYS.RANDDT", "target_day": 85, "plus": 7, "interval_days": 28}, "forms": ["VS"]},
   {"oid": "OBS", "type": "scheduled", "visitnum": 5, "window": {"anchor": "VS.VSDAT", "target_day": 30, "plus": 5}, "forms": ["DM"]},
   {"oid": "ENR", "type": "scheduled", "visitnum": 6, "window": {"anchor": "SYS.ENRLDT", "target_day": 1}, "forms": ["DM"]},
   {"oid": "AE", "type": "log", "forms": ["AE", "CM"]}],
 "forms": [
   {"oid": "DM", "name": {"ja": "人口統計", "en": "Demographics"}, "item_groups": [{"oid": "DM_MAIN", "items": [
      {"oid": "NAME", "label": "氏名", "data_type": "text", "length": 20, "identifiable": true},
      {"oid": "BRTHDAT", "label": {"ja": "生年月日", "en": "Birth Date"}, "data_type": "date"},
      {"oid": "SEX", "label": {"ja": "性別", "en": "Sex"}, "data_type": "single_choice", "codelist": "CL.SEX"},
      {"oid": "NOTE", "label": "備考", "data_type": "text", "length": 100}]}]},
   {"oid": "VS", "name": "バイタルサイン", "item_groups": [{"oid": "VS_MAIN", "items": [
      {"oid": "VSDAT", "label": "測定日", "data_type": "date"},
      {"oid": "SYSBP", "label": {"ja": "収縮期血圧", "en": "Systolic BP"}, "data_type": "integer", "unit": {"ja": "mmHg", "en": "mmHg"}},
      {"oid": "WEIGHT", "label": "体重", "data_type": "float", "unit": "kg"},
      {"oid": "ECOG", "label": "ECOG PS", "data_type": "single_choice", "codelist": "CL.ECOG"}]}]},
   {"oid": "AE", "name": "有害事象", "item_groups": [
      {"oid": "AE_MAIN", "label": "有害事象の一覧", "repeating": true, "items": [
         {"oid": "AETERM", "label": "有害事象名", "data_type": "text", "length": 50},
         {"oid": "AESTDAT", "label": "発現日", "data_type": "partial_date"},
         {"oid": "AESER", "label": "重篤", "data_type": "single_choice", "codelist": "CL.NY"}]},
      {"oid": "AE_SUM", "items": [{"oid": "AENONE", "label": "有害事象なし", "data_type": "single_choice", "codelist": "CL.NY"}]}]},
   {"oid": "CM", "name": "併用薬", "item_groups": [{"oid": "CM_LOG", "repeating": true, "items": [
      {"oid": "CMTRT", "label": "薬剤名", "data_type": "text", "length": 40},
      {"oid": "CMROUTE", "label": "投与経路", "data_type": "multi_choice", "codelist": "CL.ROUTE"}]}]}],
 "edit_checks": [{"oid": "EC.VS.001", "target": "VS.VSDAT", "assert": "in_window(VS.VSDAT)", "deviation": true,
                  "message": {"ja": "架空: Visit のウィンドウ外です", "en": "Fictional: out of window"}}]}
$j$::jsonb $$;

-- 入力の部品
CREATE FUNCTION pg_temp.ss(p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = 23 AND site_code = p_code $$;
CREATE FUNCTION pg_temp.subj(p_no text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM subjects WHERE study_id = 23 AND subject_no = p_no $$;
CREATE FUNCTION pg_temp.openev(p_no text, p_event text) RETURNS bigint
LANGUAGE sql AS $$ INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (23, pg_temp.subj(p_no), p_event) RETURNING id $$;
CREATE FUNCTION pg_temp.fi(p_event bigint, p_form text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  VALUES (23, p_event, p_form, edc_study_version_id(23)) RETURNING id
$$;
CREATE FUNCTION pg_temp.put(p_fi bigint, p_group text, p_row integer, p_item text, p_value text, p_state text DEFAULT 'value') RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM item_group_rows WHERE study_id = 23 AND form_instance_id = p_fi AND group_oid = p_group AND row_no = p_row) THEN
    INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (23, p_fi, p_group, p_row);
  END IF;
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, state)
  VALUES (23, p_fi, p_group, p_row, p_item, p_value, p_state);
END $$;
-- 日付の値（日付として読める値 value_date_lo・hi も入れる。画面の保存と同じ。症例の日付に使う。DS-05 4.2）
CREATE FUNCTION pg_temp.putdate(p_fi bigint, p_group text, p_row integer, p_item text, p_date date) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM item_group_rows WHERE study_id = 23 AND form_instance_id = p_fi AND group_oid = p_group AND row_no = p_row) THEN
    INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (23, p_fi, p_group, p_row);
  END IF;
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, value_date_lo, value_date_hi)
  VALUES (23, p_fi, p_group, p_row, p_item, to_char(p_date, 'YYYY-MM-DD'), p_date, p_date);
END $$;
CREATE FUNCTION pg_temp.done(p_fi bigint) RETURNS void
LANGUAGE sql AS $$ UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 23 AND id = p_fi $$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 23・2 施設・ロールと付与・UAT 版
--   exp.dm   DM（試験全体: 閲覧・クエリ・エクスポート・監査証跡・KRI・定義・UAT 展開）
--   exp.pii  identifiable を含められる担当（export.blinded・audit.read と、別ロールで export.identifiable）
--   exp.crc1 施設 01 の入力担当   exp.crc2 施設 02 の入力担当   exp.mon 施設 01 だけのモニター（query.read・data.view）
--   exp.stat 非盲検の統計担当（rand.unblinded_view・export.blinded）   exp.qa 監査証跡の閲覧だけ（audit.read）
--   exp.none 試験の閲覧だけ   exp.gaud 全体の監査証跡の閲覧（管理者権限 audit.read_global）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
INSERT INTO users (login, email, name_ja, name_en, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'Fictional ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['exp.dm', 'exp.pii', 'exp.crc1', 'exp.crc2', 'exp.mon', 'exp.stat', 'exp.qa', 'exp.none', 'exp.gaud', 'exp.pi']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (23, 'EX-023', '架空試験 23', 'non_gcp', 'double', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(23) >= 1, '準備 試験 23 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES
  (23, 'X_DM', '架空 DM', '{study.read,data.view,query.read,query.raise,export.blinded,audit.read,kri.read,spec.define,release.request}', true),
  (23, 'X_EXP', '架空 出力担当', '{export.blinded,audit.read}', true),
  (23, 'X_PII', '架空 identifiable 出力', '{export.identifiable}', true),
  (23, 'X_ENT', '架空 入力担当', '{data.entry,data.view,query.read,query.answer}', true),
  (23, 'X_MON', '架空 モニター', '{query.read,data.view}', true),
  (23, 'X_STAT', '架空 非盲検統計', '{rand.unblinded_view,export.blinded}', false),
  (23, 'X_QA', '架空 監査', '{audit.read}', true),
  (23, 'X_NONE', '架空 閲覧', '{study.read}', true),
  (23, 'X_PI', '架空 責任医師', '{form.sign}', true),
  (NULL, 'X_GAUD', '架空 全体監査', '{audit.read_global}', true);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('exp.dm');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (23, '01', '架空出力病院A'), (23, '02', '架空出力病院B');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), CASE WHEN v.r = 'X_GAUD' THEN NULL ELSE 23 END,
       (SELECT site_id FROM study_sites WHERE study_id = 23 AND name_ja = v.site), (SELECT r.id FROM roles r WHERE r.code = v.r), 1
  FROM (VALUES ('exp.dm', NULL, 'X_DM'), ('exp.pii', NULL, 'X_EXP'), ('exp.pii', NULL, 'X_PII'),
               ('exp.crc1', '架空出力病院A', 'X_ENT'), ('exp.crc2', '架空出力病院B', 'X_ENT'), ('exp.mon', '架空出力病院A', 'X_MON'),
               ('exp.stat', NULL, 'X_STAT'), ('exp.qa', NULL, 'X_QA'), ('exp.none', NULL, 'X_NONE'),
               ('exp.gaud', NULL, 'X_GAUD'), ('exp.pi', '架空出力病院A', 'X_PI'), ('exp.pi', '架空出力病院B', 'X_PI')) v(u, site, r);
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE user_id IN (SELECT id FROM users WHERE login LIKE 'exp.%')) = 12, '準備 付与 12 件（責任医師 2 件を含む）');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('exp.dm');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 23;
INSERT INTO study_versions (study_id, kind, seq, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
VALUES (23, 'draft', 1, '0.1', 'yaml: ' || pg_temp.spec()::text, pg_temp.spec(), sha256(convert_to('yaml: ' || pg_temp.spec()::text, 'UTF8')),
        sha256(convert_to(pg_temp.spec()::text, 'UTF8')), '架空の初版');
INSERT INTO k VALUES ('u1', release_deploy_uat(23, NULL, '架空の初回展開'));
SELECT pg_temp.ok(edc_study_version_id(23) = pg_temp.k('u1'), '準備 UAT 版 #1 を展開する');
COMMIT;

-- 症例（UAT のテスト症例。日付は指定どおり）
--   TEST-001（施設 01）: 割付 60 日前。SCR の DM・RAND の VS は入力完了、AE は行ごとに入力完了（AE の行 2 は削除）、W4 は開いていない。
--             治療終了日は VS の測定日（60 日前。DS-05 4.2。DDL のテストだけの割り当てで、spec の検査では 1 つの Visit のフォームに限る）
--   TEST-002（施設 01）: 割付 60 日前、50 日前に中止・同意撤回（データを使わない）。SCR の DM だけ
--   TEST-003（施設 02）: 登録だけ（割付なし）。SCR の DM は入力中
BEGIN;
SELECT pg_temp.ctx('exp.crc1');
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on, eligibility_confirmed_on, randomized_on) VALUES
  (23, pg_temp.ss('01'), 'TEST-001', true, 'randomized', pg_temp.today() - 70, pg_temp.today() - 65, pg_temp.today() - 60),
  (23, pg_temp.ss('01'), 'TEST-002', true, 'randomized', pg_temp.today() - 70, pg_temp.today() - 65, pg_temp.today() - 60);
INSERT INTO k VALUES ('scr1', pg_temp.openev('TEST-001', 'SCR')), ('rand1', pg_temp.openev('TEST-001', 'RAND')),
                     ('ae1e', pg_temp.openev('TEST-001', 'AE')), ('scr2', pg_temp.openev('TEST-002', 'SCR'));
INSERT INTO k VALUES ('dm1', pg_temp.fi(pg_temp.k('scr1'), 'DM')), ('vs1', pg_temp.fi(pg_temp.k('rand1'), 'VS')),
                     ('ae1', pg_temp.fi(pg_temp.k('ae1e'), 'AE')), ('dm2', pg_temp.fi(pg_temp.k('scr2'), 'DM'));
SELECT pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 1, 'NAME', '架空 一郎'), pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 1, 'BRTHDAT', '1980-05-01'),
       pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 1, 'SEX', 'M'), pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 1, 'NOTE', '架空の備考');
SELECT pg_temp.done(pg_temp.k('dm1'));
SELECT pg_temp.putdate(pg_temp.k('vs1'), 'VS_MAIN', 1, 'VSDAT', pg_temp.today() - 60),
       pg_temp.put(pg_temp.k('vs1'), 'VS_MAIN', 1, 'SYSBP', '120'), pg_temp.put(pg_temp.k('vs1'), 'VS_MAIN', 1, 'WEIGHT', NULL, 'not_done'),
       pg_temp.put(pg_temp.k('vs1'), 'VS_MAIN', 1, 'ECOG', '0');
SELECT pg_temp.done(pg_temp.k('vs1'));
SELECT pg_temp.put(pg_temp.k('ae1'), 'AE_SUM', 1, 'AENONE', 'N'),
       pg_temp.put(pg_temp.k('ae1'), 'AE_MAIN', 1, 'AETERM', '架空の頭痛'), pg_temp.put(pg_temp.k('ae1'), 'AE_MAIN', 1, 'AESTDAT', '2026-11'),
       pg_temp.put(pg_temp.k('ae1'), 'AE_MAIN', 2, 'AETERM', '架空の重複入力');
-- 有害事象（log の Visit）は行ごとに入力完了（DS-05 決定 12）。繰り返さないグループ AE_SUM の行はフォームの状態で出す
UPDATE item_group_rows SET entry_status = 'complete' WHERE study_id = 23 AND form_instance_id = pg_temp.k('ae1') AND group_oid = 'AE_MAIN';
UPDATE item_group_rows SET remove_reason = '架空の重複入力' WHERE study_id = 23 AND form_instance_id = pg_temp.k('ae1') AND row_no = 2;
-- 行ごとに入力完了にするフォームの状態は、行から決めた状態にだけ変えられる（11_release.sql で置き換えた form_instances_before_write の守り）
SELECT pg_temp.fails($$UPDATE form_instances SET entry_status = 'in_progress' WHERE study_id = 23 AND id = pg_temp.k('ae1')$$, '23514',
                     '準備: 行ごとに入力完了にするフォームは、直接は入力中に戻せない（DS-05 決定 12）', '%行ごと%');
SELECT pg_temp.put(pg_temp.k('dm2'), 'DM_MAIN', 1, 'NAME', '架空 二郎'), pg_temp.put(pg_temp.k('dm2'), 'DM_MAIN', 1, 'SEX', 'F');
SELECT pg_temp.done(pg_temp.k('dm2'));
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() - 50, consent_withdrawn_on = pg_temp.today() - 50
 WHERE study_id = 23 AND subject_no = 'TEST-002';
-- 氏名の訂正（監査証跡に変更前後の値が残る）
SELECT set_config('app.reason', '架空の転記ミスの訂正', true);
UPDATE item_data SET value = '架空 一朗' WHERE study_id = 23 AND form_instance_id = pg_temp.k('dm1') AND item_oid = 'NAME';
SELECT set_config('app.reason', '', true);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('exp.crc2');
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on) VALUES
  (23, pg_temp.ss('02'), 'TEST-003', true, 'enrolled', pg_temp.today() - 5);
INSERT INTO k VALUES ('scr3', pg_temp.openev('TEST-003', 'SCR'));
INSERT INTO k VALUES ('dm3', pg_temp.fi(pg_temp.k('scr3'), 'DM'));
SELECT pg_temp.put(pg_temp.k('dm3'), 'DM_MAIN', 1, 'NAME', '架空 三郎');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 23) = 3
                  AND (SELECT withdrawal_data_use FROM subjects WHERE study_id = 23 AND subject_no = 'TEST-002') = 'exclude',
                  '準備 症例 3 例（TEST-002 は同意撤回でデータを使わない）');
COMMIT;

-- クエリ: q1（施設 01、回答あり）・q2（施設 01、未回答）・q3（施設 01、システムクエリ →「データは正しい」で逸脱）・q4（施設 02、取り消し）
BEGIN;
SELECT pg_temp.ctx('exp.dm');
INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text) VALUES
  (23, pg_temp.qn(1), 'dm', pg_temp.k('dm1'), 'DM_MAIN', 1, 'SEX', '{"ja": "架空の確認です。ご確認ください。"}'),
  (23, pg_temp.qn(2), 'dm', pg_temp.k('vs1'), 'VS_MAIN', 1, 'SYSBP', '{"ja": "架空の確認です。ご確認ください。"}'),
  (23, pg_temp.qn(4), 'dm', pg_temp.k('dm3'), 'DM_MAIN', 1, 'NAME', '{"ja": "架空の確認です。ご確認ください。"}');
INSERT INTO query_messages (study_id, query_id, kind, body) VALUES (23, pg_temp.qid(4), 'cancel', '架空の誤発行');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.crc1');
INSERT INTO query_messages (study_id, query_id, kind, body) VALUES (23, pg_temp.qid(1), 'answer', '架空の回答です。原資料どおりです。');
WITH x AS (
  INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id, run_kind)
  VALUES (23, 'EC.VS.001', pg_temp.k('vs1'), 1, 'fail', sha256(convert_to('架空の指紋', 'UTF8')), edc_study_version_id(23), 'entry') RETURNING id)
INSERT INTO k SELECT 'cr1', id FROM x;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.crc1');
INSERT INTO queries (study_id, number, origin, check_result_id, form_instance_id, group_oid, row_no, item_oid, text)
VALUES (23, pg_temp.qn(3), 'system', pg_temp.k('cr1'), pg_temp.k('vs1'), 'VS_MAIN', 1, 'VSDAT',
        '{"ja": "架空: Visit のウィンドウ外です", "en": "Fictional: out of window"}');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.dm');
UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = 23 AND id = pg_temp.k('cr1');
INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES (23, pg_temp.qid(3), 'close', 'data_correct', '架空: 原資料で確認済み');
SELECT pg_temp.ok((SELECT count(*) FROM deviations WHERE study_id = 23) = 1
                  AND (SELECT status FROM queries WHERE id = pg_temp.qid(4)) = 'cancelled',
                  '準備 クエリ 4 件（逸脱 1 件、取り消し 1 件）');
COMMIT;

-- ---------------------------------------------------------------------
-- ① 出力の構造（6 章）: データセット・列・SAS の長さ・フォーマット名
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.ok((SELECT array_agg(dataset ORDER BY seq) FROM export_datasets(pg_temp.spec())) = ARRAY['DM', 'VS', 'AER1', 'AE', 'CM'],
                  '① データセットはフォームの順。繰り返す行は別（AE の AE_MAIN は AER1）、繰り返す行だけのフォームはフォーム OID（CM）');
SELECT pg_temp.ok((SELECT repeating AND group_oids = ARRAY['AE_MAIN'] AND label_ja = '有害事象の一覧' FROM export_datasets(pg_temp.spec()) WHERE dataset = 'AER1')
                  AND (SELECT NOT repeating AND group_oids = ARRAY['AE_SUM'] AND label_ja = '有害事象' FROM export_datasets(pg_temp.spec()) WHERE dataset = 'AE')
                  AND (SELECT repeating AND label_ja = '併用薬' AND label_en IS NULL FROM export_datasets(pg_temp.spec()) WHERE dataset = 'CM'),
                  '① 繰り返す行のデータセットの表示名はグループのラベル（なければフォーム名）');
SELECT pg_temp.ok((SELECT array_agg(name ORDER BY seq) FROM export_columns(pg_temp.spec()) WHERE dataset = 'DM')
                    = ARRAY['STUDYID', 'SITEID', 'SUBJID', 'EXCLFL', 'VISIT', 'VISITNUM', 'VISITREP', 'NAME', 'BRTHDAT', 'SEX', 'NOTE', 'NOTDONE']
                  AND (SELECT array_agg(name ORDER BY seq) FROM export_columns(pg_temp.spec()) WHERE dataset = 'AER1')
                    = ARRAY['STUDYID', 'SITEID', 'SUBJID', 'EXCLFL', 'VISIT', 'VISITNUM', 'VISITREP', 'IGSEQ', 'AETERM', 'AESTDAT', 'AESER', 'NOTDONE'],
                  '① 列は固定の列・項目（グループ・項目の順）・NOTDONE。行番号 IGSEQ は繰り返す行だけ');
SELECT pg_temp.ok((SELECT sas_length = 300 FROM export_columns(pg_temp.spec(), 'utf8') WHERE dataset = 'DM' AND name = 'NOTE')
                  AND (SELECT sas_length = 200 FROM export_columns(pg_temp.spec(), 'cp932') WHERE dataset = 'DM' AND name = 'NOTE')
                  AND (SELECT sas_length = 60 AND identifiable FROM export_columns(pg_temp.spec(), 'utf8') WHERE dataset = 'DM' AND name = 'NAME')
                  AND (SELECT sas_length = 32767 FROM export_columns(jsonb_set(pg_temp.spec(), '{forms,0,item_groups,0,items,3,length}', '20000'), 'utf8')
                        WHERE dataset = 'DM' AND name = 'NOTE')
                  AND (SELECT sas_length = 32767 FROM export_columns(jsonb_set(pg_temp.spec(), '{forms,0,item_groups,0,items,3,length}', '20000'), 'cp932')
                        WHERE dataset = 'DM' AND name = 'NOTE'),
                  '① 文字の長さは桁数 × 3（UTF-8）/ × 2（Shift_JIS）。SAS の上限 32767 バイトで切る');
SELECT pg_temp.ok((SELECT sas_type = 'char' AND sas_length = 1 AND sas_format = '$CLSEX' FROM export_columns(pg_temp.spec()) WHERE name = 'SEX')
                  AND (SELECT sas_type = 'num' AND sas_length = 8 AND sas_format = 'CLECOG' FROM export_columns(pg_temp.spec()) WHERE name = 'ECOG')
                  AND (SELECT sas_type = 'num' AND label_ja = '収縮期血圧 (mmHg)' AND label_en = 'Systolic BP (mmHg)'
                         FROM export_columns(pg_temp.spec()) WHERE name = 'SYSBP')
                  AND (SELECT sas_type = 'char' AND sas_length = 5 AND sas_format IS NULL FROM export_columns(pg_temp.spec()) WHERE name = 'CMROUTE')
                  AND (SELECT sas_length = 10 FROM export_columns(pg_temp.spec()) WHERE name = 'AESTDAT'),
                  '① 単一選択はコードの型（整数のコードリストは数値）とフォーマット名、ラベルに単位、複数選択はコードをつないだ文字、部分日付は 10 文字');
SELECT pg_temp.ok((SELECT sas_length = 6 FROM export_columns(pg_temp.spec()) WHERE dataset = 'DM' AND name = 'STUDYID')
                  AND (SELECT sas_length = 21 FROM export_columns(pg_temp.spec()) WHERE dataset = 'DM' AND name = 'NOTDONE')
                  AND edc_export_format_name('CL.X1') = 'CLX1F' AND edc_export_reserved_names() @> ARRAY['SUBJECTS', 'CUTONGO', 'CUTITEMS', 'FORMSTAT'],
                  '① STUDYID は試験 OID の長さ、NOTDONE は項目 OID をつないだ長さ。数字で終わるフォーマット名に F を足す。予約名にカットオフの列（決定 24）');
COMMIT;

-- ---------------------------------------------------------------------
-- ② 依頼の検査（7.1、9 章）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm', 'mcp');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'])$$, '42501', '② MCP からは出力を依頼できない', 'EXPORT_CHANNEL%');
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'sdtm', ARRAY['csv'])$$, '23514', '② 知らない種類', 'EXPORT_KIND%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'rand_assignments', ARRAY['csv'])$$, '23514',
                     '② 割付群は export_request では依頼できない', 'EXPORT_KIND%非盲検%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['pdf'])$$, '23514', '② データの形式は csv・sas', 'EXPORT_FORMAT%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv', 'csv'])$$, '23514', '② 形式の重複', 'EXPORT_FORMAT%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', '{}')$$, '23514', '② 形式は 1 つ以上', 'EXPORT_FORMAT%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'], '{"where": "x"}')$$, '23514',
                     '② 知らない条件', 'EXPORT_OPTIONS%where%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['odm'])$$, '23514',
                     '② データの形式に ODM-XML はない（2026-12-14 にやめた）', 'EXPORT_FORMAT%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'audit_trail', ARRAY['pdf'], '{"encoding": "cp932"}')$$, '23514',
                     '② PDF だけの出力にも encoding は指定できない', 'EXPORT_OPTIONS%CSV%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'], '{"include_records": true}')$$, '23514',
                     '② データの出力に記録は入れない（include_records は知らない条件。決定 20）', 'EXPORT_OPTIONS%include_records%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'dummy', ARRAY['csv'], '{"subjects": 1001}')$$, '23514',
                     '② ダミーデータの症例数は 1〜1000', 'EXPORT_OPTIONS%ダミーデータ%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'dummy', ARRAY['csv'], '{"missing_rate": 5.5}')$$, '23514',
                     '② ダミーデータの欠測の割合は整数', 'EXPORT_OPTIONS%整数%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'], '{"cutoff": "2026-02-30"}')$$, '23514',
                     '② カットオフ日は日付（決定 24）', 'EXPORT_OPTIONS%cutoff%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'audit_trail', ARRAY['csv'], '{"cutoff": "2026-06-30"}')$$, '23514',
                     '② カットオフ日はデータの出力だけ', 'EXPORT_OPTIONS%cutoff%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'], '{"include_in_progress": "yes"}')$$, '23514',
                     '② 入力中も含めるかは true か false（決定 28）', 'EXPORT_OPTIONS%include_in_progress%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'queries', ARRAY['csv'], '{"include_in_progress": true}')$$, '23514',
                     '② 入力中も含めるのはデータの出力だけ', 'EXPORT_OPTIONS%include_in_progress%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'dummy', ARRAY['odm'])$$, '23514',
                     '② ダミーデータの形式は csv・sas', 'EXPORT_FORMAT%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['sas'], '{"encoding": "latin1"}')$$, '23514',
                     '② encoding は utf8・cp932', 'EXPORT_OPTIONS%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'audit_trail', ARRAY['csv'], '{"from": "2026-12-31", "to": "2026-12-01"}')$$, '23514',
                     '② from が to より後', 'EXPORT_OPTIONS%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'audit_trail', ARRAY['csv'], '{"from": "2026-13-01"}')$$, '23514',
                     '② 日付でない from', 'EXPORT_OPTIONS%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'], '{"sites": ["09"]}')$$, '23514',
                     '② 試験にない施設番号', 'EXPORT_OPTIONS%施設%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'queries', ARRAY['csv'], '{}', true)$$, '23514',
                     '② identifiable を含められるのはデータと試験の監査証跡だけ', 'EXPORT_OPTIONS%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'], '{}', true)$$, '42501',
                     '② export.identifiable がなければ identifiable の値を含められない', 'EXPORT_PERMISSION%export.identifiable%');
SELECT pg_temp.fails($$SELECT export_request(23, 'EXP-1', 'data', ARRAY['csv'])$$, '23514', '② 出力の番号は exp_ と ULID', '%ej_number%');
SELECT pg_temp.fails($$SELECT export_request(0, pg_temp.en(99), 'data', ARRAY['csv'])$$, '42501', '② 全体（試験 0）は全体の読み取りの文脈でだけ');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.none');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'data', ARRAY['csv'])$$, '42501', '② export.blinded がなければデータを出せない',
                     'EXPORT_PERMISSION%export.blinded%');
SELECT pg_temp.ctx('exp.mon');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'audit_trail', ARRAY['csv'])$$, '42501', '② audit.read がなければ監査証跡を出せない',
                     'EXPORT_PERMISSION%audit.read%');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'queries', ARRAY['csv'], '{"sites": ["02"]}')$$, '42501',
                     '② 施設を限った付与では、その施設のほかは出せない', 'EXPORT_PERMISSION%');
SELECT pg_temp.ctx('exp.dm', 'web', true);
SELECT pg_temp.fails($$SELECT export_request(0, pg_temp.en(99), 'access_log', ARRAY['csv'])$$, '42501',
                     '② 全体のアクセスログは audit.read_global が要る', 'EXPORT_PERMISSION%audit.read_global%');
SELECT pg_temp.fails($$SELECT export_request(0, pg_temp.en(99), 'data', ARRAY['csv'])$$, '23514', '② 全体で出せるのは監査証跡とアクセスログだけ', 'EXPORT_KIND%');
COMMIT;

-- 施設を限った study.read（施設の人が試験の定義を見る。DS-01 5.1）。巻き戻す
BEGIN;
SELECT pg_temp.ctx('exp.crc1');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(96), 'crf_blank', ARRAY['pdf'])$$, '42501',
                     '② study.read がなければ CRF 見本を出せない', 'EXPORT_PERMISSION%study.read%');
SELECT pg_temp.ctx('system', 'system', true);
INSERT INTO roles (study_id, code, name_ja, permissions, blinded, site_scoped) VALUES (23, 'X_REF', '架空 施設の定義の閲覧', '{study.read}', true, true);
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
VALUES (pg_temp.uid('exp.crc1'), 23, (SELECT site_id FROM study_sites WHERE study_id = 23 AND name_ja = '架空出力病院A'), (SELECT id FROM roles WHERE code = 'X_REF'), 1);
SELECT pg_temp.ctx('exp.crc1');
INSERT INTO k VALUES ('jr96', export_request(23, pg_temp.en(96), 'crf_blank', ARRAY['pdf'])),
                     ('jr95', export_request(23, pg_temp.en(95), 'release_history', ARRAY['csv']));
SELECT pg_temp.ok((SELECT count(*) FROM export_jobs WHERE study_id = 23 AND requested_by = pg_temp.uid('exp.crc1')
                      AND number IN (pg_temp.en(96), pg_temp.en(95)) AND site_ids IS NULL) = 2,
                  '② 施設を限った study.read でも、CRF 見本・版の履歴は出せる（施設のデータを含まないため全体）');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(94), 'kri', ARRAY['csv'])$$, '42501',
                     '② 施設を限った study.read では、ほかの権限の出力（KRI）は出せない', 'EXPORT_PERMISSION%kri.read%');
ROLLBACK;

-- 受け付ける依頼
BEGIN;
SELECT pg_temp.ctx('exp.dm');
INSERT INTO k VALUES ('j1', export_request(23, pg_temp.en(1), 'data', ARRAY['sas'], '{"encoding": "cp932"}'));
INSERT INTO k VALUES ('j4', export_request(23, pg_temp.en(4), 'audit_trail', ARRAY['csv', 'pdf'], '{"subject": "TEST-001", "form": "DM"}'));
INSERT INTO k VALUES ('j8', export_request(23, pg_temp.en(8), 'deviations', ARRAY['csv'], '{"encoding": "cp932"}'));
SELECT pg_temp.ok((pg_temp.job('j8')).options ->> 'encoding' = 'cp932', '② 記録の CSV の出力にも文字コードを指定できる（決定 21）');
SELECT pg_temp.ok((SELECT formats = ARRAY['csv', 'sas'] AND status = 'queued' AND NOT include_identifiable AND NOT unblinded
                          AND site_ids IS NULL AND requested_by = pg_temp.uid('exp.dm') AND channel = 'web' AND snapshot_at IS NULL
                     FROM export_jobs WHERE id = pg_temp.k('j1')),
                  '② データの依頼を受け付ける（sas には読込プログラムが CSV を読むため csv を足す。全施設）');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.request' AND target_ref = pg_temp.en(1)
                      AND new_value ->> 'kind' = 'data' AND new_value -> 'options' ->> 'encoding' = 'cp932'
                      AND new_value ->> 'include_identifiable' = 'false') = 1,
                  '② 依頼は監査証跡に残る（種類・形式・条件・identifiable を含めるか）');
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(10), 'data', ARRAY['csv'])$$, '55000', '② 処理待ちは 1 人 3 件まで', 'EXPORT_BUSY%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.pii');
INSERT INTO k VALUES ('j2', export_request(23, pg_temp.en(2), 'data', ARRAY['csv'],
                                           '{"label_lang": "en", "encoding": "cp932", "cutoff": "2026-06-30", "include_in_progress": true}', true));
SELECT pg_temp.ok((pg_temp.job('j2')).options -> 'include_in_progress' = 'true'::jsonb, '② データの出力に入力中も含める依頼ができる（決定 28）');
SELECT pg_temp.ok((pg_temp.job('j2')).options ->> 'encoding' = 'cp932' AND (pg_temp.job('j2')).formats = ARRAY['csv'],
                  '② CSV だけのデータの出力に文字コード（Shift_JIS）を指定できる（決定 21）');
SELECT pg_temp.ok((pg_temp.job('j2')).options ->> 'cutoff' = '2026-06-30', '② データの出力にカットオフ日を指定できる（決定 24）');
INSERT INTO k VALUES ('j11', export_request(23, pg_temp.en(11), 'audit_trail', ARRAY['csv'], '{"subject": "TEST-001", "form": "DM"}', true));
SELECT pg_temp.ok((pg_temp.job('j2')).include_identifiable, '② export.identifiable があれば identifiable の値を含める依頼ができる');
SELECT pg_temp.ctx('exp.mon');
INSERT INTO k VALUES ('j3', export_request(23, pg_temp.en(3), 'queries', ARRAY['csv', 'pdf']));
SELECT pg_temp.ok((pg_temp.job('j3')).site_ids = ARRAY[pg_temp.ss('01')], '② 施設を限った付与のクエリの一覧は、その施設の行だけ');
INSERT INTO k VALUES ('j14', export_request(23, pg_temp.en(14), 'signatures', ARRAY['csv']));
SELECT pg_temp.ctx('exp.qa');
INSERT INTO k VALUES ('j5', export_request(23, pg_temp.en(5), 'access_log', ARRAY['csv'], '{"event": "audit_view"}'));
INSERT INTO k VALUES ('j13', export_request(23, pg_temp.en(13), 'audit_trail', ARRAY['csv']));
SELECT pg_temp.fails($$SELECT export_request(23, pg_temp.en(99), 'dummy', ARRAY['csv'])$$, '42501',
                     '② ダミーデータの出力にも export.blinded が要る', 'EXPORT_PERMISSION%export.blinded%');
SELECT pg_temp.ctx('exp.pii');
INSERT INTO k VALUES ('j15', export_request(23, pg_temp.en(15), 'dummy', ARRAY['csv'],
                                            '{"subjects": 20, "site_count": 2, "seed": 12345, "missing_rate": 5, "encoding": "cp932"}'));
SELECT pg_temp.ok((pg_temp.job('j15')).kind = 'dummy' AND (pg_temp.job('j15')).options ->> 'seed' = '12345'
                  AND NOT (pg_temp.job('j15')).include_identifiable,
                  '② ダミーデータの依頼（症例数・施設数・シード値・欠測の割合。決定 23）');
SELECT pg_temp.ctx('exp.gaud', 'web', true);
INSERT INTO k VALUES ('j7', export_request(0, pg_temp.en(7), 'access_log', ARRAY['csv']));
SELECT pg_temp.ok((pg_temp.job('j7')).study_id = 0
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 0 AND action = 'export.request' AND target_ref = pg_temp.en(7)) = 1,
                  '② 全体のアクセスログの依頼（試験 0。監査証跡も全体の区画）');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ ワーカー: 開始・抽出時点・完了（7.2、7.3）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT export_start(pg_temp.k('j1'))$$, '55000', '③ READ COMMITTED では開始できない（抽出時点がそろわない）', 'EXPORT_SNAPSHOT%');
SELECT pg_temp.fails($$SELECT count(*) FROM export_item_rows(pg_temp.k('j1'))$$, '55000', '③ 開始していない依頼の行は読めない', 'EXPORT_STATE%');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT export_start(pg_temp.k('j1'))$$, '42501', '③ 開始はワーカー（system）だけ', 'EXPORT_CHANNEL%');
ROLLBACK;

BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j1'))).status;
SELECT pg_temp.ok((SELECT status = 'running' AND snapshot_at IS NOT NULL AND started_at >= snapshot_at
                          AND study_version_id = pg_temp.k('u1') AND object_prefix = 'exports/23/' || pg_temp.en(1)
                     FROM export_jobs WHERE id = pg_temp.k('j1')),
                  '③ 開始で running・抽出時点・出力に使う版・保存先を記録する');
SELECT pg_temp.ok((SELECT count(*) = 3 AND count(*) FILTER (WHERE excluded) = 1
                          AND bool_and(excluded = (subject_no = 'TEST-002'))
                          AND bool_and(withdrawal_data_use IS NOT DISTINCT FROM CASE WHEN subject_no = 'TEST-002' THEN 'exclude' END)
                          AND bool_and(is_test)
                          AND bool_and(treatment_ended_on IS NOT DISTINCT FROM CASE WHEN subject_no = 'TEST-001' THEN pg_temp.today() - 60 END)
                          AND bool_and((status = 'treatment_ended') = (subject_no = 'TEST-001'))
                     FROM export_subject_rows(pg_temp.k('j1'))),
                  '③ 症例の行: 3 例。同意撤回でデータを使わない症例に除外の印（データは消さない）。治療終了日の列（DS-05 4.2）');
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(masked AND value IS NULL) FROM export_item_rows(pg_temp.k('j1')) WHERE item_oid = 'NAME')
                  AND (SELECT bool_and(NOT masked AND value = '1980-05-01') FROM export_item_rows(pg_temp.k('j1')) WHERE item_oid = 'BRTHDAT'),
                  '③ identifiable 項目は既定で値を空にして masked の印（列は残す）。ほかの項目は値を出す');
SELECT pg_temp.ok((SELECT state = 'not_done' AND value IS NULL AND NOT masked AND dataset = 'VS' AND visitnum = 2 AND event_oid = 'RAND'
                          AND entered_by = 'exp.crc1' AND form_status = 'complete'
                     FROM export_item_rows(pg_temp.k('j1')) WHERE item_oid = 'WEIGHT'),
                  '③ 縦持ち: 未実施（state）・データセット・Visit 番号・入力者・フォームの状態');
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(dataset = 'AER1') AND bool_and(row_removed = (row_no = 2))
                     FROM export_item_rows(pg_temp.k('j1')) WHERE item_oid = 'AETERM')
                  AND (SELECT dataset = 'AE' FROM export_item_rows(pg_temp.k('j1')) WHERE item_oid = 'AENONE'),
                  '③ 繰り返す行は AER1、削除した行には row_removed の印（横持ちには入れない）');
SELECT pg_temp.ok((SELECT bool_and(excluded) FROM export_item_rows(pg_temp.k('j1')) WHERE subject_no = 'TEST-002')
                  AND (SELECT count(*) FROM export_item_rows(pg_temp.k('j1'), 'VS')) = 4,
                  '③ 値の行にも除外の印。フォームを指定して読める（大きな試験はフォームごとに読む）');
SELECT pg_temp.ok((SELECT count(*) FROM export_item_rows(pg_temp.k('j1')) WHERE subject_no = 'TEST-003') = 0
                  AND (SELECT bool_and(form_status = 'complete') FROM export_item_rows(pg_temp.k('j1'))),
                  '③ 既定では入力完了の値だけ（入力中のフォーム TEST-003 の DM は出さない。決定 28）');
SELECT pg_temp.fails($$SELECT count(*) FROM export_query_rows(pg_temp.k('j1'))$$, '23514',
                     '③ データの出力ではクエリの行を読めない（記録は単独の出力。決定 20）', 'EXPORT_KIND%');
SELECT pg_temp.fails($$SELECT count(*) FROM export_audit_rows(pg_temp.k('j1'))$$, '23514',
                     '③ データの出力では監査証跡の行も読めない（決定 20）', 'EXPORT_KIND%');
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT count(*) FROM export_item_rows(pg_temp.k('j1'))$$, '42501', '③ 出力の行はワーカー（system）だけが読む', 'EXPORT_CHANNEL%');
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT count(*) FROM export_item_rows(pg_temp.k('j3'))$$, '55000', '③ 開始していない別の依頼の行は読めない', 'EXPORT_STATE%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), '{}', repeat('c', 64))$$, '23514', '③ ファイルの一覧は配列', 'EXPORT_FILES%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), '[{"name": "a.csv", "rows": 1, "bytes": 1, "sha256": "xyz"}]', repeat('c', 64))$$, '23514',
                     '③ ファイルの SHA-256 は 16 進 64 桁', 'EXPORT_FILES%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), pg_temp.files(1) || pg_temp.files(1), repeat('c', 64))$$, '23514',
                     '③ ファイル名の重複', 'EXPORT_FILES%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), jsonb_build_array(jsonb_build_object('name', '../x.csv', 'rows', 1, 'bytes', 1, 'sha256', repeat('a', 64))), repeat('c', 64))$$,
                     '23514', '③ ファイル名に / や .. の始まりは使えない', 'EXPORT_FILES%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), jsonb_build_array(jsonb_build_object('name', 'a.csv', 'rows', 1.5, 'bytes', 1, 'sha256', repeat('a', 64))), repeat('c', 64))$$,
                     '23514', '③ 行数は 0 以上の整数', 'EXPORT_FILES%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), pg_temp.files(1), NULL)$$, '23514', '③ manifest のハッシュが要る', 'EXPORT_FILES%manifest%');
SELECT pg_temp.fails($$SET CONSTRAINTS export_jobs_not_running IMMEDIATE$$, '55000',
                     '③ 開始したまま（running）ではコミットできない', 'EXPORT_NOT_FINISHED%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), pg_temp.files(1), repeat('c', 64))$$, '23514',
                     '③ ダミーデータのほかは zip のパスワードなしで完了できない', 'EXPORT_PASSWORD%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j1'), pg_temp.files(1), repeat('c', 64), '[]', 'ABCDE-FGHJK')$$, '23514',
                     '③ 暗号化していないパスワードは入れられない');
SELECT (export_finish(pg_temp.k('j1'), pg_temp.files(25), repeat('c', 64),
                      '[{"kind": "csv_unmappable", "file": "csv/wide/DM.csv", "column": "NOTE", "count": 1}]', pg_temp.pw())).status;
SELECT pg_temp.ok((SELECT status = 'done' AND expires_at = finished_at + interval '7 days' AND manifest_sha256 = repeat('c', 64)
                          AND jsonb_array_length(files) = 2 AND jsonb_array_length(warnings) = 1
                     FROM export_jobs WHERE id = pg_temp.k('j1')),
                  '③ 完了でファイルの一覧・manifest のハッシュ・警告・ダウンロード期限（7 日）を記録する');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.complete') = 0,
                  '③ 完了のトランザクション（REPEATABLE READ）では監査証跡を書かない（抽出時点の後の書き込みと衝突させない）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j1'), 'manifest.json')$$, '55000', '③ 完了の記録の前はダウンロードできない',
                     'EXPORT_STATE%記録%');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT pg_temp.recorded('j1')$$, '42501', '③ 完了の記録はワーカー（system）だけ', 'EXPORT_CHANNEL%');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT pg_temp.recorded('j2')$$, '55000', '③ 完了していない依頼は記録できない', 'EXPORT_STATE%');
SELECT pg_temp.ok(pg_temp.recorded('j1'), '③ 完了の記録（コミットの後、READ COMMITTED の別のトランザクション）');
SELECT pg_temp.ok((pg_temp.job('j1')).audited_at IS NOT NULL, '③ 完了の記録の時刻を残す');
SELECT pg_temp.ok(NOT pg_temp.recorded('j1'), '③ 完了の記録は 1 回だけ（2 回目は何もしない）');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.complete' AND target_ref = pg_temp.en(1)
                      AND origin = 'system' AND channel = 'system' AND (new_value ->> 'snapshot_at')::timestamptz = (pg_temp.job('j1')).snapshot_at
                      AND new_value ->> 'manifest_sha256' = repeat('c', 64) AND jsonb_array_length(new_value -> 'files') = 2
                      AND new_value ->> 'warnings' = '1') = 1,
                  '③ 完了は監査証跡に残る（抽出時点・ファイルとハッシュ・警告の数）');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT export_start(pg_temp.k('j1'))$$, '55000', '③ 完了した依頼は開始できない', 'EXPORT_STATE%done%');
ROLLBACK;

-- ---------------------------------------------------------------------
-- ④ identifiable を含める出力・監査証跡の出力・施設を限った出力（決定 4、8 章）
-- ---------------------------------------------------------------------
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j2'))).status;
SELECT pg_temp.ok((SELECT NOT masked AND value = '架空 一朗' FROM export_item_rows(pg_temp.k('j2')) WHERE subject_no = 'TEST-001' AND item_oid = 'NAME'),
                  '④ export.identifiable の依頼は identifiable 項目の値を出す');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(form_status = 'in_progress' AND value = '架空 三郎') FROM export_item_rows(pg_temp.k('j2'))
                    WHERE subject_no = 'TEST-003')
                  AND (SELECT bool_and(form_status = 'complete') FROM export_item_rows(pg_temp.k('j2')) WHERE subject_no <> 'TEST-003'),
                  '④ 入力中も含める依頼は入力中のフォームの値も出し、form_status で見分けられる（決定 28）');
SELECT pg_temp.fails($$SELECT count(*) FROM export_query_rows(pg_temp.k('j2'))$$, '23514', '④ 記録を含めない依頼ではクエリの履歴を読めない', 'EXPORT_KIND%');
-- 有害事象に入力中の行 3 を足すとフォームは入力中になるが、入力完了の行 1 の値は complete で出す（行の状態を優先。確かめた後に戻す）
SAVEPOINT row3;
SELECT pg_temp.ctx('exp.crc1');
INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (23, pg_temp.k('ae1'), 'AE_MAIN', 3);
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok((SELECT entry_status FROM form_instances WHERE study_id = 23 AND id = pg_temp.k('ae1')) = 'in_progress'
                  AND (SELECT count(*) > 0 AND bool_and(form_status = 'complete') FROM export_item_rows(pg_temp.k('j2'))
                        WHERE subject_no = 'TEST-001' AND group_oid = 'AE_MAIN' AND row_no = 1),
                  '④ 行ごとに入力完了にするフォームの値は行の状態で出す（フォームが入力中でも入力完了の行は complete。DS-05 決定 12）');
ROLLBACK TO SAVEPOINT row3;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_finish(pg_temp.k('j2'), pg_temp.files(25), repeat('d', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j2');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j11'))).status;
SELECT pg_temp.ok((SELECT count(*) > 0 AND bool_and(subject_no = 'TEST-001' AND form_oid = 'DM') FROM export_audit_rows(pg_temp.k('j11')))
                  AND (SELECT bool_and(NOT masked) AND bool_or(new_value::text LIKE '%架空 一朗%') AND bool_or(old_value::text LIKE '%架空 一郎%')
                              AND bool_or(reason = '架空の転記ミスの訂正')
                         FROM export_audit_rows(pg_temp.k('j11')) WHERE item_oid = 'NAME'),
                  '④ 監査証跡の出力: 条件（症例・フォーム）で絞り、identifiable を含める依頼は変更前後の値・理由を出す');
INSERT INTO k VALUES ('n11', (SELECT count(*) FROM export_audit_rows(pg_temp.k('j11'))));
SELECT (export_finish(pg_temp.k('j11'), pg_temp.files(1), repeat('e', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j11');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j4'))).status;
SELECT pg_temp.ok((SELECT count(*) = pg_temp.k('n11') AND bool_and(subject_no = 'TEST-001' AND form_oid = 'DM') FROM export_audit_rows(pg_temp.k('j4')))
                  AND (SELECT bool_and(masked AND new_value IS NULL) FROM export_audit_rows(pg_temp.k('j4')) WHERE item_oid = 'NAME'),
                  '④ 同じ条件でも identifiable を含めない依頼は値を伏せる');
SELECT pg_temp.fails($$SELECT count(*) FROM export_item_rows(pg_temp.k('j4'))$$, '23514', '④ 監査証跡の依頼では値の行は読めない', 'EXPORT_KIND%');
SELECT (export_finish(pg_temp.k('j4'), pg_temp.files(1), repeat('f', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j4');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j3'))).status;
SELECT pg_temp.ok((SELECT count(*) = 3 AND bool_and(site_code = '01') FROM export_query_rows(pg_temp.k('j3'))),
                  '④ 施設 01 だけの付与のクエリの一覧は施設 01 の 3 件だけ（施設 02 の取り消しは出ない）');
SELECT (export_finish(pg_temp.k('j3'), pg_temp.files(3), repeat('1', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j3');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j8'))).status;
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(site_code = '01' AND subject_no = 'TEST-001' AND event_oid = 'RAND' AND check_oid = 'EC.VS.001'
                                                   AND message_ja = '架空: Visit のウィンドウ外です' AND query_number = pg_temp.qn(3)
                                                   AND recorded_by = 'exp.dm' AND form_oid = 'VS' AND row_no = 1
                                                   AND current_outcome = 'fail')
                     FROM export_deviation_rows(pg_temp.k('j8'))),
                  '④ 逸脱の一覧の出力（チェックの文面は出力に使う版の spec から、評価単位の今の判定つき）');
SELECT (export_finish(pg_temp.k('j8'), pg_temp.files(1), repeat('2', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j8');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('exp.dm');
INSERT INTO k VALUES ('j12', export_request(23, pg_temp.en(12), 'queries', ARRAY['csv']));
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j12'))).status;
SELECT pg_temp.ok((SELECT count(*) = 4 AND count(*) FILTER (WHERE status = 'closed') = 1 AND count(*) FILTER (WHERE status = 'cancelled') = 1
                     FROM export_query_rows(pg_temp.k('j12')))
                  AND (SELECT jsonb_array_length(messages) = 1 AND messages -> 0 ->> 'kind' = 'answer' AND messages -> 0 ->> 'author' = 'exp.crc1'
                              AND site_code = '01' AND text_ja LIKE '架空の確認%'
                         FROM export_query_rows(pg_temp.k('j12')) WHERE number = pg_temp.qn(1)),
                  '④ クエリの履歴の出力（試験全体: やりとり付き、取り消し・クローズも）');
SELECT pg_temp.fails($$SELECT count(*) FROM export_audit_rows(pg_temp.k('j12'))$$, '23514', '④ クエリの依頼では監査証跡の行は読めない', 'EXPORT_KIND%');
SELECT (export_finish(pg_temp.k('j12'), pg_temp.files(2), repeat('3', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j13'))).status;
SELECT pg_temp.ok((SELECT count(*) >= 4 AND bool_and(masked AND new_value IS NULL AND old_value IS NULL)
                     FROM export_audit_rows(pg_temp.k('j13')) WHERE form_oid = 'DM' AND item_oid = 'NAME')
                  AND (SELECT bool_and(NOT masked AND new_value IS NOT NULL)
                         FROM export_audit_rows(pg_temp.k('j13')) WHERE form_oid = 'DM' AND item_oid = 'BRTHDAT')
                  AND (SELECT count(*) FROM export_audit_rows(pg_temp.k('j13')) WHERE action = 'export.request') >= 3,
                  '④ 条件のない監査証跡の出力: identifiable 項目の変更前後の値は伏せる（ほかの値・出力の依頼の記録は出す）');
SELECT (export_finish(pg_temp.k('j13'), pg_temp.files(1), repeat('4', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j14'))).status;
SELECT (export_start(pg_temp.k('j15'))).status;
SELECT pg_temp.ok((pg_temp.job('j15')).study_version_id = pg_temp.k('u1'), '④ ダミーデータも入力に使う版で作る');
SELECT pg_temp.fails($$SELECT count(*) FROM export_item_rows(pg_temp.k('j15'))$$, '23514', '④ ダミーデータの依頼では臨床データの行を読めない', 'EXPORT_KIND%');
SELECT pg_temp.fails($$SELECT count(*) FROM export_subject_rows(pg_temp.k('j15'))$$, '23514', '④ ダミーデータの依頼では症例の行も読めない', 'EXPORT_KIND%');
SELECT pg_temp.fails($$SELECT export_finish(pg_temp.k('j15'), pg_temp.files(1), repeat('6', 64), p_password => pg_temp.pw())$$, '23514',
                     '④ ダミーデータの zip にはパスワードを付けない', 'EXPORT_PASSWORD%');
SELECT (export_finish(pg_temp.k('j15'), pg_temp.files(1), repeat('6', 64))).status;
SELECT pg_temp.ok((SELECT count(*) FROM export_signature_rows(pg_temp.k('j14'))) = 0, '④ 署名の記録の出力（署名はまだない）');
SELECT (export_finish(pg_temp.k('j14'), pg_temp.files(1), repeat('5', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j12');
SELECT pg_temp.recorded('j13');
SELECT pg_temp.recorded('j14');
SELECT pg_temp.recorded('j15');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ ダウンロード（7.4）: 本人・状態・期限・権限の取り消し・アクセスログ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.ok(export_download(pg_temp.k('j1'), 'EX-023_export.zip') = 'exports/23/' || pg_temp.en(1) || '/EX-023_export.zip',
                  '⑤ 依頼した本人は S3 のキーを受け取る（アプリが 5 分の署名付き URL にする）');
SELECT pg_temp.ok((SELECT count(*) FROM access_logs WHERE study_id = 23 AND event = 'export_download' AND actor_id = pg_temp.uid('exp.dm')
                      AND channel = 'web' AND filters ->> 'job' = pg_temp.en(1) AND filters ->> 'kind' = 'data'
                      AND returned ->> 'file' = 'EX-023_export.zip' AND returned ->> 'rows' = '25'
                      AND (returned ->> 'snapshot_at')::timestamptz = (pg_temp.job('j1')).snapshot_at
                      AND returned ->> 'include_identifiable' = 'false') = 1,
                  '⑤ ダウンロードはアクセスログ export_download に残る（出力・ファイル・件数・抽出時点）');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j1'), 'other.csv')$$, '23514', '⑤ 出力にないファイル', 'EXPORT_FILES%');
INSERT INTO k VALUES ('j10', export_request(23, pg_temp.en(10), 'data', ARRAY['csv']));
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j10'), 'manifest.json')$$, '55000', '⑤ 処理待ちの出力はダウンロードできない', 'EXPORT_STATE%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.dm', 'mcp');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j1'), 'manifest.json')$$, '42501', '⑤ MCP からはダウンロードできない', 'EXPORT_CHANNEL%');
SELECT pg_temp.ctx('exp.pii');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j1'), 'manifest.json')$$, '42501', '⑤ 依頼した本人のほかはダウンロードできない', 'EXPORT_PERMISSION%本人%');
SELECT pg_temp.fails($$SELECT export_password(pg_temp.k('j1'))$$, '42501', '⑤ 依頼した本人のほかはパスワードを見られない', 'EXPORT_PERMISSION%本人%');
SELECT pg_temp.ok(export_download(pg_temp.k('j2'), 'manifest.json') LIKE 'exports/23/%/manifest.json',
                  '⑤ identifiable を含む出力は export.identifiable があればダウンロードできる');
SELECT pg_temp.ctx('exp.mon');
SELECT pg_temp.ok(export_download(pg_temp.k('j3'), 'manifest.json') IS NOT NULL, '⑤ 施設を限った付与の出力もダウンロードできる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
UPDATE role_assignments SET revoked_by = 1, revoked_at = now(), revoke_reason = '架空の権限の見直し'
 WHERE user_id = pg_temp.uid('exp.pii') AND role_id = (SELECT id FROM roles WHERE study_id = 23 AND code = 'X_PII');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.pii');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j2'), 'manifest.json')$$, '42501',
                     '⑤ export.identifiable を取り消した後は identifiable を含む出力をダウンロードできない', 'EXPORT_PERMISSION%export.identifiable%');
COMMIT;
RESET ROLE;
ALTER TABLE export_jobs DISABLE TRIGGER export_jobs_before_update;
UPDATE export_jobs SET expires_at = clock_timestamp() - interval '1 second' WHERE id = pg_temp.k('j8');
ALTER TABLE export_jobs ENABLE TRIGGER export_jobs_before_update;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j8'), 'manifest.json')$$, '55000', '⑤ ダウンロード期限を過ぎた出力', 'EXPORT_EXPIRED%');
SELECT pg_temp.fails($$SELECT export_password(pg_temp.k('j8'))$$, '55000', '⑤ 期限を過ぎた出力のパスワードは見られない（消す前でも）', 'EXPORT_EXPIRED%');
COMMIT;

-- ⑤b zip のパスワード（7.7。決定 36）: 本人の表示・アクセスログ・表は関数だけ・期限の後に消す
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.ok(export_password(pg_temp.k('j1')) = pg_temp.pw(), '⑤b 依頼した本人は暗号化した値を受け取る（アプリが戻して画面に出す）');
SELECT pg_temp.ok((SELECT count(*) FROM access_logs WHERE study_id = 23 AND event = 'export_password' AND actor_id = pg_temp.uid('exp.dm')
                      AND filters ->> 'job' = pg_temp.en(1) AND position('a2FrdQ' in returned::text) = 0) = 1,
                  '⑤b 表示はアクセスログ export_password に残る（パスワードは残さない）');
SELECT pg_temp.fails('SELECT count(*) FROM export_passwords', '42501', '⑤b アプリはパスワードの表を読めない（関数だけが読む）');
SELECT pg_temp.fails('DELETE FROM export_passwords', '42501', '⑤b アプリはパスワードの表を書けない');
SELECT pg_temp.fails('SELECT export_passwords_purge()', '42501', '⑤b 消すのは定期処理だけ', 'EXPORT_CHANNEL%');
SELECT pg_temp.ctx('exp.dm', 'mcp');
SELECT pg_temp.fails($$SELECT export_password(pg_temp.k('j1'))$$, '42501', '⑤b MCP からはパスワードを見られない', 'EXPORT_CHANNEL%');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM export_passwords p JOIN export_jobs j ON j.id = p.job_id WHERE p.expires_at <> j.expires_at AND j.id <> pg_temp.k('j8')) = 0,
                  '⑤b パスワードの期限はダウンロードの期限と同じ');
UPDATE export_passwords SET expires_at = clock_timestamp() - interval '1 second' WHERE job_id = pg_temp.k('j8');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok(export_passwords_purge() = 1 AND export_passwords_purge() = 0, '⑤b 期限を過ぎたパスワードだけを消す');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 失敗（7.3）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT export_fail(pg_temp.k('j10'), ' ')$$, '23514', '⑥ 失敗の内容が要る', 'EXPORT_FILES%');
SELECT export_fail(pg_temp.k('j10'), '架空: 保存先への書き込みに 3 回失敗');
SELECT pg_temp.ok((SELECT status = 'failed' AND error LIKE '架空%' AND finished_at IS NOT NULL AND files IS NULL FROM export_jobs WHERE id = pg_temp.k('j10'))
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.fail' AND target_ref = pg_temp.en(10)) = 1,
                  '⑥ 失敗を記録する（監査証跡 export.fail）');
SELECT pg_temp.fails($$SELECT export_fail(pg_temp.k('j1'), '架空の失敗')$$, '55000', '⑥ 完了した出力は失敗にできない', 'EXPORT_STATE%');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT export_start(pg_temp.k('j10'))$$, '55000', '⑥ 失敗した出力は開始できない（新しく依頼する）', 'EXPORT_STATE%failed%');
ROLLBACK;

-- ---------------------------------------------------------------------
-- ⑦ 盲検（URS-EXP-006、7.5）: 割付群は unblinded スキーマの関数（edc_unblinded）だけ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.stat');
SELECT pg_temp.fails($$SELECT unblinded.export_request_assignments(23, pg_temp.en(6), ARRAY['csv'])$$, '42501',
                     '⑦ アプリの接続（edc_app）は割付群の出力を依頼できない');
SELECT pg_temp.ok(NOT has_schema_privilege('edc_app', 'unblinded', 'USAGE') AND has_schema_privilege('edc_unblinded', 'unblinded', 'USAGE'),
                  '⑦ edc_app は unblinded スキーマ（割付群の表・割付の行の関数）を使えない（盲検の出力に割付群は入りえない）');
COMMIT;
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$SELECT unblinded.export_request_assignments(23, pg_temp.en(6), ARRAY['csv'])$$, '42501',
                     '⑦ rand.unblinded_view がなければ割付群を出せない', 'EXPORT_PERMISSION%rand.unblinded_view%');
SELECT pg_temp.ctx('exp.stat');
SELECT pg_temp.fails($$SELECT unblinded.export_request_assignments(23, pg_temp.en(6), ARRAY['odm'])$$, '23514', '⑦ 割付群の形式は csv・sas', 'EXPORT_FORMAT%');
INSERT INTO k VALUES ('j6', unblinded.export_request_assignments(23, pg_temp.en(6), ARRAY['sas'], '{"encoding": "utf8"}'));
SELECT pg_temp.ok((SELECT unblinded AND kind = 'rand_assignments' AND formats = ARRAY['csv', 'sas'] FROM export_jobs WHERE id = pg_temp.k('j6')),
                  '⑦ 非盲検の統計担当は割付群の出力を依頼できる');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j6'))).status;
SELECT pg_temp.ok((SELECT count(*) FROM unblinded.export_assignment_rows(pg_temp.k('j6'))) = (SELECT count(*) FROM allocations WHERE study_id = 23),
                  '⑦ 割付の行はワーカーが edc_unblinded で読む');
SELECT (export_finish(pg_temp.k('j6'), pg_temp.files(0), repeat('3', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j6');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.stat');
SELECT pg_temp.ok(unblinded.export_download_assignments(pg_temp.k('j6'), 'manifest.json') LIKE 'exports/23/%',
                  '⑦ 割付群の出力は非盲検の画面からダウンロードする');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.download_unblinded' AND target_ref = pg_temp.en(6)) = 1,
                  '⑦ 割付群のダウンロードは監査証跡にも残る');
SELECT pg_temp.fails($$SELECT unblinded.export_download_assignments(pg_temp.k('j1'), 'manifest.json')$$, '23514',
                     '⑦ 非盲検の画面から盲検の出力はダウンロードしない', 'EXPORT_NOT_FOUND%');
SELECT pg_temp.ok(unblinded.export_password_assignments(pg_temp.k('j6')) = pg_temp.pw(), '⑦ 割付群の出力のパスワードは非盲検の画面で見る');
SELECT pg_temp.fails($$SELECT unblinded.export_password_assignments(pg_temp.k('j1'))$$, '23514',
                     '⑦ 非盲検の画面から盲検の出力のパスワードは見られない', 'EXPORT_NOT_FOUND%');
SELECT pg_temp.fails('SELECT count(*) FROM export_passwords', '42501', '⑦ 非盲検の接続もパスワードの表は読めない');
COMMIT;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('exp.stat');
SELECT pg_temp.fails($$SELECT export_download(pg_temp.k('j6'), 'manifest.json')$$, '42501', '⑦ 盲検の画面から割付群の出力はダウンロードできない',
                     'EXPORT_UNBLINDED%');
SELECT pg_temp.fails($$SELECT export_password(pg_temp.k('j6'))$$, '42501', '⑦ 盲検の画面から割付群の出力のパスワードは見られない', 'EXPORT_UNBLINDED%');
SELECT pg_temp.ok((SELECT returned ->> 'unblinded' = 'true' FROM access_logs WHERE study_id = 23 AND event = 'export_download'
                    AND filters ->> 'job' = pg_temp.en(6)),
                  '⑦ アクセスログに非盲検の出力の印');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦b キーオープン（DS-09 決定 21・8.1）: 承認の後のデータの出力だけが群を読む（export_key_open_rows。所有者の権限）。
--     割付とキーオープンはテストだけの割り当てで直接入れる（申請と承認の関数の流れは 11_signatures_test.sql ⑯）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm');
INSERT INTO k VALUES ('j16', export_request(23, pg_temp.en(16), 'data', ARRAY['csv']));
INSERT INTO k VALUES ('j17', export_request(23, pg_temp.en(17), 'dummy', ARRAY['csv'],
                                            '{"subjects": 5, "site_count": 1, "seed": 7, "missing_rate": 0}'));
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j16'))).status;
SELECT pg_temp.ok((pg_temp.job('j16')).key_open_id IS NULL, '⑦b キーオープンの前のデータの出力はキーオープンに結ばない');
SELECT pg_temp.fails($$SELECT count(*) FROM export_key_open_rows(pg_temp.k('j16'))$$, '42501', '⑦b キーオープンの前の出力は群を読めない',
                     'EXPORT_KEY_OPEN%');
ROLLBACK;
RESET ROLE;
-- 割付 2 例（群 A・B、因子 1 つ）と承認済みのキーオープン
WITH a AS (
  INSERT INTO allocations (study_id, subject_id, seq, allocation_no, allocated_on, allocated_by, method, rand_id, design_digest, study_version_id,
                           event_instance_id, stratum, levels, factors, request_id)
  SELECT 23, s.id, row_number() OVER (ORDER BY s.subject_no), 'R-' || right(s.subject_no, 3), pg_temp.today() - 60, pg_temp.uid('exp.crc1'),
         'permuted_block', 'R1', repeat('c', 64), pg_temp.k('u1'),
         (SELECT ei.id FROM event_instances ei WHERE ei.study_id = 23 AND ei.subject_id = s.id ORDER BY ei.id LIMIT 1),
         'DM.SEX=' || CASE WHEN s.subject_no = 'TEST-001' THEN 'M' ELSE 'F' END,
         ARRAY[CASE WHEN s.subject_no = 'TEST-001' THEN 'M' ELSE 'F' END], '[{"item": "DM.SEX"}]', 'req_' || repeat('3', 26)
    FROM subjects s WHERE s.study_id = 23 AND s.subject_no IN ('TEST-001', 'TEST-002')
  RETURNING id, subject_id, stratum, levels)
INSERT INTO unblinded.allocation_arms (study_id, allocation_id, arm, u, counts, stratum, levels)
SELECT 23, a.id, CASE WHEN s.subject_no = 'TEST-001' THEN 'A' ELSE 'B' END, 1, '{}', a.stratum, a.levels
  FROM a JOIN subjects s ON s.study_id = 23 AND s.id = a.subject_id;
WITH x AS (
  INSERT INTO key_opens (study_id, lock_id, request_reason, requested_by, request_id, status, decided_at, decided_by, decide_comment,
                         decide_request_id)
  VALUES (23, 0, '架空の最終解析のため', pg_temp.uid('exp.dm'), 'req_' || repeat('1', 26), 'approved', now(), pg_temp.uid('exp.stat'),
          '架空の承認', 'req_' || repeat('2', 26))
  RETURNING id)
INSERT INTO k SELECT 'ko', id FROM x;
CREATE TEMP TABLE kr (subject_no text, allocation_no text, arm text, levels text[]);
GRANT SELECT, INSERT ON kr TO edc_app;
SET ROLE edc_app;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j16'))).status;
SELECT pg_temp.ok((pg_temp.job('j16')).key_open_id = pg_temp.k('ko'), '⑦b 開始で、抽出時点の承認済みのキーオープンをデータの出力に結ぶ');
INSERT INTO kr SELECT subject_no, allocation_no, arm, levels FROM export_key_open_rows(pg_temp.k('j16'));
SELECT pg_temp.ok(NOT has_schema_privilege('edc_app', 'unblinded', 'USAGE'),
                  '⑦b それでも edc_app は群の表を直接は読めない（読めるのは結ばれた出力の関数だけ）');
SELECT (export_finish(pg_temp.k('j16'), pg_temp.files(3), repeat('4', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j17'))).status;
SELECT pg_temp.ok((pg_temp.job('j17')).key_open_id IS NULL, '⑦b ダミーデータの出力はキーオープンに結ばない');
SELECT pg_temp.fails($$SELECT count(*) FROM export_key_open_rows(pg_temp.k('j17'))$$, '23514', '⑦b ダミーデータの依頼では群を読めない', 'EXPORT_KIND%');
SELECT (export_finish(pg_temp.k('j17'), pg_temp.files(5), repeat('5', 64))).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j16'), pg_temp.recorded('j17');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.ok(export_download(pg_temp.k('j16'), 'manifest.json') LIKE 'exports/23/%',
                  '⑦b キーオープンの後のデータの出力も、依頼した本人が盲検の画面からダウンロードする');
SELECT pg_temp.ok((SELECT (returned ->> 'key_open_id')::bigint = pg_temp.k('ko') FROM access_logs
                    WHERE study_id = 23 AND event = 'export_download' AND filters ->> 'job' = pg_temp.en(16)),
                  '⑦b ダウンロードのアクセスログにキーオープンの印');
SELECT pg_temp.ok((SELECT (new_value ->> 'key_open_id')::bigint = pg_temp.k('ko') FROM audit_events
                    WHERE study_id = 23 AND action = 'export.complete' AND target_ref = pg_temp.en(16))
                  AND (SELECT new_value -> 'key_open_id' = 'null'::jsonb FROM audit_events
                        WHERE study_id = 23 AND action = 'export.complete' AND target_ref = pg_temp.en(1)),
                  '⑦b 完了の監査証跡にキーオープンを残す（キーオープンの前の出力は null）');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(kr.arm = x.arm AND kr.allocation_no = a.allocation_no AND kr.levels = a.levels)
                          AND bool_and(kr.arm = CASE WHEN kr.subject_no = 'TEST-001' THEN 'A' ELSE 'B' END)
                     FROM kr JOIN subjects s ON s.study_id = 23 AND s.subject_no = kr.subject_no
                     JOIN allocations a ON a.study_id = 23 AND a.subject_id = s.id
                     JOIN unblinded.allocation_arms x ON x.study_id = 23 AND x.allocation_id = a.id),
                  '⑦b キーオープンの後のデータの出力のワーカーは、割り付けた全症例の割付番号・群・因子の水準を読める');
SELECT pg_temp.fails($$UPDATE export_jobs SET key_open_id = NULL WHERE id = pg_temp.k('j16')$$, '42501',
                     '⑦b 出力に結んだキーオープンは書き換えられない', '%完了の記録の時刻%');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑧ 監査証跡・アクセスログの画面の検索（8 章、URS-AUD-006）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.ok((SELECT count(*) >= 2 AND bool_and(NOT masked AND subject_no = 'TEST-001' AND form_oid = 'DM' AND item_oid = 'NAME')
                          AND bool_or(action = 'item_data.update' AND reason = '架空の転記ミスの訂正' AND new_value IS NOT NULL)
                     FROM audit_search(23, '{"subject": "TEST-001", "form": "DM", "item": "NAME"}')),
                  '⑧ 症例・フォーム・項目で検索できる。症例の施設の data.view があれば identifiable の値も見える');
SELECT pg_temp.ok((SELECT count(*) > 0 AND bool_and(actor_login = 'exp.crc2') FROM audit_search(23, '{"user": "exp.crc2"}', 0, 500)),
                  '⑧ ユーザーで検索できる');
SELECT pg_temp.ok((SELECT count(*) FROM audit_search(23, jsonb_build_object('from', pg_temp.today() + 1))) = 0
                  AND (SELECT count(*) FROM audit_search(23, jsonb_build_object('from', pg_temp.today() - 1, 'to', pg_temp.today()))) > 0,
                  '⑧ 期間（利用者のタイムゾーンの日付）で検索できる');
INSERT INTO k VALUES ('p1', (SELECT max(seq) FROM audit_search(23, '{}', 0, 2)));
SELECT pg_temp.ok((SELECT count(*) = 2 AND min(seq) > pg_temp.k('p1') FROM audit_search(23, '{}', pg_temp.k('p1'), 2)),
                  '⑧ 1 回に返す件数を限り、続きは最後の番号から読む');
SELECT pg_temp.fails($$SELECT count(*) FROM audit_search(23, '{}', 0, 501)$$, '23514', '⑧ 1 回に返すのは 500 件まで', 'EXPORT_OPTIONS%');
SELECT pg_temp.fails($$SELECT count(*) FROM audit_search(23, '{"site": "01"}')$$, '23514', '⑧ 知らない条件', 'EXPORT_OPTIONS%');
SELECT pg_temp.ok(pg_temp.views('audit_search') = 6
                  AND (SELECT count(*) FROM access_logs WHERE study_id = 23 AND event = 'audit_view' AND tool = 'audit_search'
                          AND actor_id = pg_temp.uid('exp.dm') AND filters ->> 'subject' = 'TEST-001' AND filters ->> 'item' = 'NAME') = 1,
                  '⑧ 検索するたびにアクセスログ audit_view に条件を残す（エラーになった検索は残らない）');
-- 新しい順（画面の既定。2026-12-13）: 最新から降順、続きは最後の番号より前を読む。古い順と同じ行の集まり
INSERT INTO k VALUES ('d1', (SELECT min(seq) FROM audit_search(23, '{}', 0, 3, true)));
SELECT pg_temp.ok((SELECT array_agg(seq) FROM audit_search(23, '{}', 0, 3, true))
                    = (SELECT array_agg(seq ORDER BY seq DESC) FROM (SELECT seq FROM audit_events WHERE study_id = 23 ORDER BY seq DESC LIMIT 3) x)
                  AND (SELECT count(*) = 2 AND max(seq) < pg_temp.k('d1') FROM audit_search(23, '{}', pg_temp.k('d1'), 2, true))
                  AND (SELECT array_agg(seq ORDER BY seq) FROM audit_search(23, '{"user": "exp.crc2"}', 0, 500, true))
                      = (SELECT array_agg(seq ORDER BY seq) FROM audit_search(23, '{"user": "exp.crc2"}', 0, 500)),
                  '⑧ 新しい順に読め、続きは最後の番号より前から読む（古い順と同じ行）');
SELECT pg_temp.ok((SELECT filters ->> 'order' FROM access_logs WHERE study_id = 23 AND event = 'audit_view' AND tool = 'audit_search'
                      AND (filters ->> 'after_seq')::bigint = pg_temp.k('d1')) = 'desc',
                  '⑧ 並びも audit_view の条件に残す');
COMMIT;
-- ログイン ID を変えた人（メールに合わせて。DS-02 3.1。2026-12-19）は、新しい ID でも前の記録を検索できる（試したら戻す）
BEGIN;
SELECT pg_temp.ctx('exp.dm');
INSERT INTO k VALUES ('lu1', (SELECT count(*) FROM audit_search(23, '{"user": "exp.crc2"}', 0, 500)));
UPDATE users SET email = 'Exp.Crc2.New@example.invalid', login = 'exp.crc2.new@example.invalid' WHERE login = 'exp.crc2';
SELECT pg_temp.ok(pg_temp.k('lu1') > 0
                  AND (SELECT count(*) FROM audit_search(23, '{"user": "exp.crc2.new@example.invalid"}', 0, 500)) = pg_temp.k('lu1')
                  AND (SELECT count(*) FROM audit_search(23, '{"user": "exp.crc2"}', 0, 500)) = pg_temp.k('lu1'),
                  '⑧ ログイン ID を変えた人の前の記録を、新しい ID でも前の ID でも検索できる');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('exp.qa');
SELECT pg_temp.ok((SELECT count(*) >= 2 AND bool_and(masked AND new_value IS NULL AND old_value IS NULL)
                     FROM audit_search(23, '{"subject": "TEST-001", "form": "DM", "item": "NAME"}')),
                  '⑧ 症例の施設の data.view がなければ identifiable の値は伏せる');
SELECT pg_temp.ok((SELECT count(*) >= 7 AND bool_and(event = 'audit_view') FROM access_log_search(23, '{"event": "audit_view"}', 0, 500)),
                  '⑧ アクセスログを出来事で検索できる（検索自体も audit_view に残る）');
-- 関数の中の検索は、その呼び出しで残した audit_view を見る（新しい順なら 1 行目になる）
SELECT pg_temp.ok((SELECT count(*) = 3 AND bool_and(prev IS NULL OR id < prev)
                          AND bool_or(n = 1 AND tool = 'access_log_search' AND filters ->> 'order' = 'desc')
                     FROM (SELECT r.id, r.tool, r.filters, r.ordinality AS n, lag(r.id) OVER (ORDER BY r.ordinality) AS prev
                             FROM access_log_search(23, '{"event": "audit_view"}', 0, 3, true) WITH ORDINALITY AS r) x),
                  '⑧ アクセスログも新しい順に読める');
-- 症例での絞り込み（画面での閲覧の subject_ids と、緊急キーオープンの subject_id。DS-01 8 章。試したら戻す）
SAVEPOINT al_subject;
INSERT INTO access_logs (study_id, event, actor_id, channel, tool, returned, request_id)
SELECT 23, 'data_read', edc_current_user_id(), 'web', 'form_view',
       jsonb_build_object('subject_ids', jsonb_build_array(s.id), 'forms', jsonb_build_array('SCR/DM')), edc_ctx('request_id')
  FROM subjects s WHERE s.study_id = 23 AND s.subject_no = 'TEST-001';
INSERT INTO access_logs (study_id, event, actor_id, channel, returned, request_id)
SELECT 23, 'emergency_unblind', edc_current_user_id(), 'web', jsonb_build_object('subject_id', s.id), edc_ctx('request_id')
  FROM subjects s WHERE s.study_id = 23 AND s.subject_no = 'TEST-001';
SELECT pg_temp.ok((SELECT count(*) >= 2 AND bool_or(tool = 'form_view') AND bool_or(event = 'emergency_unblind')
                          AND bool_and('TEST-001' = ANY (string_to_array(subject_nos, ' ')))
                     FROM access_log_search(23, '{"subject": "TEST-001"}', 0, 500)),
                  '⑧ アクセスログを症例で検索でき、行に症例番号が出る');
SELECT pg_temp.ok((SELECT count(*) = 0 FROM access_log_search(23, '{"subject": "NO-SUCH"}', 0, 500)), '⑧ ない症例番号では 0 件');
ROLLBACK TO SAVEPOINT al_subject;
SELECT pg_temp.ctx('exp.crc1');
SELECT pg_temp.fails($$SELECT count(*) FROM audit_search(23, '{}')$$, '42501', '⑧ audit.read がなければ監査証跡を見られない', 'EXPORT_PERMISSION%');
SELECT pg_temp.ctx('exp.dm', 'mcp');
SELECT pg_temp.fails($$SELECT count(*) FROM audit_search(23, '{}')$$, '42501', '⑧ MCP からは監査証跡を見られない', 'EXPORT_CHANNEL%');
SELECT pg_temp.ctx('exp.gaud', 'web', true);
SELECT pg_temp.ok((SELECT count(*) BETWEEN 1 AND 10 FROM audit_search(0, '{}', 0, 10)), '⑧ 全体の監査証跡は audit.read_global で見られる');
SELECT pg_temp.ctx('exp.dm', 'web', true);
SELECT pg_temp.fails($$SELECT count(*) FROM audit_search(0, '{}')$$, '42501', '⑧ audit.read_global がなければ全体は見られない', 'EXPORT_PERMISSION%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ アクセスログの出力（試験・全体）
-- ---------------------------------------------------------------------
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT (export_start(pg_temp.k('j5'))).status;
SELECT pg_temp.ok((SELECT count(*) = (SELECT count(*) FROM access_logs WHERE study_id = 23 AND event = 'audit_view') AND bool_and(event = 'audit_view')
                     FROM export_access_log_rows(pg_temp.k('j5'))),
                  '⑨ アクセスログの出力は条件（出来事）で絞り、抽出時点の全件を出す');
SELECT (export_finish(pg_temp.k('j5'), pg_temp.files(9), repeat('4', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.recorded('j5');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system', true);
SELECT (export_start(pg_temp.k('j7'))).status;
SELECT pg_temp.ok((SELECT count(*) FROM export_access_log_rows(pg_temp.k('j7'))) = (SELECT count(*) FROM access_logs WHERE study_id = 0)
                  AND (SELECT count(*) FROM access_logs WHERE study_id = 0) > 0,
                  '⑨ 全体のアクセスログの出力（ログインなど）');
SELECT (export_finish(pg_temp.k('j7'), pg_temp.files(1), repeat('5', 64), p_password => pg_temp.pw())).status;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
SELECT pg_temp.recorded('j7');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 0 AND action = 'export.complete' AND target_ref = pg_temp.en(7)) = 1,
                  '⑨ 全体の出力の完了は全体の監査証跡に残る');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑩ KRI（10 章）: 施設ごとの集計値だけ。画面・CSV・MCP の kri_get が同じ関数
--   基準日 = 今日 + 10 日（開いたイベントが猶予 7 日を過ぎた扱い）
--   施設 01: 期待フォーム 5（TEST-001 の SCR・RAND・AE の AE と CM、TEST-002 の SCR）、未入力 1（CM は未作成。AE は行がすべて入力完了）
--            期限超過 5（TEST-001 の W4、TEST-002 の RAND。TEST-002 の W4 は中止の後なので数えない。Visit ごとの起点（DS-05 7.2）:
--            TEST-001 の OBS は起点が項目 VS.VSDAT（60 日前）で Day 35 が 25 日前、TEST-002 は起点の値がないので数えない。
--            ENR は起点が登録日（70 日前）で TEST-001・TEST-002 の 2 つ（TEST-002 の中止は窓の終わりの後））
--   施設 02: 期待 1・未入力 1（TEST-003 の DM は入力中）、割付日が起点の Visit は割付がないので数えず、登録日（5 日前）が起点の ENR の 1
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.crc1');
SELECT pg_temp.fails($$SELECT count(*) FROM kri_site_stats(23)$$, '42501', '⑩ kri.read がなければ KRI を見られない', 'EXPORT_PERMISSION%kri.read%');
SELECT pg_temp.ctx('exp.dm', 'mcp');
INSERT INTO k VALUES ('dp1', (SELECT count(*) FROM item_data d JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
                                JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
                                JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
                               WHERE d.study_id = 23 AND s.study_site_id = pg_temp.ss('01')));
SELECT pg_temp.ok((SELECT subjects = 2 AND expected_forms = 5 AND missing_forms = 1 AND missing_form_rate = 0.200
                          AND data_points = pg_temp.k('dp1') AND queries = 3 AND queries_per_100 = round(300.0 / pg_temp.k('dp1'), 2)
                          AND answered_queries = 1 AND median_answer_days = 0.0 AND deviations = 1 AND overdue_visits = 5
                     FROM kri_site_stats(23, pg_temp.today() + 10) WHERE site_code = '01'),
                  '⑩ 施設 01: 症例数・未入力率・100 件あたりのクエリ数（取り消しを除く）・回答までの日数の中央値・逸脱・期限超過 Visit');
SELECT pg_temp.ok((SELECT subjects = 1 AND expected_forms = 1 AND missing_form_rate = 1.000 AND queries = 0 AND queries_per_100 = 0.00
                          AND median_answer_days IS NULL AND deviations = 0 AND overdue_visits = 1
                     FROM kri_site_stats(23, pg_temp.today() + 10) WHERE site_code = '02'),
                  '⑩ 施設 02: 取り消したクエリは数えない。割付前の症例は、割付日が起点の Visit を期限超過に数えず、登録日が起点の Visit は数える（Day 1 は Visit ごとの起点。DS-05 7.2）');
SELECT pg_temp.ok((SELECT bool_and(expected_forms = 0 AND missing_form_rate IS NULL) AND sum(overdue_visits) = 6 FROM kri_site_stats(23, pg_temp.today())),
                  '⑩ 開いてから猶予日数（7 日）を過ぎていないイベントのフォームは未入力に数えない');
SELECT pg_temp.ok(kri_study_median(23, pg_temp.today() + 10) @> '{"missing_form_rate": 0.600, "overdue_visits": 3, "deviations": 0.5}',
                  '⑩ 試験の中央値（症例のいる施設の値の中央値。MCP の study_median）');
SELECT pg_temp.ok((SELECT r.median = kri_study_median(23, pg_temp.today() + 10)
                          AND r.sites = (SELECT jsonb_agg(to_jsonb(k) ORDER BY k.site_code) FROM kri_site_stats(23, pg_temp.today() + 10) k)
                     FROM kri_study_report(23, pg_temp.today() + 10) r),
                  '⑩ 施設ごとの行と中央値を 1 回の集計から返す（kri_study_report）');
SELECT pg_temp.fails($$SELECT count(*) FROM kri_site_stats(23, NULL, 91)$$, '23514', '⑩ 猶予日数は 0〜90 日', 'EXPORT_OPTIONS%');
COMMIT;
-- 起点の項目は入力中（一時保存）の値も使う（画面の Visit の予定と同じ。DS-05 7.2）。TEST-001 の VS の入力完了を取り消して数え、戻す
BEGIN;
SELECT pg_temp.ctx('exp.crc1');
SELECT set_config('app.reason', '架空の確かめのための取り消し', true);
UPDATE form_instances SET entry_status = 'in_progress' WHERE study_id = 23 AND id = pg_temp.k('vs1');
SELECT pg_temp.ctx('exp.dm', 'mcp');
SELECT pg_temp.ok((SELECT overdue_visits = 5 FROM kri_site_stats(23, pg_temp.today() + 10) WHERE site_code = '01')
                  AND (SELECT entry_status = 'in_progress' FROM form_instances WHERE study_id = 23 AND id = pg_temp.k('vs1')),
                  '⑩ Visit の起点の項目（VS.VSDAT）は入力中の値も使う（DS-05 7.2）');
ROLLBACK;

-- ---------------------------------------------------------------------
-- ⑪ 表の保護: 書くのは関数だけ。状態の移り方を DB が守る
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm');
SELECT pg_temp.fails($$INSERT INTO export_jobs (study_id, number, kind, formats, requested_by, channel, request_id)
                       VALUES (23, pg_temp.en(98), 'data', ARRAY['csv'], 1, 'web', edc_ctx('request_id'))$$, '42501',
                     '⑪ アプリは依頼の表に直接書けない');
SELECT pg_temp.fails($$UPDATE export_jobs SET include_identifiable = true WHERE id = pg_temp.k('j1')$$, '42501', '⑪ アプリは依頼を書き換えられない');
SELECT pg_temp.fails($$DELETE FROM export_jobs WHERE id = pg_temp.k('j1')$$, '42501', '⑪ アプリは依頼を消せない');
COMMIT;
RESET ROLE;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$UPDATE export_jobs SET manifest_sha256 = repeat('9', 64) WHERE id = pg_temp.k('j1')$$, '42501',
                     '⑪ 完了した依頼の結果は書き換えられない（変えられるのは完了の記録の時刻だけ）', '%完了の記録の時刻%');
SELECT pg_temp.fails($$UPDATE export_jobs SET status = 'queued', started_at = NULL WHERE id = pg_temp.k('j10')$$, '42501',
                     '⑪ 失敗した依頼を処理待ちに戻せない', '%failed から queued%');
SELECT pg_temp.fails($$DELETE FROM export_jobs WHERE id = pg_temp.k('j1')$$, '42501', '⑪ 依頼は消せない');
COMMIT;
RESET ROLE;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑫ 監査証跡の件数と連鎖
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('exp.dm', 'web', true);
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.request') = 15
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.complete') = 14
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.fail') = 1
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 23 AND action = 'export.download_unblinded') = 1
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 0 AND action LIKE 'export.%') = 2,
                  '⑫ 監査証跡の件数（依頼 15・完了 14・失敗 1・割付群のダウンロード 1、全体は依頼と完了 1 件ずつ）');
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(23)) AND (SELECT ok FROM audit_verify_chain(0)),
                  '⑫ 出力の監査証跡も連鎖が正しい（試験 23・全体）');
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
