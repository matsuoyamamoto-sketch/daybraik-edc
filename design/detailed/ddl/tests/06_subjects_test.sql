-- =====================================================================
-- 06_subjects_test.sql  症例・データ入力の DDL のテスト（DS-05 17 章 ①〜㉑）
--
-- 実行: 00〜05 の DDL と 03〜05 のテストを適用したデータベース（run_tests.ps1 の edc_modules）に、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。
--       試験 4（同意取得後に登録）・5（適格性の確認後に登録、撤回データは除外）をこのテストで作る。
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
         set_config('app.request_id', 'req_' || lpad(coalesce(pg_temp.uid(p_login), 1)::text, 26, '0'), true),
         set_config('app.mcp_plan_id', CASE p_channel WHEN 'mcp' THEN 'pln_' || repeat('6', 26) ELSE '' END, true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true),
         set_config('app.reason', '', true);
$$;
CREATE FUNCTION pg_temp.reason(p_text text) RETURNS void
LANGUAGE sql AS $$ SELECT set_config('app.reason', p_text, true) $$;

-- 施設の時刻帯（Asia/Tokyo）の今日
CREATE FUNCTION pg_temp.today() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Tokyo')::date $$;

-- 下書きと UAT 版を作り、UAT 版の ID を返す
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

-- ID を引く
CREATE FUNCTION pg_temp.subj(p_study bigint, p_no text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM subjects WHERE study_id = p_study AND subject_no = p_no $$;
CREATE FUNCTION pg_temp.ss(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;

-- Visit を開く・フォームを作る・行を作る・値を入れる（ID を返す）
CREATE FUNCTION pg_temp.ev(p_study bigint, p_no text, p_event text, p_repeat integer DEFAULT 1, p_confirm boolean DEFAULT false) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO event_instances (study_id, subject_id, event_oid, repeat_no, opened_after_end_confirmed)
  VALUES (p_study, pg_temp.subj(p_study, p_no), p_event, p_repeat, p_confirm) RETURNING id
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
CREATE FUNCTION pg_temp.val(p_study bigint, p_fi bigint, p_group text, p_row integer, p_item text, p_value text,
                            p_source text DEFAULT 'entry') RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, source)
  VALUES (p_study, p_fi, p_group, p_row, p_item, p_value, p_source) RETURNING id
$$;

-- フォームの ID・値の ID を名前で覚える表（テストの中だけ）
CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
GRANT SELECT, INSERT ON k TO edc_app, edc_unblinded;

-- 環境は UAT（テスト症例のテストのため。⑬ で本番に切り替える）
INSERT INTO edc_environment (env) VALUES ('uat');

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 4（同意取得後）・試験 5（適格性の確認後、撤回データは除外）・施設・UAT 版
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{4,5}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['ent.a', 'ent.b', 'ent.pi']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (4, 'EX-004', '架空試験 4', 'non_gcp', 'open', 10, 'setup'),
  (5, 'EX-005', '架空試験 5', 'non_gcp', 'open', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(4) + edc_create_study_partitions(5) >= 2
                  AND to_regclass('item_data_s4') IS NOT NULL AND to_regclass('item_group_rows_s5') IS NOT NULL,
                  '準備 試験の区画（item_data・item_group_rows を含む）を作れる');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ent.a', '{4,5}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES
  (4, '01', '架空東病院'), (4, '02', '架空西病院'), (4, '03', '架空南病院'), (5, '01', '架空東病院');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (4, 'E_PI', '架空 責任医師', '{form.sign}'), (5, 'E_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('ent.pi'), ss.study_id, ss.site_id, r.id, 1
  FROM study_sites ss JOIN roles r ON r.study_id = ss.study_id AND r.code = 'E_PI'
 WHERE (ss.study_id, ss.site_code) IN ((4, '01'), (4, '02'), (5, '01'));
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling'
 WHERE (study_id, site_code) IN ((4, '01'), (4, '02'), (5, '01'));
SELECT pg_temp.uat_spec(4, $j${
  "study": {"oid": "EX-004"},
  "events": [
    {"oid": "SCR", "type": "scheduled", "forms": ["DM"]},
    {"oid": "W4",  "type": "scheduled", "forms": ["VS", {"form": "DM", "retired": {"reason": {"ja": "架空の改訂で W4 の DM をやめた"}}}]},
    {"oid": "EOT", "type": "scheduled", "allow_after_end": true, "forms": ["DS"]},
    {"oid": "FU",  "type": "follow_up", "repeating": true, "max_repeats": 3, "forms": ["FUP"]},
    {"oid": "AE",  "type": "log", "forms": ["AE"]},
    {"oid": "OLD", "type": "scheduled", "forms": ["VS"], "retired": {"reason": {"ja": "架空の使用終了"}}}
  ],
  "forms": [
    {"oid": "DM",  "item_groups": [{"oid": "DM",  "items": [{"oid": "BRTHDAT"}, {"oid": "SEX", "required": true}]}]},
    {"oid": "VS",  "item_groups": [{"oid": "VS",  "items": [{"oid": "VSDAT"}, {"oid": "SYSBP"}, {"oid": "BMI"}]}]},
    {"oid": "DS",  "item_groups": [{"oid": "DS",  "items": [{"oid": "DSDECOD"}]}]},
    {"oid": "FUP", "item_groups": [{"oid": "FUP", "items": [{"oid": "FUDAT"}]}]},
    {"oid": "AE",  "item_groups": [{"oid": "AE", "repeating": true, "items": [{"oid": "AETERM", "required": true}, {"oid": "AESTDAT"}]}]}
  ]}$j$::jsonb);
SELECT pg_temp.uat_spec(5, $j${
  "study": {"oid": "EX-005", "subjects": {"registration": "after_eligibility", "withdrawal_data": "exclude"}},
  "events": [
    {"oid": "SCR", "type": "scheduled", "forms": ["DM"]},
    {"oid": "FU",  "type": "follow_up", "forms": ["DM"]},
    {"oid": "AE",  "type": "log", "forms": ["DM"]}
  ],
  "forms": [{"oid": "DM", "item_groups": [{"oid": "DM", "items": [{"oid": "SEX"}]}]}]}$j$::jsonb);
SELECT pg_temp.ok((SELECT count(*) FROM study_sites WHERE study_id IN (4, 5) AND status = 'enrolling') = 3, '準備 施設と UAT 版を作れる');
COMMIT;

-- ---------------------------------------------------------------------
-- ① ② ③ 症例の登録・番号・初めの状態
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4,5}');
INSERT INTO subjects (study_id, study_site_id, subject_no, enrolled_on, status, randomized_on)
VALUES (4, pg_temp.ss(4, '01'), 'X-999', '2020-01-01', 'randomized', '2020-01-02');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (4, pg_temp.ss(4, '01'), 'X'), (4, pg_temp.ss(4, '02'), 'X');
SELECT pg_temp.ok((SELECT array_agg(subject_no ORDER BY id) FROM subjects WHERE study_id = 4) = ARRAY['01-001', '01-002', '02-001'],
                  '① 症例番号は施設番号＋施設内連番（指定しても上書き）');
SELECT pg_temp.ok((SELECT bool_and(enrolled_on = pg_temp.today() AND status = 'screening' AND randomized_on IS NULL
                                   AND registered_by = pg_temp.uid('ent.a'))
                     FROM subjects WHERE study_id = 4),
                  '① ③ 登録日・記録者は DB が入れ、同意取得後の登録ではスクリーニング中');
SELECT pg_temp.fails($$INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (4, pg_temp.ss(4, '03'), 'X')$$, '55000',
                     '② 準備中の施設には登録できない');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (5, pg_temp.ss(5, '01'), 'X');
SELECT pg_temp.ok((SELECT status = 'enrolled' AND eligibility_confirmed_on = enrolled_on FROM subjects WHERE study_id = 5),
                  '③ 適格性の確認後の登録では組み入れで、適格性の確認日は登録日');
SELECT pg_temp.ctx('ent.a', '{4}', 'mcp');
SELECT pg_temp.fails($$INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (4, pg_temp.ss(4, '01'), 'X')$$, '42501',
                     '② MCP からは症例を登録できない（テスト症例を除く）');
COMMIT;
RESET ROLE;
UPDATE subject_counters SET last_seq = 998 WHERE study_id = 4 AND study_site_id = (SELECT id FROM study_sites WHERE study_id = 4 AND site_code = '01');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (4, pg_temp.ss(4, '01'), 'X'), (4, pg_temp.ss(4, '01'), 'X');
SELECT pg_temp.ok(pg_temp.subj(4, '01-999') IS NOT NULL AND pg_temp.subj(4, '01-1000') IS NOT NULL, '① 1000 番目から桁を増やす');
SELECT pg_temp.fails($$UPDATE subjects SET subject_no = '01-777' WHERE id = pg_temp.subj(4, '01-999')$$, '42501',
                     '① 症例番号は変えられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ ⑤ 状態の遷移
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.b', '{4,5}');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'enrolled' WHERE id = pg_temp.subj(4, '01-001')$$, '23514',
                     '④ 組み入れには適格性の確認日が要る');
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() WHERE id = pg_temp.subj(4, '01-001');
SELECT pg_temp.ok((SELECT status = 'enrolled' AND status_changed_by = pg_temp.uid('ent.b') FROM subjects WHERE id = pg_temp.subj(4, '01-001')),
                  '④ スクリーニング中から組み入れにでき、変えた人は DB が入れる');
SELECT pg_temp.fails($$UPDATE subjects SET randomized_on = pg_temp.today() WHERE id = pg_temp.subj(4, '01-001')$$, '42501',
                     '④ 割付日は画面の更新では入れられない（DS-09）');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'randomized' WHERE id = pg_temp.subj(4, '01-001')$$, '23514',
                     '④ 割付日なしに割付済みにはできない');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'completed', ended_on = pg_temp.today() WHERE id = pg_temp.subj(4, '01-002')$$, '55000',
                     '④ スクリーニング中から完了へは行けない');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'discontinued' WHERE id = pg_temp.subj(4, '01-001')$$, '23514',
                     '④ 中止には終了日が要る');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() + 1 WHERE id = pg_temp.subj(4, '01-001')$$, '23514',
                     '④ 未来の日付は入れられない');
SELECT pg_temp.fails($$UPDATE subjects SET consent_withdrawn_on = pg_temp.today() WHERE id = pg_temp.subj(4, '01-001')$$, '23514',
                     '④ 同意撤回は中止・スクリーニング脱落と一緒に記録する');
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() WHERE id = pg_temp.subj(4, '01-001');
UPDATE subjects SET status = 'screen_failed', ended_on = pg_temp.today() WHERE id = pg_temp.subj(4, '01-002');
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today(), consent_withdrawn_on = pg_temp.today()
 WHERE study_id = 5;
SELECT pg_temp.ok((SELECT withdrawal_data_use = 'exclude' FROM subjects WHERE study_id = 5),
                  '④ 同意撤回では spec の撤回データの扱い（exclude）を写す');
-- ⑤ 訂正
SELECT pg_temp.fails($$UPDATE subjects SET status = 'randomized' WHERE study_id = 5$$, '55000', '⑤ 割付前の症例は割付済みには戻せない');
UPDATE subjects SET status = 'enrolled' WHERE study_id = 5;
SELECT pg_temp.ok((SELECT ended_on IS NULL AND consent_withdrawn_on IS NULL AND withdrawal_data_use IS NULL FROM subjects WHERE study_id = 5),
                  '⑤ 訂正で終了日・撤回日・撤回データの扱いが消える');
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today(), consent_withdrawn_on = pg_temp.today() WHERE study_id = 5;
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 定義にないイベント・フォーム・繰り返し
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
INSERT INTO k VALUES ('scr', pg_temp.ev(4, '02-001', 'SCR'));
SELECT pg_temp.ok((SELECT opened_by = pg_temp.uid('ent.a') AND channel = 'web' FROM event_instances WHERE id = (SELECT id FROM k WHERE name = 'scr')),
                  '⑥ Visit を開いた人・経路は DB が入れる');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '02-001', 'XYZ')$$, '23514', '⑥ 定義にないイベントは開けない');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '02-001', 'OLD')$$, '23514', '⑥ 使用終了のイベントは開けない');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '02-001', 'SCR', 2)$$, '23514', '⑥ 繰り返しでないイベントは 2 回目を開けない');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '02-001', 'SCR')$$, '23505', '⑥ 同じイベント・回数は 1 つ');
SELECT pg_temp.ev(4, '02-001', 'FU', 3);
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '02-001', 'FU', 4)$$, '23514', '⑥ 繰り返しの上限を超えられない');
SELECT pg_temp.fails($$SELECT pg_temp.fi(4, (SELECT id FROM k WHERE name = 'scr'), 'VS')$$, '23514', '⑥ そのイベントで使わないフォームは作れない');
SELECT pg_temp.fails($$INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
                       VALUES (4, (SELECT id FROM k WHERE name = 'scr'), 'DM',
                               (SELECT id FROM study_versions WHERE study_id = 4 AND kind = 'draft' ORDER BY id DESC LIMIT 1))$$,
                     '23514', '⑥ フォームは最新の UAT 版又は公開版で作る（下書きは不可）');
INSERT INTO k VALUES ('dm', pg_temp.fi(4, (SELECT id FROM k WHERE name = 'scr'), 'DM'));
SELECT pg_temp.fails($$SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'dm'), 'VS')$$, '23514', '⑥ フォームにない項目グループは作れない');
SELECT pg_temp.fails($$SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'dm'), 'DM', 2)$$, '23514', '⑥ 繰り返しでないグループは行 1 だけ');
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'dm'), 'DM');
SELECT pg_temp.fails($$SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'dm'), 'DM', 1, 'AETERM', 'x')$$, '23514',
                     '⑥ グループにない項目の値は入れられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ ⑨ ⑩ 値と監査証跡
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
INSERT INTO k VALUES ('sex', pg_temp.val(4, (SELECT id FROM k WHERE name = 'dm'), 'DM', 1, 'SEX', 'F'));
SELECT pg_temp.ok((SELECT version = 1 AND entered_by = pg_temp.uid('ent.a') AND source = 'entry'
                     FROM item_data WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex')),
                  '⑧ 値の入力者・版は DB が入れる');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 4 AND action = 'item_data.create' AND item_oid = 'SEX'
                     AND form_oid = 'DM' AND event_oid = 'SCR' AND subject_id = pg_temp.subj(4, '02-001')
                     AND new_value ->> 'value' = 'F' AND origin = 'human') = 1,
                  '⑧ 値の追加はトリガが監査証跡に書く（症例・イベント・フォーム・項目つき）');
-- 変更理由は、フォームを一度でも入力完了にした後だけ要る（一時保存の間は要らない。DS-05 決定 13）
UPDATE item_data SET value = 'M' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex');
SELECT pg_temp.ok((SELECT old_value ->> 'value' = 'F' AND new_value ->> 'value' = 'M' AND reason IS NULL
                     FROM audit_events WHERE study_id = 4 AND action = 'item_data.update' AND item_oid = 'SEX'),
                  '⑨ 一時保存の間（フォームを一度も入力完了にしていない）は、変更理由なしで値を変えられる（理由は空で残る）');
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm');
SELECT pg_temp.ok((SELECT first_completed_at = completed_at FROM form_instances WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm')),
                  '⑨ 初めて入力完了にした日時を DB が入れる');
SELECT pg_temp.fails($$UPDATE item_data SET value = 'F' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex')$$, '23514',
                     '⑨ 入力完了にした後は、変更理由がなければ値を変えられない', '%変更理由%');
UPDATE form_instances SET entry_status = 'in_progress' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm');
SELECT pg_temp.ok((SELECT completed_at IS NULL AND first_completed_at IS NOT NULL FROM form_instances
                    WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm')),
                  '⑨ 入力完了を取り消しても、初めて入力完了にした日時は残る');
SELECT pg_temp.fails($$UPDATE item_data SET value = 'F' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex')$$, '23514',
                     '⑨ 入力完了を取り消して入力中に戻しても、変更理由がなければ値を変えられない', '%変更理由%');
SELECT pg_temp.fails($$UPDATE form_instances SET first_completed_at = NULL WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm')$$,
                     '42501', '⑨ 初めて入力完了にした日時はアプリから変えられない');
RESET ROLE;
UPDATE form_instances SET first_completed_at = NULL WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm');
SET ROLE edc_app;
SELECT pg_temp.ok((SELECT first_completed_at IS NOT NULL FROM form_instances WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm')),
                  '⑨ 所有者の権限で書き換えても、初めて入力完了にした日時は変わらない（トリガが前の値を保つ）');
SELECT pg_temp.reason('原資料の転記誤りのため');
UPDATE item_data SET value = 'F' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex');
SELECT pg_temp.ok((SELECT old_value ->> 'value' = 'M' AND new_value ->> 'value' = 'F' AND reason = '原資料の転記誤りのため'
                          AND (new_value ->> 'version')::int = 3
                     FROM audit_events WHERE study_id = 4 AND action = 'item_data.update' AND item_oid = 'SEX' AND reason IS NOT NULL),
                  '⑧ 値の変更は変更前後の値・理由・版を監査証跡に書く');
UPDATE item_data SET value = 'F' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 4 AND action = 'item_data.update' AND item_oid = 'SEX') = 2
                  AND (SELECT version FROM item_data WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex')) = 3,
                  '⑨ 値が同じ更新は何もしない（記録も増えない）');
UPDATE item_data SET value = NULL, state = 'not_done' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'sex');
SELECT pg_temp.ok((SELECT new_value ->> 'state' = 'not_done' FROM audit_events WHERE study_id = 4 AND action = 'item_data.update'
                     AND item_oid = 'SEX' ORDER BY seq DESC LIMIT 1), '⑩ 未実施にできる（記録に残る）');
SELECT pg_temp.reason('');
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'dm'), 'DM', 1, 'BRTHDAT', '1960', 'derived');
SELECT pg_temp.ok((SELECT origin = 'system' FROM audit_events WHERE study_id = 4 AND item_oid = 'BRTHDAT'),
                  '⑧ 自動計算の値は発生源 system で記録する');
SELECT pg_temp.fails($$INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, state)
                       VALUES (4, (SELECT id FROM k WHERE name = 'dm'), 'DM', 1, 'BRTHDAT', 'x', 'not_done')$$, '23514',
                     '⑩ 未実施なら値は空');
SELECT pg_temp.fails($$SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'dm'), 'DM', 1, 'SEX', 'F', 'test_data')$$, '23514',
                     '⑩ 画面からはテストデータの印を付けられない', '%test_data%');
SELECT pg_temp.reason('架空の訂正');
SELECT pg_temp.fails($$UPDATE item_data SET value = '', value_num = NULL WHERE study_id = 4 AND item_oid = 'BRTHDAT'$$, '23514',
                     '⑩ 空文字の値は入れない（未入力は null）');
SELECT pg_temp.fails($$UPDATE item_data SET value = '1961', value_date_lo = '1961-12-31', value_date_hi = '1961-01-01'
                       WHERE study_id = 4 AND item_oid = 'BRTHDAT'$$, '23514', '⑩ 日付の範囲は下限 ≦ 上限で組にする');
SELECT pg_temp.fails($$UPDATE item_data SET value = NULL, value_num = 1 WHERE study_id = 4 AND item_oid = 'BRTHDAT'$$, '23514',
                     '⑩ 値が空なら検索用の列も空');
SELECT pg_temp.fails($$UPDATE item_data SET entered_by = 1 WHERE study_id = 4 AND item_oid = 'BRTHDAT'$$, '42501',
                     '⑩ 入力者・入力日時は変えられない');
SELECT pg_temp.reason('');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 終了した症例で開けるイベント
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4,5}');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '01-001', 'W4')$$, '55000', '⑦ 終了した症例で予定の Visit を開くには確認が要る');
INSERT INTO k VALUES ('w4', pg_temp.ev(4, '01-001', 'W4', 1, true));
SELECT pg_temp.ok((SELECT opened_after_end_confirmed FROM event_instances WHERE id = (SELECT id FROM k WHERE name = 'w4')),
                  '⑦ 確認すれば開け、確認したことが残る');
INSERT INTO k VALUES ('eot', pg_temp.ev(4, '01-001', 'EOT'));
SELECT pg_temp.ev(4, '01-001', 'FU');
SELECT pg_temp.ev(4, '01-001', 'AE');
SELECT pg_temp.ok((SELECT count(*) FROM event_instances WHERE subject_id = pg_temp.subj(4, '01-001') AND NOT opened_after_end_confirmed) = 3,
                  '⑦ allow_after_end のイベント・追跡・ログは確認なしで開ける');
INSERT INTO k VALUES ('w4b', pg_temp.ev(4, '02-001', 'W4', 1, true));
SELECT pg_temp.ok((SELECT NOT opened_after_end_confirmed FROM event_instances WHERE id = (SELECT id FROM k WHERE name = 'w4b')),
                  '⑦ 終了前の症例では確認の印は付かない');
SELECT pg_temp.fails($$SELECT pg_temp.fi(4, (SELECT id FROM k WHERE name = 'w4b'), 'DM')$$, '23514',
                     '⑥ その Visit で使用終了にしたフォームは作れない（DS-03 6.2）', 'form_instances: イベント W4 のフォーム DM は使用終了%');
SELECT pg_temp.fails($$SELECT pg_temp.ev(5, '01-001', 'FU')$$, '55000', '⑦ 同意撤回の症例には追跡のイベントを開けない');
SELECT pg_temp.ok(pg_temp.ev(5, '01-001', 'AE') IS NOT NULL, '⑦ 同意撤回の症例でもログ（有害事象）は開ける');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑪ 繰り返しの行の削除
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
INSERT INTO k VALUES ('ae', pg_temp.fi(4, pg_temp.ev(4, '02-001', 'AE'), 'AE'));
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 1);
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 2);
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 1, 'AETERM', '架空の頭痛');
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 2, 'AETERM', '架空の頭痛');
SELECT pg_temp.fails($$UPDATE item_group_rows SET remove_reason = 'x'
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 2$$,
                     '23514', '⑪ 理由は 2 文字以上');
SELECT pg_temp.fails($$UPDATE item_group_rows SET entry_status = entry_status
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 2$$,
                     '23514', '⑪ 削除の印も理由もない更新は削除にしない（断る）', '%削除か入力完了%');
-- 一度も入力完了にしていない行は、理由なしで削除できる（DS-05 決定 13）
UPDATE item_group_rows SET removed_at = now()
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 2;
SELECT pg_temp.ok((SELECT removed_by = pg_temp.uid('ent.a') AND removed_at IS NOT NULL AND remove_reason IS NULL FROM item_group_rows
                    WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 2)
                  AND (SELECT count(*) FROM item_data WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae')) = 2,
                  '⑪ 一度も入力完了にしていない行は理由なしで削除でき、削除は印を付けるだけで値は残る');
SELECT pg_temp.reason('架空の訂正');
SELECT pg_temp.fails($$UPDATE item_data SET value = '架空の腹痛'
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 2$$,
                     '55000', '⑪ 削除した行の値は変えられない');
SELECT pg_temp.fails($$SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 2, 'AESTDAT', '2026-01-01')$$,
                     '55000', '⑪ 削除した行に値を足せない');
SELECT pg_temp.fails($$UPDATE item_group_rows SET remove_reason = '架空の再削除'
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 2$$,
                     '55000', '⑪ 削除は取り消せない（削除した行は変えられない）');
SELECT pg_temp.reason('');
-- 入力完了にした行（取り消した後も）の削除・値の変更は理由が要る
UPDATE item_group_rows SET entry_status = 'complete'
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 1;
SELECT pg_temp.ok((SELECT first_completed_at IS NOT NULL FROM form_instances WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'ae')),
                  '⑪ 行がすべて入力完了になったとき、フォームにも初めて入力完了にした日時が入る');
SELECT pg_temp.reason('架空の取り消し');
UPDATE item_group_rows SET entry_status = 'in_progress'
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 1;
SELECT pg_temp.reason('');
SELECT pg_temp.ok((SELECT completed_at IS NULL AND first_completed_at IS NOT NULL FROM item_group_rows
                    WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 1),
                  '⑪ 行の入力完了を取り消しても、初めて入力完了にした日時は残る');
SELECT pg_temp.fails($$UPDATE item_group_rows SET removed_at = now()
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 1$$,
                     '23514', '⑪ 入力完了にした（取り消した後も）行の削除には理由が要る', '%理由が要ります%');
SELECT pg_temp.fails($$UPDATE item_data SET value = '架空の腹痛'
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 1$$,
                     '23514', '⑪ 入力完了にした（取り消した後も）行の値の変更には理由が要る', '%変更理由%');
SELECT pg_temp.fails($$UPDATE item_group_rows SET first_completed_at = NULL
                        WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 1$$,
                     '42501', '⑪ 行の初めて入力完了にした日時はアプリから変えられない');
SELECT pg_temp.ok(pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 3) IS NOT NULL, '⑪ 新しい行は次の番号で足す');
-- 行ごとのフォームは行で決める: フォームを入力完了にしたことがあっても、入力完了にしていない行は理由なしで直せる
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 4);
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 4, 'AETERM', '架空の発熱');
UPDATE item_data SET value = '架空の高熱' WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 4
   AND item_oid = 'AETERM';
SELECT pg_temp.ok((SELECT value = '架空の高熱' FROM item_data WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae')
                     AND row_no = 4 AND item_oid = 'AETERM'),
                  '⑪ 行ごとのフォームは、入力完了にしていない行なら理由なしで値を変えられる（フォームでなく行で決める）');
-- 入力必須の項目を未実施にするには、一時保存でも新しく付けるときも理由が要る。入力必須でない項目は要らない
SELECT pg_temp.fails($$UPDATE item_data SET value = NULL, state = 'not_done' WHERE study_id = 4
                         AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 4 AND item_oid = 'AETERM'$$,
                     '23514', '⑪ 入力必須の項目を未実施にするには、一時保存でも理由が要る', '%未実施%');
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 5);
SELECT pg_temp.fails($$INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, state)
                       VALUES (4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 5, 'AETERM', 'not_done')$$,
                     '23514', '⑪ 入力必須の項目を新しく未実施にするにも理由が要る', '%未実施%');
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, state)
VALUES (4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 5, 'AESTDAT', 'not_done');
SELECT pg_temp.ok((SELECT state = 'not_done' FROM item_data WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae')
                     AND row_no = 5 AND item_oid = 'AESTDAT'), '⑪ 入力必須でない項目は理由なしで未実施にできる');
SELECT pg_temp.reason('架空の未測定');
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, state)
VALUES (4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 5, 'AETERM', 'not_done');
SELECT pg_temp.ok((SELECT reason = '架空の未測定' FROM audit_events WHERE study_id = 4 AND action = 'item_data.create' AND item_oid = 'AETERM'
                     AND row_no = 5), '⑪ 理由を付ければ入力必須の項目も未実施にでき、理由が監査証跡に残る');
SELECT pg_temp.reason('');
-- 理由を付ければ入力完了にした行も削除できる
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 6);
UPDATE item_group_rows SET entry_status = 'complete'
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 6;
UPDATE item_group_rows SET remove_reason = '架空の重複入力'
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 6;
SELECT pg_temp.ok((SELECT remove_reason = '架空の重複入力' AND removed_at IS NOT NULL FROM item_group_rows
                    WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 6),
                  '⑪ 理由を付ければ入力完了にした行も削除できる');
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 7);
UPDATE item_group_rows SET entry_status = 'complete'
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 7;
RESET ROLE;
UPDATE item_group_rows SET remove_reason = '架空の重複入力', first_completed_at = NULL
 WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 7;
SET ROLE edc_app;
SELECT pg_temp.ok((SELECT removed_at IS NOT NULL AND first_completed_at IS NOT NULL FROM item_group_rows
                    WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'ae') AND row_no = 7),
                  '⑪ 所有者の権限で削除と一緒に書き換えても、行の初めて入力完了にした日時は変わらない（トリガが前の値を保つ）');
SELECT pg_temp.reason('');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑯ フォームの入力完了と再開
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.b', '{4}');
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm');
SELECT pg_temp.ok((SELECT completed_by = pg_temp.uid('ent.b') AND completed_at IS NOT NULL AND created_by = pg_temp.uid('ent.a')
                     FROM form_instances WHERE id = (SELECT id FROM k WHERE name = 'dm')),
                  '⑯ 入力完了を押した人・日時は DB が入れる');
UPDATE form_instances SET entry_status = 'in_progress' WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm');
SELECT pg_temp.ok((SELECT completed_by IS NULL AND completed_at IS NULL FROM form_instances WHERE id = (SELECT id FROM k WHERE name = 'dm')),
                  '⑯ 入力中に戻すと完了の記録が消える');
SELECT pg_temp.fails($$UPDATE form_instances SET completed_by = 1 WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'dm')$$,
                     '42501', '⑯ 完了した人は直接は入れられない');
SELECT pg_temp.fails($$INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id, entry_status)
                       VALUES (4, (SELECT id FROM k WHERE name = 'eot'), 'DS', edc_study_version_id(4), 'complete')$$,
                     '23514', '⑯ フォームは入力中で作る');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ 施設の状態と入力
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
INSERT INTO k VALUES ('s0201', pg_temp.subj(4, '02-001'));
UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(4, '02');
SELECT pg_temp.fails($$INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (4, pg_temp.ss(4, '02'), 'X')$$, '55000',
                     '⑫ 登録終了の施設には登録できない');
SELECT pg_temp.ok(pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 1, 'AESTDAT', '2026-11') IS NOT NULL,
                  '⑫ 登録終了の施設でも入力はできる');
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() WHERE id = pg_temp.subj(4, '02-001');
UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(4, '02');
SELECT pg_temp.fails($$SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 3, 'AETERM', '架空の発熱')$$, '55000',
                     '⑫ 終了した施設では入力できない');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '02-001', 'EOT')$$, '55000', '⑫ 終了した施設では Visit を開けない');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'completed', ended_on = pg_temp.today() WHERE id = pg_temp.subj(4, '02-001')$$, '55000',
                     '⑫ 終了した施設では症例の状態を変えられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑰ 施設の移動（転院。4.1）: site.manage を持つ人が画面で施設を付け替える（申請・承認は通さない。ほかの権限では移せない）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{4}', 'system');
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES
  (4, 'TR_MGR', '架空 施設の管理', '{site.manage}'),
  (4, 'TR_APR', '架空 知らせの受け取り', '{alert.receive}');
INSERT INTO role_assignments (user_id, study_id, role_id, granted_by)
SELECT pg_temp.uid('ent.a'), 4, id, 1 FROM roles WHERE study_id = 4 AND code = 'TR_MGR'
UNION ALL
SELECT pg_temp.uid('ent.b'), 4, id, 1 FROM roles WHERE study_id = 4 AND code = 'TR_APR';
COMMIT;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}', 'mcp');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '01'), '架空の転院')$$, '42501',
                     '⑰ 移動は画面だけ', 'SUBJECT_TRANSFER%画面%');
SELECT pg_temp.ctx('ent.b', '{4}');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '01'), '架空の転院')$$, '42501',
                     '⑰ site.manage がなければ移せない（alert.receive では移せない）', 'SUBJECT_TRANSFER%site.manage%');
SELECT pg_temp.ctx('ent.a', '{4}');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '02'), '架空の転院')$$, '23514',
                     '⑰ 今の施設には移せない', 'SUBJECT_TRANSFER%同じ%');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '03'), '架空の転院')$$, '55000',
                     '⑰ 準備中の施設には移せない（入力できる状態の施設だけ）', 'SUBJECT_TRANSFER%入力できる状態%');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '01'), '転院')$$, '23514',
                     '⑰ 理由は 5 文字以上', 'SUBJECT_TRANSFER%5〜1000%');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '01'), pg_temp.ss(4, '01'), '架空の転院')$$, '55000',
                     '⑰ 確認の画面で見せた今の施設と違えば移せない', 'SUBJECT_TRANSFER_STALE%');
SELECT pg_temp.fails($$INSERT INTO change_requests (study_id, kind, payload, payload_sha256, change_reason)
                       VALUES (4, 'subject_transfer', '{}', sha256('x'), '架空の転院')$$, '23514',
                     '⑰ 移動の申請という種類はない（申請・承認は通さない）');
SELECT pg_temp.fails($$UPDATE subjects SET study_site_id = pg_temp.ss(4, '01') WHERE id = pg_temp.subj(4, '02-001')$$, '42501',
                     '⑰ 症例の施設を直接は変えられない');
SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '01'), '架空の転院（施設 02 の終了）');
SELECT pg_temp.ok((SELECT study_site_id = pg_temp.ss(4, '01') AND registered_study_site_id = pg_temp.ss(4, '02') AND subject_no = '02-001'
                     FROM subjects WHERE id = pg_temp.subj(4, '02-001'))
                  AND (SELECT old_value ->> 'site_code' = '02' AND new_value ->> 'site_code' = '01' AND reason = '架空の転院（施設 02 の終了）'
                              AND actor_id = pg_temp.uid('ent.a')
                         FROM audit_events WHERE study_id = 4 AND action = 'subject.transfer')
                  AND (SELECT count(*) FROM change_requests WHERE study_id = 4) = 0,
                  '⑰ site.manage を持つ人が 1 人で、終了した施設の症例を登録中の施設へ移せる。症例番号と登録した施設は変えず、監査証跡に移動前後の施設と理由');
SELECT pg_temp.ok(pg_temp.val(4, (SELECT id FROM k WHERE name = 'ae'), 'AE', 3, 'AETERM', '架空の発熱') IS NOT NULL,
                  '⑰ 移動の後は移動先の施設の状態で入力できる（終了した施設からの移動）');
SELECT pg_temp.fails($$SELECT subject_transfer(4, pg_temp.subj(4, '02-001'), pg_temp.ss(4, '02'), pg_temp.ss(4, '01'), '架空の転院')$$, '55000',
                     '⑰ 移した後に、前の確認の画面の内容で重ねて移せない', 'SUBJECT_TRANSFER_STALE%');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$UPDATE subjects SET registered_study_site_id = pg_temp.ss(4, '02') WHERE id = pg_temp.subj(4, '01-001')$$, '42501',
                     '⑰ 登録した施設は変えられない', 'subjects: 登録した施設%');

-- ---------------------------------------------------------------------
-- ⑲ Visit を閉じて戻す（7.1）: フォームのない Visit の行を消して開く前に戻す。画面・人・症例の施設の data.entry。
--    最後の回だけ・log の Visit は閉じない・監査証跡に開いたときの記録。アプリは行を直接は消せない
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{4}', 'system');
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (4, 'CL_CRC', '架空 施設 01 の入力', '{data.entry}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('ent.a'), 4, (SELECT site_id FROM study_sites WHERE study_id = 4 AND site_code = '01'), id, 1
  FROM roles WHERE study_id = 4 AND code = 'CL_CRC'
UNION ALL
SELECT pg_temp.uid('ent.b'), 4, (SELECT site_id FROM study_sites WHERE study_id = 4 AND site_code = '02'), id, 1
  FROM roles WHERE study_id = 4 AND code = 'CL_CRC';
COMMIT;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
INSERT INTO k VALUES ('c_scr', pg_temp.ev(4, '01-999', 'SCR')), ('c_w4', pg_temp.ev(4, '01-999', 'W4')),
                     ('c_fu1', pg_temp.ev(4, '01-999', 'FU', 1)), ('c_fu2', pg_temp.ev(4, '01-999', 'FU', 2)),
                     ('c_ae', pg_temp.ev(4, '01-999', 'AE'));
SELECT pg_temp.fi(4, (SELECT id FROM k WHERE name = 'c_scr'), 'DM');
SELECT pg_temp.ctx('ent.a', '{4}', 'mcp');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_w4'))$$, '42501',
                     '⑲ Visit を閉じるのは画面だけ', 'EVENT_CLOSE%画面%');
SELECT pg_temp.ctx('ent.b', '{4}');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_w4'))$$, '42501',
                     '⑲ 症例の施設の data.entry がなければ閉じられない（別の施設に限った付与）', 'EVENT_CLOSE%data.entry%');
SELECT pg_temp.ctx('ent.a', '{4}');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_scr'))$$, '55000',
                     '⑲ フォームを作った Visit は閉じられない', 'EVENT_CLOSE%フォーム%');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_fu1'))$$, '55000',
                     '⑲ 繰り返しの Visit は最後の回だけ閉じられる', 'EVENT_CLOSE%最後の回%');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_ae'))$$, '55000',
                     '⑲ log の Visit（登録で自動で開く）は閉じられない', 'EVENT_CLOSE%log%');
SELECT pg_temp.fails($$DELETE FROM event_instances WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'c_w4')$$, '42501',
                     '⑲ アプリは Visit の行を直接は消せない');
SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_w4'));
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM event_instances WHERE study_id = 4 AND id = (SELECT id FROM k WHERE name = 'c_w4'))
                  AND (SELECT count(*) = 1 AND bool_and(e.actor_id = pg_temp.uid('ent.a') AND e.channel = 'web' AND e.origin = 'human'
                                                    AND e.target_type = 'event_instance' AND e.target_ref = 'W4' AND e.event_oid = 'W4'
                                                    AND e.subject_id = pg_temp.subj(4, '01-999') AND e.old_value ->> 'repeat_no' = '1'
                                                    AND (e.old_value ->> 'opened_by')::bigint = pg_temp.uid('ent.a')
                                                    AND e.old_value ? 'opened_at' AND e.new_value IS NULL)
                         FROM audit_events e WHERE e.study_id = 4 AND e.action = 'event_instance.close'
                          AND e.target_id = (SELECT id FROM k WHERE name = 'c_w4')),
                  '⑲ フォームのない Visit を閉じると行が消え、監査証跡 event_instance.close に開いたときの記録（回・開いた人・日時）');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_w4'))$$, '42501',
                     '⑲ 閉じた Visit を重ねて閉じられない（行がない）', 'EVENT_CLOSE%スコープ%');
SELECT pg_temp.ok(pg_temp.ev(4, '01-999', 'W4') IS NOT NULL, '⑲ 閉じた Visit はまた開ける（同じ回）');
SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_fu2'));
SELECT event_instance_close(4, (SELECT id FROM k WHERE name = 'c_fu1'));
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM event_instances WHERE study_id = 4 AND subject_id = pg_temp.subj(4, '01-999') AND event_oid = 'FU')
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 4 AND action = 'event_instance.close') = 3,
                  '⑲ 繰り返しの Visit は最後の回から順に閉じられる');
COMMIT;
-- 施設が入力できる状態でなければ閉じられない（試すだけで戻す）
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
SELECT pg_temp.ev(4, '01-999', 'EOT');
UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(4, '01');
UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(4, '01');
SELECT pg_temp.fails($$SELECT event_instance_close(4, (SELECT id FROM event_instances WHERE study_id = 4 AND subject_id = pg_temp.subj(4, '01-999')
                                                          AND event_oid = 'EOT'))$$,
                     '55000', '⑲ 終了した施設では閉じられない', 'EVENT_CLOSE%施設の状態%');
ROLLBACK;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑬ UAT のテスト症例（MCP）と本番での拒否
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}', 'mcp');
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on)
VALUES (4, pg_temp.ss(4, '01'), 'TEST-01', true, 'enrolled', pg_temp.today() - 10);
SELECT pg_temp.ok((SELECT is_test AND status = 'enrolled' AND enrolled_on = pg_temp.today() - 10 AND eligibility_confirmed_on = enrolled_on
                     FROM subjects WHERE id = pg_temp.subj(4, 'TEST-01')),
                  '⑬ UAT では MCP からテスト症例を指定どおりに作れる（適格性の確認日は登録日で補う）');
SELECT pg_temp.fails($$INSERT INTO subjects (study_id, study_site_id, subject_no, is_test) VALUES (4, pg_temp.ss(4, '01'), 'X-01', true)$$,
                     '23514', '⑬ テスト症例の印と番号（TEST-）は一致させる');
INSERT INTO k VALUES ('tev', pg_temp.ev(4, 'TEST-01', 'SCR'));
INSERT INTO k VALUES ('tdm', pg_temp.fi(4, (SELECT id FROM k WHERE name = 'tev'), 'DM'));
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'tdm'), 'DM');
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'tdm'), 'DM', 1, 'SEX', 'F', 'entry');
SELECT pg_temp.ok((SELECT channel = 'mcp' FROM event_instances WHERE id = (SELECT id FROM k WHERE name = 'tev'))
                  AND (SELECT source = 'test_data' FROM item_data WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'tdm'))
                  AND (SELECT origin = 'ai_assisted' AND new_value ->> 'source' = 'test_data' FROM audit_events
                        WHERE study_id = 4 AND action = 'item_data.create' AND subject_id = pg_temp.subj(4, 'TEST-01')),
                  '⑬ MCP の値は発生源 test_data・AI 支援として記録する');
SELECT pg_temp.fails($$SELECT pg_temp.ev(4, '01-999', 'SCR')$$, '42501', '⑬ MCP から本当の症例には入力できない', '%画面だけ%');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}', 'mcp');
SELECT pg_temp.fails($$INSERT INTO subjects (study_id, study_site_id, subject_no, is_test) VALUES (4, pg_temp.ss(4, '01'), 'TEST-02', true)$$,
                     '42501', '⑬ 本番ではテスト症例を作れない', '%UAT%');
SELECT pg_temp.fails($$SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'tdm'), 'DM', 1, 'BRTHDAT', '1970')$$, '42501',
                     '⑬ 本番では MCP からテスト症例にも入力できない');
SELECT pg_temp.fails('SELECT uat_purge_test_subjects(4)', '42501', '⑬ 本番ではテスト症例を削除できない', '%UAT%');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑭ テスト症例の削除と、削除の禁止
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
SELECT pg_temp.ok(uat_purge_test_subjects(4) = 1, '⑭ UAT ではテスト症例を削除できる');
SELECT pg_temp.ok(pg_temp.subj(4, 'TEST-01') IS NULL
                  AND NOT EXISTS (SELECT 1 FROM form_instances WHERE id = (SELECT id FROM k WHERE name = 'tdm'))
                  AND NOT EXISTS (SELECT 1 FROM item_data WHERE study_id = 4 AND form_instance_id = (SELECT id FROM k WHERE name = 'tdm'))
                  AND (SELECT count(*) FROM subjects WHERE study_id = 4) = 5,
                  '⑭ テスト症例の Visit・フォーム・値も消え、本当の症例は残る');
SELECT pg_temp.ok((SELECT (new_value ->> 'subjects')::int = 1 AND (new_value ->> 'item_data')::int = 1 AND origin = 'human'
                     FROM audit_events WHERE study_id = 4 AND action = 'subject.uat_purge')
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 4 AND new_value ->> 'source' = 'test_data') = 1,
                  '⑭ 削除は監査証跡に残り、テストデータの記録も消えない');
SELECT pg_temp.fails($$DELETE FROM subjects WHERE id = pg_temp.subj(4, '01-999')$$, '42501', '⑭ アプリは症例を削除できない');
SELECT pg_temp.fails($$DELETE FROM item_data WHERE study_id = 4$$, '42501', '⑭ アプリは値を削除できない');
SELECT pg_temp.fails($$UPDATE event_instances SET repeat_no = 2 WHERE study_id = 4$$, '42501', '⑭ Visit の実施は変えられない');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$DELETE FROM item_data WHERE study_id = 4$$, '42501', '⑭ 所有者でなければ（スーパーユーザーでも）値は削除できない');

-- ---------------------------------------------------------------------
-- ⑮ 試験スコープと非盲検の接続
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{5}');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 4) = 0 AND (SELECT count(*) FROM item_data WHERE study_id = 4) = 0
                  AND (SELECT count(*) FROM event_instances WHERE study_id = 4) = 0,
                  '⑮ スコープ外の試験の症例・値は見えない');
SELECT pg_temp.fails($$INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (4, (SELECT id FROM k WHERE name = 's0201'), 'FU')$$,
                     '42501', '⑮ スコープ外の試験には書けない');
SELECT pg_temp.fails($$SELECT edc_next_subject_seq(4, 1)$$, '42501', '⑮ スコープ外の試験の番号は取れない');
COMMIT;
RESET ROLE;

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 4) = 5, '⑮ 非盲検の接続は症例を読める（割付に使う）');
SELECT pg_temp.fails('SELECT count(*) FROM item_data', '42501', '⑮ 非盲検の接続は値を読めない');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'enrolled' WHERE study_id = 4$$, '42501', '⑮ 非盲検の接続は症例を変えられない');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑱ 自動計算のやり直し（DS-11 8.3）: 経路 system が書けるのは、今の版で derivation のある項目の source = derived の値だけ
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{5}');
SELECT pg_temp.uat_spec(5, $j${
  "study": {"oid": "EX-005", "subjects": {"registration": "after_eligibility", "withdrawal_data": "exclude"}},
  "events": [
    {"oid": "SCR", "type": "scheduled", "forms": ["DM"]},
    {"oid": "FU",  "type": "follow_up", "forms": ["DM"]},
    {"oid": "AE",  "type": "log", "forms": ["DM"]}
  ],
  "forms": [{"oid": "DM", "item_groups": [{"oid": "DM", "items": [
    {"oid": "SEX"}, {"oid": "HEIGHT"}, {"oid": "WEIGHT"},
    {"oid": "BMI", "derivation": "round(DM.WEIGHT / ((DM.HEIGHT / 100) * (DM.HEIGHT / 100)), 1)"}]}]}]}$j$::jsonb);
WITH s AS (INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (5, pg_temp.ss(5, '01'), 'X'), (5, pg_temp.ss(5, '01'), 'X')
           RETURNING id)
INSERT INTO k SELECT 'd5' || row_number() OVER (ORDER BY id), id FROM s;
INSERT INTO event_instances (study_id, subject_id, event_oid)
VALUES (5, (SELECT id FROM k WHERE name = 'd51'), 'SCR'), (5, (SELECT id FROM k WHERE name = 'd52'), 'SCR');
INSERT INTO k SELECT 'd5e' || substr(k.name, 3), ei.id FROM k JOIN event_instances ei ON ei.study_id = 5 AND ei.subject_id = k.id
 WHERE k.name IN ('d51', 'd52');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{5}');
INSERT INTO k VALUES ('d5f1', pg_temp.fi(5, (SELECT id FROM k WHERE name = 'd5e1'), 'DM')),
                     ('d5f2', pg_temp.fi(5, (SELECT id FROM k WHERE name = 'd5e2'), 'DM'));
SELECT pg_temp.grow(5, (SELECT id FROM k WHERE name = 'd5f1'), 'DM'), pg_temp.grow(5, (SELECT id FROM k WHERE name = 'd5f2'), 'DM');
SELECT pg_temp.val(5, (SELECT id FROM k WHERE name = 'd5f1'), 'DM', 1, 'HEIGHT', '170'),
       pg_temp.val(5, (SELECT id FROM k WHERE name = 'd5f1'), 'DM', 1, 'WEIGHT', '65'),
       pg_temp.val(5, (SELECT id FROM k WHERE name = 'd5f1'), 'DM', 1, 'BMI', '22.5', 'derived'),
       pg_temp.val(5, (SELECT id FROM k WHERE name = 'd5f2'), 'DM', 1, 'BMI', '30.0', 'entry');
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 5 AND id = (SELECT id FROM k WHERE name = 'd5f1');   -- 変更理由が要るフォーム
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', '{5}', 'system');
SELECT pg_temp.reason('架空: v1.1 の公開に伴う自動計算のやり直し');
UPDATE item_data SET value = '22.4' WHERE study_id = 5 AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f1') AND item_oid = 'BMI';
SELECT pg_temp.ok((SELECT value = '22.4' AND source = 'derived' AND version = 2 AND updated_by = 1
                     FROM item_data WHERE study_id = 5 AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f1') AND item_oid = 'BMI')
                  AND (SELECT origin = 'system' AND channel = 'system' AND reason LIKE '%自動計算のやり直し%' FROM audit_events
                        WHERE study_id = 5 AND action = 'item_data.update' AND item_oid = 'BMI'),
                  '⑱ 経路 system は自動計算の項目の値を、理由を付けて変えられる（発生源 system・経路 system で記録）');
SELECT pg_temp.fails($$UPDATE item_data SET value = '66' WHERE study_id = 5 AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f1')
                         AND item_oid = 'WEIGHT'$$, '42501', '⑱ 経路 system は入力の項目を変えられない', '%自動計算の項目%');
SELECT pg_temp.fails($$UPDATE item_data SET value = '22.4', source = 'entry' WHERE study_id = 5
                         AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f1') AND item_oid = 'BMI'$$, '42501',
                     '⑱ 経路 system は発生源を derived のほかにできない', '%自動計算の項目%');
SELECT pg_temp.fails($$UPDATE item_data SET value = '22.5' WHERE study_id = 5 AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f2')
                         AND item_oid = 'BMI'$$, '42501', '⑱ 人が入れた値（entry）は、自動計算の項目でも書き換えない', '%自動計算の項目%');
SELECT pg_temp.fails($$SELECT pg_temp.val(5, (SELECT id FROM k WHERE name = 'd5f1'), 'DM', 1, 'SEX', 'M', 'derived')$$, '42501',
                     '⑱ 経路 system は derivation のない項目に値を足せない', '%自動計算の項目%');
SELECT pg_temp.fails($$SELECT pg_temp.grow(5, (SELECT id FROM k WHERE name = 'd5f1'), 'DM', 2)$$, '42501',
                     '⑱ 経路 system は行を作れない', '%画面だけ%');
SELECT pg_temp.fails($$INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (5, (SELECT id FROM k WHERE name = 'd51'), 'FU')$$,
                     '42501', '⑱ 経路 system は Visit を開けない', '%画面だけ%');
SELECT pg_temp.reason('');
SELECT pg_temp.fails($$UPDATE item_data SET value = '22.3' WHERE study_id = 5 AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f1')
                         AND item_oid = 'BMI'$$, '23514', '⑱ 経路 system でも、入力完了にしたフォームの保存済みの値を変えるには理由が要る', '%変更理由%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{5}', 'mcp');
SELECT pg_temp.reason('架空: MCP からの自動計算');
SELECT pg_temp.fails($$UPDATE item_data SET value = '22.3', source = 'derived' WHERE study_id = 5
                         AND form_instance_id = (SELECT id FROM k WHERE name = 'd5f1') AND item_oid = 'BMI'$$, '42501',
                     '⑱ MCP からは自動計算の項目でも本当の症例に書けない', '%画面だけ%');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑳ 症例の日付をフォームから（4.2、決定 11）: 治療終了（観察中）・完了・中止と治療終了日・観察終了日・同意撤回日は、
--    spec の study.subjects の treatment_end・observation_end のフォームの入力完了で決まり、取り消し・修正で決め直す。
--    画面からは変えられず、印（edc.subject_sync）を自分で付けても、フォームの値と違う状態にはできない
-- ---------------------------------------------------------------------
CREATE FUNCTION pg_temp.dval(p_study bigint, p_fi bigint, p_group text, p_item text, p_date date) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value, value_date_lo, value_date_hi)
  VALUES (p_study, p_fi, p_group, 1, p_item, p_date::text, p_date, p_date) RETURNING id
$$;
CREATE FUNCTION pg_temp.dset(p_study bigint, p_fi bigint, p_item text, p_date date) RETURNS void
LANGUAGE sql AS $$
  UPDATE item_data SET value = p_date::text, value_date_lo = p_date, value_date_hi = p_date
   WHERE study_id = p_study AND form_instance_id = p_fi AND item_oid = p_item
$$;
-- 状態|治療終了日|観察終了日|同意撤回日（今日からの日数）|撤回データの扱い
CREATE FUNCTION pg_temp.st(p_no text) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT format('%s|%s|%s|%s|%s', status, treatment_ended_on - pg_temp.today(), ended_on - pg_temp.today(),
                consent_withdrawn_on - pg_temp.today(), withdrawal_data_use)
    FROM subjects WHERE study_id = 41 AND subject_no = p_no
$$;
CREATE FUNCTION pg_temp.complete(p_name text, p_status text DEFAULT 'complete') RETURNS void
LANGUAGE sql AS $$
  UPDATE form_instances SET entry_status = p_status WHERE study_id = 41 AND id = (SELECT id FROM k WHERE name = p_name)
$$;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{41}', 'system');
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (41, 'EX-041', '架空試験 41', 'non_gcp', 'open', 10, 'setup');
SELECT edc_create_study_partitions(41);
COMMIT;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{41}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (41, '01', '架空東病院');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (41, 'E_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('ent.pi'), ss.study_id, ss.site_id, r.id, 1
  FROM study_sites ss JOIN roles r ON r.study_id = ss.study_id AND r.code = 'E_PI'
 WHERE ss.study_id = 41;
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 41;
SELECT pg_temp.uat_spec(41, $j${
  "study": {"oid": "EX-041", "subjects": {"withdrawal_data": "exclude", "treatment_end": "EOT.EOTDAT",
            "observation_end": {"date": "EOS.EOSDAT", "reason": "EOS.EOSREAS", "completed": ["COMPLETED"], "withdrawal_date": "EOS.WDDAT"}}},
  "events": [
    {"oid": "SCR", "type": "scheduled", "forms": ["DM"]},
    {"oid": "EOT", "type": "scheduled", "forms": ["EOT"]},
    {"oid": "EOS", "type": "scheduled", "allow_after_end": true, "forms": ["EOS"]}
  ],
  "forms": [
    {"oid": "DM",  "item_groups": [{"oid": "DM",  "items": [{"oid": "SEX"}]}]},
    {"oid": "EOT", "item_groups": [{"oid": "EOT", "items": [{"oid": "EOTDAT"}]}]},
    {"oid": "EOS", "item_groups": [{"oid": "EOS", "items": [{"oid": "EOSDAT"}, {"oid": "EOSREAS"}, {"oid": "WDDAT"}]}]}
  ]}$j$::jsonb);
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (41, pg_temp.ss(41, '01'), 'X'), (41, pg_temp.ss(41, '01'), 'X'),
                                                                 (41, pg_temp.ss(41, '01'), 'X');
COMMIT;
RESET ROLE;
UPDATE subjects SET enrolled_on = (now() AT TIME ZONE 'Asia/Tokyo')::date - 30 WHERE study_id = 41;   -- 日付を試すため登録日を前にずらす
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{41}');
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() - 20 WHERE study_id = 41 AND subject_no IN ('01-001', '01-002');
INSERT INTO k VALUES ('z_eot', pg_temp.fi(41, pg_temp.ev(41, '01-001', 'EOT'), 'EOT'));
SELECT pg_temp.grow(41, (SELECT id FROM k WHERE name = 'z_eot'), 'EOT');
SELECT pg_temp.dval(41, (SELECT id FROM k WHERE name = 'z_eot'), 'EOT', 'EOTDAT', pg_temp.today() - 10);
SELECT pg_temp.ok(pg_temp.st('01-001') = 'enrolled||||', '⑳ 入力中の治療終了のフォームの値では状態は変わらない');
SELECT pg_temp.complete('z_eot');
SELECT pg_temp.ok(pg_temp.st('01-001') = 'treatment_ended|-10|||'
                  AND (SELECT count(*) = 1 AND bool_and(e.actor_id = pg_temp.uid('ent.a') AND e.channel = 'web' AND e.origin = 'system'
                                                    AND e.target_type = 'subject' AND e.target_ref = '01-001'
                                                    AND e.form_oid = 'EOT' AND e.event_oid = 'EOT'
                                                    AND e.old_value = '{"status": "enrolled"}'::jsonb
                                                    AND e.new_value ->> 'status' = 'treatment_ended'
                                                    AND (e.new_value ->> 'treatment_ended_on')::date = pg_temp.today() - 10)
                         FROM audit_events e WHERE e.study_id = 41 AND e.action = 'subject.status_sync'),
                  '⑳ 治療終了のフォームを入力完了にすると治療終了（観察中）と治療終了日になり、監査証跡 subject.status_sync（発生源 system）に残る');
SELECT pg_temp.fails($$UPDATE subjects SET treatment_ended_on = pg_temp.today() - 11 WHERE study_id = 41 AND subject_no = '01-001'$$, '42501',
                     '⑳ 治療終了日は画面からは変えられない', '%治療終了のフォーム%');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'completed', ended_on = pg_temp.today() WHERE study_id = 41 AND subject_no = '01-001'$$,
                     '55000', '⑳ observation_end のある試験では、完了・中止に画面からはできない', 'SUBJECT_STATUS_BY_FORM%EOS%');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() WHERE study_id = 41 AND subject_no = '01-002'$$,
                     '55000', '⑳ フォームのない症例も、中止に画面からはできない', 'SUBJECT_STATUS_BY_FORM%');
SELECT set_config('edc.subject_sync', pg_temp.subj(41, '01-002')::text, true);
SELECT pg_temp.fails($$UPDATE subjects SET status = 'completed', ended_on = pg_temp.today() WHERE study_id = 41 AND subject_no = '01-002'$$,
                     '42501', '⑳ 印を自分で付けても、フォームの値と違う状態・日付にはできない', '%フォームから決めた%');
SELECT set_config('edc.subject_sync', '', true);
SELECT pg_temp.reason('架空: 治療終了日の転記の誤り');
SELECT pg_temp.dset(41, (SELECT id FROM k WHERE name = 'z_eot'), 'EOTDAT', pg_temp.today() - 9);
SELECT pg_temp.ok(pg_temp.st('01-001') = 'treatment_ended|-9|||', '⑳ 入力完了の後に値を直すと治療終了日も変わる');
SELECT pg_temp.fails($$SELECT pg_temp.dset(41, (SELECT id FROM k WHERE name = 'z_eot'), 'EOTDAT', pg_temp.today() - 31)$$, '23514',
                     '⑳ 登録日より前の治療終了日は断り、どの項目かを言う', 'SUBJECT_DATES: 治療終了日（EOT.EOTDAT の%登録日%');
SELECT pg_temp.fails($$SELECT pg_temp.dset(41, (SELECT id FROM k WHERE name = 'z_eot'), 'EOTDAT', pg_temp.today() + 1)$$, '23514',
                     '⑳ 未来の治療終了日は断る', 'SUBJECT_DATES: 治療終了日%未来%');
SELECT pg_temp.complete('z_eot', 'in_progress');
SELECT pg_temp.ok(pg_temp.st('01-001') = 'enrolled||||', '⑳ 入力完了を取り消すと元の状態に戻り、治療終了日は消える');
SELECT pg_temp.complete('z_eot');
INSERT INTO k VALUES ('z_eos', pg_temp.fi(41, pg_temp.ev(41, '01-001', 'EOS'), 'EOS'));
SELECT pg_temp.grow(41, (SELECT id FROM k WHERE name = 'z_eos'), 'EOS');
SELECT pg_temp.dval(41, (SELECT id FROM k WHERE name = 'z_eos'), 'EOS', 'EOSDAT', pg_temp.today() - 5),
       pg_temp.val(41, (SELECT id FROM k WHERE name = 'z_eos'), 'EOS', 1, 'EOSREAS', 'WITHDRAWAL'),
       pg_temp.dval(41, (SELECT id FROM k WHERE name = 'z_eos'), 'EOS', 'WDDAT', pg_temp.today() - 6);
SELECT pg_temp.ok(pg_temp.st('01-001') = 'treatment_ended|-9|||', '⑳ 入力中の観察終了のフォームでは変わらない');
SELECT pg_temp.complete('z_eos');
SELECT pg_temp.ok(pg_temp.st('01-001') = 'discontinued|-9|-5|-6|exclude',
                  '⑳ 終了理由が完了のコードでなければ中止で、観察終了日・同意撤回日が入り、撤回データの扱いを写す');
UPDATE item_data SET value = 'COMPLETED' WHERE study_id = 41 AND form_instance_id = (SELECT id FROM k WHERE name = 'z_eos') AND item_oid = 'EOSREAS';
SELECT pg_temp.ok(pg_temp.st('01-001') = 'completed|-9|-5||', '⑳ 終了理由を完了のコードに直すと完了になり、同意撤回日と撤回データの扱いは消える');
SELECT pg_temp.fails($$SELECT pg_temp.dset(41, (SELECT id FROM k WHERE name = 'z_eos'), 'EOSDAT', pg_temp.today() - 12)$$, '23514',
                     '⑳ 治療終了日より前の観察終了日は断る', 'SUBJECT_DATES: 観察終了日（EOS.EOSDAT の%治療終了日%');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'treatment_ended' WHERE study_id = 41 AND subject_no = '01-001'$$, '55000',
                     '⑳ 完了の訂正も画面からはできない（観察終了のフォームの入力完了を取り消す）', 'SUBJECT_STATUS_BY_FORM%');
SELECT pg_temp.complete('z_eos', 'in_progress');
SELECT pg_temp.ok(pg_temp.st('01-001') = 'treatment_ended|-9|||', '⑳ 観察終了のフォームの入力完了を取り消すと治療終了（観察中）に戻る');
SELECT pg_temp.complete('z_eos');
SELECT pg_temp.ok(pg_temp.st('01-001') = 'completed|-9|-5||'
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 41 AND action = 'subject.status_sync') = 8,
                  '⑳ もう一度入力完了にすると完了に戻り、変わるたびに監査証跡に残る');
-- スクリーニング中に入力完了にしたフォームは、組み入れのときに反映する
INSERT INTO k VALUES ('z_eot3', pg_temp.fi(41, pg_temp.ev(41, '01-003', 'EOT'), 'EOT'));
SELECT pg_temp.grow(41, (SELECT id FROM k WHERE name = 'z_eot3'), 'EOT');
SELECT pg_temp.dval(41, (SELECT id FROM k WHERE name = 'z_eot3'), 'EOT', 'EOTDAT', pg_temp.today() - 3);
SELECT pg_temp.complete('z_eot3');
SELECT pg_temp.ok(pg_temp.st('01-003') = 'screening||||', '⑳ スクリーニング中の症例はフォームでは変わらない');
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() - 4 WHERE study_id = 41 AND subject_no = '01-003';
SELECT pg_temp.ok(pg_temp.st('01-003') = 'treatment_ended|-3|||', '⑳ 組み入れると入力完了の治療終了のフォームを反映する');
COMMIT;
-- observation_end のない版: 完了・中止は画面で、訂正では治療終了（観察中）に戻る
BEGIN;
SELECT pg_temp.ctx('ent.a', '{41}');
SELECT pg_temp.uat_spec(41, (SELECT spec_json #- '{study,subjects,observation_end}' FROM study_versions
                             WHERE id = edc_study_version_id(41)));
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() - 1 WHERE study_id = 41 AND subject_no = '01-003';
SELECT pg_temp.ok(pg_temp.st('01-003') = 'discontinued|-3|-1||', '⑳ observation_end のない試験では中止は画面で、治療終了日は残る');
SELECT pg_temp.fails($$UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today() - 4 WHERE study_id = 41 AND subject_no = '01-001'$$,
                     '55000', '⑳ 完了から中止へは直接は変えられない');
UPDATE subjects SET status = 'treatment_ended' WHERE study_id = 41 AND subject_no = '01-003';
SELECT pg_temp.ok(pg_temp.st('01-003') = 'treatment_ended|-3|||', '⑳ 訂正では治療終了日のある症例は治療終了（観察中）に戻る');
SELECT pg_temp.complete('z_eot3', 'in_progress');
SELECT pg_temp.ok(pg_temp.st('01-003') = 'enrolled||||', '⑳ observation_end のない試験でも、治療終了はフォームで戻る');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ㉑ 行ごとの入力完了（決定 12。2026-12-14・15 のユーザーの決定）: log の Visit のフォームの繰り返しの行は、行ごとに入力中・入力完了を持つ。
--    フォームの入力完了は「削除していない行が 1 つ以上あり、すべて入力完了」から DB が決め、アプリは直接は変えられない。
--    行の取り消しには理由が要り、行の入力完了・取り消しとフォームの状態の変化は監査証跡に残る
-- ---------------------------------------------------------------------
CREATE FUNCTION pg_temp.rst(p_fi text, p_row integer) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT entry_status FROM item_group_rows WHERE form_instance_id = (SELECT id FROM k WHERE name = p_fi) AND row_no = p_row
$$;
CREATE FUNCTION pg_temp.fst(p_fi text) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT entry_status FROM form_instances WHERE id = (SELECT id FROM k WHERE name = p_fi) $$;
CREATE FUNCTION pg_temp.rset(p_fi text, p_row integer, p_status text) RETURNS void
LANGUAGE sql AS $$
  UPDATE item_group_rows SET entry_status = p_status WHERE form_instance_id = (SELECT id FROM k WHERE name = p_fi) AND row_no = p_row
$$;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.a', '{4,5}');
WITH s AS (INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (4, pg_temp.ss(4, '01'), 'X') RETURNING id)
INSERT INTO k SELECT 'r_subj', id FROM s;
WITH e AS (INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (4, (SELECT id FROM k WHERE name = 'r_subj'), 'AE') RETURNING id)
INSERT INTO k SELECT 'r_ev', id FROM e;
INSERT INTO k VALUES ('r_ae', pg_temp.fi(4, (SELECT id FROM k WHERE name = 'r_ev'), 'AE'));
SELECT pg_temp.fails($$INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no, entry_status)
                       VALUES (4, (SELECT id FROM k WHERE name = 'r_ae'), 'AE', 1, 'complete')$$, '23514',
                     '㉑ 行は入力完了で作れない', '%入力中で作ります%');
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'r_ae'), 'AE', 1);
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'r_ae'), 'AE', 1, 'AETERM', '架空の頭痛');
SELECT pg_temp.ok(pg_temp.rst('r_ae', 1) = 'in_progress' AND pg_temp.fst('r_ae') = 'in_progress',
                  '㉑ log の Visit のフォームの繰り返しの行は入力中で作られ、フォームも入力中');
-- 行の入力完了
SELECT pg_temp.rset('r_ae', 1, 'complete');
SELECT pg_temp.ok((SELECT completed_by = pg_temp.uid('ent.a') AND completed_at IS NOT NULL FROM item_group_rows
                    WHERE form_instance_id = (SELECT id FROM k WHERE name = 'r_ae') AND row_no = 1)
                  AND pg_temp.fst('r_ae') = 'complete'
                  AND (SELECT completed_by = pg_temp.uid('ent.a') FROM form_instances WHERE id = (SELECT id FROM k WHERE name = 'r_ae')),
                  '㉑ 行を入力完了にすると完了した人・日時が入り、すべての行が入力完了ならフォームも入力完了');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 4 AND action = 'item_group_row.complete'
                     AND target_id = (SELECT id FROM k WHERE name = 'r_ae') AND row_no = 1 AND form_oid = 'AE') = 1
                  AND (SELECT new_value ->> 'by_rows' = 'true' AND origin = 'system' FROM audit_events
                        WHERE study_id = 4 AND action = 'form_instance.complete' AND target_id = (SELECT id FROM k WHERE name = 'r_ae')),
                  '㉑ 行の入力完了と、行から決まったフォームの入力完了（発生源 system）が監査証跡に残る');
-- 行を足すとフォームは入力中に戻る
SELECT pg_temp.grow(4, (SELECT id FROM k WHERE name = 'r_ae'), 'AE', 2);
SELECT pg_temp.val(4, (SELECT id FROM k WHERE name = 'r_ae'), 'AE', 2, 'AETERM', '架空の発熱');
SELECT pg_temp.ok(pg_temp.rst('r_ae', 1) = 'complete' AND pg_temp.rst('r_ae', 2) = 'in_progress' AND pg_temp.fst('r_ae') = 'in_progress'
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 4 AND action = 'form_instance.reopen'
                         AND target_id = (SELECT id FROM k WHERE name = 'r_ae')) = 1,
                  '㉑ 入力中の行を足すとフォームは入力中に戻り、ほかの行は入力完了のまま');
-- アプリはフォームの状態を直接は変えられない
SELECT pg_temp.fails($$UPDATE form_instances SET entry_status = 'complete' WHERE id = (SELECT id FROM k WHERE name = 'r_ae')$$, '23514',
                     '㉑ 入力中の行があればフォームを入力完了にできない', '%入力完了は行ごと%');
SELECT pg_temp.rset('r_ae', 2, 'complete');
SELECT pg_temp.ok(pg_temp.fst('r_ae') = 'complete', '㉑ 残りの行も入力完了にするとフォームが入力完了');
SELECT pg_temp.fails($$UPDATE form_instances SET entry_status = 'in_progress' WHERE id = (SELECT id FROM k WHERE name = 'r_ae')$$, '23514',
                     '㉑ すべての行が入力完了ならフォームを入力中にできない', '%入力完了は行ごと%');
SELECT pg_temp.fails($$UPDATE item_group_rows SET completed_by = 1 WHERE form_instance_id = (SELECT id FROM k WHERE name = 'r_ae')$$, '42501',
                     '㉑ 完了した人は直接は書けない（列の権限）');
-- 取り消しは理由が要る
SELECT pg_temp.fails($$SELECT pg_temp.rset('r_ae', 2, 'in_progress')$$, '23514', '㉑ 行の入力完了の取り消しには理由が要る', '%理由が要ります%');
SELECT pg_temp.reason('架空: 転帰の日付の確認のため');
SELECT pg_temp.rset('r_ae', 2, 'in_progress');
SELECT pg_temp.reason('');
SELECT pg_temp.ok(pg_temp.rst('r_ae', 2) = 'in_progress' AND pg_temp.fst('r_ae') = 'in_progress'
                  AND (SELECT completed_at IS NULL AND completed_by IS NULL FROM item_group_rows
                        WHERE form_instance_id = (SELECT id FROM k WHERE name = 'r_ae') AND row_no = 2)
                  AND (SELECT reason = '架空: 転帰の日付の確認のため' FROM audit_events WHERE study_id = 4 AND action = 'item_group_row.reopen'
                        ORDER BY seq DESC LIMIT 1),
                  '㉑ 理由を付ければ取り消せ、フォームも入力中に戻り、理由が監査証跡に残る');
-- 削除と入力完了は別々に。入力中の行を削除するとフォームは入力完了になる
SELECT pg_temp.fails($$UPDATE item_group_rows SET entry_status = 'complete', remove_reason = '架空の誤入力'
                        WHERE form_instance_id = (SELECT id FROM k WHERE name = 'r_ae') AND row_no = 2$$, '23514',
                     '㉑ 行の削除と入力完了の変更は同時にできない', '%別々に%');
UPDATE item_group_rows SET remove_reason = '架空の誤入力' WHERE form_instance_id = (SELECT id FROM k WHERE name = 'r_ae') AND row_no = 2;
SELECT pg_temp.ok(pg_temp.fst('r_ae') = 'complete', '㉑ 入力中の行を削除すると、残りがすべて入力完了ならフォームは入力完了');
SELECT pg_temp.fails($$SELECT pg_temp.rset('r_ae', 2, 'complete')$$, '55000', '㉑ 削除した行の入力完了は変えられない', '%削除した行%');
-- log でない Visit・繰り返しでないグループの行は対象外（フォームの単位のまま）
INSERT INTO k VALUES ('r_dm5', pg_temp.fi(5, (SELECT id FROM event_instances WHERE study_id = 5 AND subject_id = pg_temp.subj(5, '01-001')
                                                 AND event_oid = 'AE'), 'DM'));
SELECT pg_temp.grow(5, (SELECT id FROM k WHERE name = 'r_dm5'), 'DM');
SELECT pg_temp.ok(pg_temp.rst('r_dm5', 1) IS NULL
                  AND (SELECT r.entry_status IS NULL FROM item_group_rows r JOIN form_instances fi ON fi.id = r.form_instance_id
                        WHERE fi.study_id = 4 AND fi.form_oid = 'DM' LIMIT 1),
                  '㉑ 繰り返しでないグループ（log の Visit でも）・log でない Visit の行は入力の状態を持たない');
SELECT pg_temp.fails($$SELECT pg_temp.rset('r_dm5', 1, 'complete')$$, '23514', '㉑ 対象外の行は入力完了にできない', '%対象ではありません%');
UPDATE form_instances SET entry_status = 'complete' WHERE id = (SELECT id FROM k WHERE name = 'r_dm5');
SELECT pg_temp.ok(pg_temp.fst('r_dm5') = 'complete', '㉑ 対象外のフォームは今までどおりフォームの単位で入力完了にできる');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ㉒ テスト用の役（DS-01 5.7。2026-12-16 のユーザーの決定）: uat.test を持つ人が UAT で施設単位のロールに切り替えて操作を試す。
--    切り替えている要求（app.test_assignment）ではその役の権限だけ・ほかの人やふだんの判定には効かない・監査証跡に印・
--    テスト用の責任医師も責任医師に数える・セッションには本人のテスト用の役だけ・本番環境では作れない
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{4}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
VALUES ('ent.dm', 'ent.dm@example.invalid', '架空 ent.dm', 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory');
INSERT INTO roles (study_id, code, name_ja, permissions, site_scoped) VALUES
  (4, 'TR_DM', '架空 DM', '{study.read,uat.test,data.view}', false),
  (4, 'TR_CRC', '架空 CRC', '{study.read,data.entry}', true),
  (4, 'TR_PI', '架空 PI', '{study.read,form.sign}', true);
INSERT INTO role_assignments (user_id, study_id, role_id, granted_by)
SELECT pg_temp.uid('ent.dm'), 4, id, 1 FROM roles WHERE study_id = 4 AND code = 'TR_DM';
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ent.dm', '{4}');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by, test)
                       SELECT pg_temp.uid('ent.dm'), 4, pg_temp.ss(4, '01'), id, pg_temp.uid('ent.dm'), true
                         FROM roles WHERE study_id = 4 AND code = 'TR_DM'$$,
                     '23514', '㉒ テスト用の役は施設単位のロールだけ', '%施設単位のロールだけ%');
WITH x AS (
  INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by, test)
  SELECT pg_temp.uid('ent.dm'), 4, pg_temp.ss(4, '01'), id, pg_temp.uid('ent.dm'), true FROM roles WHERE study_id = 4 AND code = 'TR_CRC'
  RETURNING id)
INSERT INTO k SELECT 't_crc', id FROM x;
SELECT pg_temp.ok(NOT edc_has_site_permission(4, pg_temp.ss(4, '01'), 'data.entry')
                  AND edc_has_study_permission(4, 'uat.test')
                  AND NOT EXISTS (SELECT 1 FROM access_effective_permissions WHERE role_code = 'TR_CRC')
                  AND EXISTS (SELECT 1 FROM access_granted_permissions WHERE role_code = 'TR_CRC' AND test),
                  '㉒ 切り替えていなければテスト用の役は効かない（ふだんの権限のまま。付与の行は残る）');
SELECT set_config('app.test_assignment', (SELECT id FROM k WHERE name = 't_crc')::text, true);
SELECT pg_temp.ok(edc_has_site_permission(4, pg_temp.ss(4, '01'), 'data.entry')
                  AND NOT edc_has_site_permission(4, pg_temp.ss(4, '02'), 'data.entry')
                  AND NOT edc_has_study_permission(4, 'uat.test')
                  AND NOT edc_has_site_permission(4, pg_temp.ss(4, '01'), 'data.view'),
                  '㉒ 切り替えると、その役の権限だけ（その施設だけ・自分のほかの付与は効かない）');
SELECT count(*) FROM audit_append(4, '[{"action": "role_assignment.test_probe", "target_type": "role_assignment"}]'::jsonb);
SELECT pg_temp.ok((SELECT a.test_role = '01/TR_CRC' AND a.actor_login = 'ent.dm' AND audit_canonical(a) LIKE '%"test_role": "01/TR_CRC"%'
                     FROM audit_events a WHERE a.study_id = 4 ORDER BY a.seq DESC LIMIT 1),
                  '㉒ 切り替えている間の記録は本人の名前で、監査証跡に印（施設番号/ロールのコード）が付き、ハッシュに含まれる');
SELECT set_config('app.test_assignment', '', true);
SELECT count(*) FROM audit_append(4, '[{"action": "role_assignment.test_probe", "target_type": "role_assignment"}]'::jsonb);
SELECT pg_temp.ok((SELECT a.test_role IS NULL AND audit_canonical(a) NOT LIKE '%test_role%'
                     FROM audit_events a WHERE a.study_id = 4 ORDER BY a.seq DESC LIMIT 1)
                  AND (SELECT ok FROM audit_verify_chain(4)),
                  '㉒ やめた後の記録に印はなく、canonical も前と同じ形（連鎖の検証は通る）');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ent.a', '{4}');
SELECT set_config('app.test_assignment', (SELECT id FROM k WHERE name = 't_crc')::text, true);
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM access_effective_permissions WHERE user_id = pg_temp.uid('ent.a'))
                  AND NOT EXISTS (SELECT 1 FROM access_effective_permissions WHERE role_code = 'TR_CRC'),
                  '㉒ ほかの人のテスト用の役を指しても効かない（指した人のふだんの権限もなくなる）');
SELECT pg_temp.fails($$SELECT * FROM audit_append(4, '[{"action": "role_assignment.test_probe"}]'::jsonb)$$, '42501',
                     '㉒ ほかの人のテスト用の役では記録できない', '%本人の有効なテスト用の役%');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ent.dm', '{4}', 'system');
SELECT set_config('app.test_assignment', (SELECT id FROM k WHERE name = 't_crc')::text, true);
SELECT pg_temp.fails($$SELECT * FROM audit_append(4, '[{"action": "role_assignment.test_probe"}]'::jsonb)$$, '23514',
                     '㉒ 画面のほかの経路の記録にはテスト用の役の印を付けられない', '%ae_test_role_web%');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ent.dm', '{4}');
SELECT pg_temp.ok(NOT study_site_has_pi(4, pg_temp.ss(4, '03')), '㉒ 準備: 施設 03 には責任医師がいない');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by, test)
SELECT pg_temp.uid('ent.dm'), 4, pg_temp.ss(4, '03'), id, pg_temp.uid('ent.dm'), true FROM roles WHERE study_id = 4 AND code = 'TR_PI';
SELECT pg_temp.ok(study_site_has_pi(4, pg_temp.ss(4, '03')) AND NOT edc_has_site_permission(4, pg_temp.ss(4, '03'), 'form.sign'),
                  '㉒ テスト用の責任医師は責任医師に数える（切り替えていなければ本人の署名の権限にはならない）');
SELECT pg_temp.fails($$UPDATE role_assignments SET test = false WHERE id = (SELECT id FROM k WHERE name = 't_crc')$$, '23514',
                     '㉒ テスト用の役かどうかは変えられない', '%変えられません%');
WITH x AS (
  INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by, test)
  SELECT pg_temp.uid('ent.a'), 4, pg_temp.ss(4, '02'), id, pg_temp.uid('ent.a'), true FROM roles WHERE study_id = 4 AND code = 'TR_CRC'
  RETURNING id)
INSERT INTO k SELECT 't_other', id FROM x;
INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
VALUES (pg_temp.uid('ent.dm'), sha256('ent.dm-session'::bytea), now() + interval '1 hour', now());
SELECT pg_temp.fails($$UPDATE user_sessions SET test_assignment_id = (SELECT id FROM role_assignments WHERE user_id = pg_temp.uid('ent.dm') AND NOT test)
                        WHERE user_id = pg_temp.uid('ent.dm') AND ended_at IS NULL$$, '42501',
                     '㉒ セッションに入れられるのは本人のテスト用の役だけ（ふだんの付与は入れられない）', '%テスト用の役ではありません%');
SELECT pg_temp.fails($$UPDATE user_sessions SET test_assignment_id = (SELECT id FROM k WHERE name = 't_other')
                        WHERE user_id = pg_temp.uid('ent.dm') AND ended_at IS NULL$$, '42501',
                     '㉒ ほかの人のテスト用の役はセッションに入れられない', '%テスト用の役ではありません%');
UPDATE user_sessions SET test_assignment_id = (SELECT id FROM k WHERE name = 't_crc') WHERE user_id = pg_temp.uid('ent.dm') AND ended_at IS NULL;
SELECT pg_temp.ok((SELECT test_assignment_id FROM user_sessions WHERE user_id = pg_temp.uid('ent.dm') AND ended_at IS NULL)
                    = (SELECT id FROM k WHERE name = 't_crc'),
                  '㉒ 本人のテスト用の役はセッションに入れられる');
COMMIT;
RESET ROLE;

UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ent.dm', '{4}');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by, test)
                       SELECT pg_temp.uid('ent.dm'), 4, pg_temp.ss(4, '02'), id, pg_temp.uid('ent.dm'), true
                         FROM roles WHERE study_id = 4 AND code = 'TR_PI'$$,
                     '42501', '㉒ 本番環境ではテスト用の役を作れない', '%UAT・開発%');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';

\warn '結果: すべて合格'
