-- =====================================================================
-- 07_edit_checks_test.sql  エディットチェックの DDL のテスト（DS-06 14 章 ①〜⑬）
--
-- 実行: 00〜06 の DDL と 03〜06 のテストを適用したデータベース（run_tests.ps1 の edc_modules）に、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。環境は 06 のテストのあとの UAT。
--       試験 6 をこのテストで作る。評価（EC-DSL）はアプリが行うため、ここでは判定の記録の整合を確かめる。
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
         set_config('app.mcp_plan_id', CASE p_channel WHEN 'mcp' THEN 'pln_' || repeat('7', 26) ELSE '' END, true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true),
         set_config('app.reason', '', true);
$$;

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

CREATE FUNCTION pg_temp.subj(p_study bigint, p_no text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM subjects WHERE study_id = p_study AND subject_no = p_no $$;
CREATE FUNCTION pg_temp.ss(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;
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

-- 名前で ID を覚える表（テストの中だけ）
CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
GRANT SELECT, INSERT ON k TO edc_app, edc_unblinded;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;

-- 参照値の指紋（架空。SHA-256 の 32 バイト）
CREATE FUNCTION pg_temp.dg(p_text text) RETURNS bytea
LANGUAGE sql IMMUTABLE AS $$ SELECT sha256(convert_to(p_text, 'UTF8')) $$;

-- 判定を記録する（ID を返す）
CREATE FUNCTION pg_temp.cr(p_check text, p_form text, p_row integer, p_outcome text, p_dg text,
                           p_kind text DEFAULT 'entry', p_run bigint DEFAULT NULL) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id, run_kind, check_run_id)
  VALUES (6, p_check, pg_temp.k(p_form), p_row, p_outcome, CASE WHEN p_dg IS NULL THEN NULL ELSE pg_temp.dg(p_dg) END,
          edc_study_version_id(6), p_kind, p_run)
  RETURNING id
$$;
CREATE FUNCTION pg_temp.unit(p_check text, p_form text, p_row integer DEFAULT 1) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT id FROM check_results WHERE study_id = 6 AND check_oid = p_check AND form_instance_id = pg_temp.k(p_form) AND row_no = p_row
$$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 6・施設・UAT 版（チェック 3 本）・症例 01-001 とテスト症例 TEST-01
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{6}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['ec.a', 'ec.b', 'ec.pi']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (6, 'EX-006', '架空試験 6', 'non_gcp', 'open', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(6) >= 1 AND to_regclass('check_results_s6') IS NOT NULL,
                  '準備 試験の区画（check_results を含む）を作れる');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (6, '01', '架空北病院');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (6, 'C_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('ec.pi'), ss.study_id, ss.site_id, r.id, 1
  FROM study_sites ss JOIN roles r ON r.study_id = ss.study_id AND r.code = 'C_PI'
 WHERE ss.study_id = 6;
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 6;
INSERT INTO k VALUES ('ver', pg_temp.uat_spec(6, $j${
  "study": {"oid": "EX-006"},
  "events": [
    {"oid": "SCR", "type": "scheduled", "forms": ["DM"]},
    {"oid": "W4",  "type": "scheduled", "forms": ["VS"]},
    {"oid": "AE",  "type": "log", "forms": ["AE"]}
  ],
  "forms": [
    {"oid": "DM", "item_groups": [{"oid": "DM", "items": [{"oid": "BRTHDAT"}, {"oid": "SEX"}]}]},
    {"oid": "VS", "item_groups": [{"oid": "VS", "items": [{"oid": "VSDAT"}, {"oid": "SYSBP"}]}]},
    {"oid": "AE", "item_groups": [{"oid": "AE", "repeating": true, "items": [{"oid": "AETERM"}, {"oid": "AESTDAT"}]}]}
  ],
  "edit_checks": [
    {"oid": "EC.VS.001", "target": "VS.SYSBP", "assert": "VS.SYSBP <= 200", "message": {"ja": "架空の確認文"}},
    {"oid": "EC.AE.001", "target": "AE.AESTDAT", "assert": "AE.AESTDAT >= DM.BRTHDAT", "message": {"ja": "架空の確認文"}},
    {"oid": "EC.DM.001", "target": "DM.SEX", "assert": "is_present(DM.SEX)", "message": {"ja": "架空の確認文"}}
  ]}$j$::jsonb));
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (6, pg_temp.ss(6, '01'), 'X');
INSERT INTO k VALUES ('ev_scr', pg_temp.ev(6, '01-001', 'SCR')), ('ev_w4', pg_temp.ev(6, '01-001', 'W4')),
                     ('ev_ae', pg_temp.ev(6, '01-001', 'AE'));
INSERT INTO k VALUES ('dm', pg_temp.fi(6, pg_temp.k('ev_scr'), 'DM')), ('vs', pg_temp.fi(6, pg_temp.k('ev_w4'), 'VS')),
                     ('ae', pg_temp.fi(6, pg_temp.k('ev_ae'), 'AE'));
SELECT pg_temp.grow(6, pg_temp.k('dm'), 'DM'), pg_temp.grow(6, pg_temp.k('vs'), 'VS'),
       pg_temp.grow(6, pg_temp.k('ae'), 'AE', 1), pg_temp.grow(6, pg_temp.k('ae'), 'AE', 2);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}', 'mcp');
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on)
VALUES (6, pg_temp.ss(6, '01'), 'TEST-01', true, 'enrolled', pg_temp.today() - 5);
INSERT INTO k VALUES ('tdm', pg_temp.fi(6, pg_temp.ev(6, 'TEST-01', 'SCR'), 'DM'));
SELECT pg_temp.grow(6, pg_temp.k('tdm'), 'DM');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 6) = 2, '準備 症例とテスト症例を作れる');
COMMIT;

-- ---------------------------------------------------------------------
-- ① ② ③ ④ 判定の記録と対象の整合
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, subject_id, event_instance_id, evaluated_by,
                           outcome, refs_digest, study_version_id, run_kind)
VALUES (6, 'EC.VS.001', pg_temp.k('vs'), 1, pg_temp.subj(6, 'TEST-01'), pg_temp.k('ev_scr'), 1,
        'fail', pg_temp.dg('a'), pg_temp.k('ver'), 'entry');
SELECT pg_temp.ok((SELECT subject_id = pg_temp.subj(6, '01-001') AND event_instance_id = pg_temp.k('ev_w4')
                          AND evaluated_by = pg_temp.uid('ec.a') AND suppress_digest IS NULL
                     FROM check_results WHERE id = pg_temp.unit('EC.VS.001', 'vs')),
                  '① 症例・Visit・評価した人は DB がフォームの記録と文脈から入れる（指定しても上書き）');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.XX.999', 'vs', 1, 'fail', 'a')$$, '23514', '② その版にないチェックは記録できない', '%その版にありません%');
SELECT pg_temp.fails($$INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id, run_kind)
                       VALUES (6, 'EC.DM.001', pg_temp.k('dm'), 1, 'pass', pg_temp.dg('a'),
                               (SELECT id FROM study_versions WHERE study_id = 6 AND kind = 'draft'), 'entry')$$,
                     '23514', '② 下書きの版では判定しない', '%UAT 版又は公開版%');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.VS.001', 'dm', 1, 'fail', 'a')$$, '23514', '③ 対象のフォームが違う記録はできない', '%対象は VS.SYSBP%');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.AE.001', 'ae', 5, 'fail', 'a')$$, '23514', '③ ない行の判定は記録できない', '%行 5%');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.DM.001', 'dm', 2, 'fail', 'a')$$, '23514', '③ 繰り返しでないグループは行 1 だけ');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.VS.001', 'vs', 1, 'pass', 'b')$$, '23505', '④ 評価単位ごとに 1 件');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.DM.001', 'dm', 1, 'void', 'a')$$, '23514', '⑥ void は指紋なし');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.DM.001', 'dm', 1, 'pass', NULL)$$, '23514', '⑥ void 以外は指紋あり');
SELECT pg_temp.ok(pg_temp.cr('EC.DM.001', 'dm', 1, 'void', NULL) IS NOT NULL, '⑥ 評価の対象でなくなった判定は void で記録できる');
SELECT pg_temp.fails($$INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id,
                                                  run_kind, suppress_digest)
                       VALUES (6, 'EC.AE.001', pg_temp.k('ae'), 1, 'fail', pg_temp.dg('a'), pg_temp.k('ver'), 'entry', pg_temp.dg('a'))$$,
                     '23514', '⑦ 抑止の指紋は判定の記録の後で付ける');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ 判定が変わったときだけ「変わった日時」を更新する（トランザクションを分けて日時を比べる）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.b', '{6}');
UPDATE check_results SET outcome = 'pass', refs_digest = pg_temp.dg('b') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
SELECT pg_temp.ok((SELECT outcome_changed_at = evaluated_at AND evaluated_by = pg_temp.uid('ec.b')
                     FROM check_results WHERE id = pg_temp.unit('EC.VS.001', 'vs')),
                  '⑤ 判定が変われば、評価日時と変わった日時を DB が入れる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
UPDATE check_results SET refs_digest = pg_temp.dg('c') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
SELECT pg_temp.ok((SELECT outcome_changed_at < evaluated_at AND evaluated_by = pg_temp.uid('ec.a')
                     FROM check_results WHERE id = pg_temp.unit('EC.VS.001', 'vs')),
                  '⑤ 判定が同じなら変わった日時はそのまま（評価日時だけ更新）');
SELECT pg_temp.fails($$UPDATE check_results SET evaluated_at = now() - interval '1 day' WHERE study_id = 6$$, '42501',
                     '⑤ 評価日時は直接は入れられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 「データは正しい」でのクローズの指紋（DS-06 決定 2）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.b', '{6}');
SELECT pg_temp.fails($$UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs')$$,
                     '23514', '⑦ pass の判定には抑止の指紋を付けられない', '%fail%');
UPDATE check_results SET outcome = 'fail', refs_digest = pg_temp.dg('d') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
SELECT pg_temp.fails($$UPDATE check_results SET suppress_digest = pg_temp.dg('x') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs')$$,
                     '23514', '⑦ 抑止の指紋は今の指紋と同じでなければならない', '%今の指紋%');
UPDATE check_results SET suppress_digest = pg_temp.dg('d') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
SELECT pg_temp.ok((SELECT suppressed_by = pg_temp.uid('ec.b') AND suppressed_at IS NOT NULL FROM check_results
                    WHERE id = pg_temp.unit('EC.VS.001', 'vs')),
                  '⑦ 今の指紋で抑止でき、付けた人・日時は DB が入れる');
SELECT pg_temp.fails($$UPDATE check_results SET outcome = 'pass', refs_digest = pg_temp.dg('e'), suppress_digest = NULL
                        WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs')$$,
                     '23514', '⑦ 判定と抑止の指紋は同時に変えない', '%別々%');
UPDATE check_results SET refs_digest = pg_temp.dg('f') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
SELECT pg_temp.ok((SELECT suppress_digest = pg_temp.dg('d') AND refs_digest = pg_temp.dg('f') AND suppressed_by = pg_temp.uid('ec.b')
                     FROM check_results WHERE id = pg_temp.unit('EC.VS.001', 'vs')),
                  '⑦ 再評価しても抑止の指紋は残る（指紋が違えば再発行の対象。アプリが判定）');
UPDATE check_results SET suppress_digest = NULL WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
SELECT pg_temp.ok((SELECT suppressed_by IS NULL AND suppressed_at IS NULL FROM check_results WHERE id = pg_temp.unit('EC.VS.001', 'vs')),
                  '⑦ 抑止は外せる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ 削除した行
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
SELECT pg_temp.cr('EC.AE.001', 'ae', 1, 'fail', 'a');
SELECT pg_temp.cr('EC.AE.001', 'ae', 2, 'fail', 'a');
UPDATE item_group_rows SET remove_reason = '架空の重複入力' WHERE study_id = 6 AND form_instance_id = pg_temp.k('ae') AND row_no = 2;
SELECT pg_temp.fails($$UPDATE check_results SET outcome = 'pass', refs_digest = pg_temp.dg('b') WHERE study_id = 6 AND id = pg_temp.unit('EC.AE.001', 'ae', 2)$$,
                     '23514', '⑧ 削除した行の判定は void だけ', '%void%');
UPDATE check_results SET outcome = 'void', refs_digest = NULL WHERE study_id = 6 AND id = pg_temp.unit('EC.AE.001', 'ae', 2);
SELECT pg_temp.ok((SELECT outcome = 'void' FROM check_results WHERE id = pg_temp.unit('EC.AE.001', 'ae', 2)),
                  '⑧ 削除した行の判定を void にできる（未解決のクエリは DS-07 が閉じる）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ 全例バッチの実行記録
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
INSERT INTO check_runs (study_id, kind, scope, study_version_id, requested_by, channel, request_id)
VALUES (6, 'manual', '{"sites": ["01"]}', pg_temp.k('ver'), 1, 'system', 'req_' || repeat('0', 26));
INSERT INTO k SELECT 'run1', max(id) FROM check_runs WHERE study_id = 6;
SELECT pg_temp.ok((SELECT requested_by = pg_temp.uid('ec.a') AND channel = 'web' AND status = 'queued' AND started_at IS NULL
                     FROM check_runs WHERE id = pg_temp.k('run1')),
                  '⑨ 依頼者・経路は DB が文脈から入れる');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'manual', pg_temp.k('ver'))$$, '23505',
                     '⑨ 実行中のバッチは試験に 1 件まで');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'nightly', pg_temp.k('ver'))$$, '42501',
                     '⑨ 毎晩の実行はシステムだけ');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id)
                       VALUES (6, 'uat_trial', (SELECT id FROM study_versions WHERE study_id = 6 AND kind = 'draft'))$$, '23514',
                     '⑨ 最新の UAT 版又は公開版で実行する');
SELECT pg_temp.fails($$UPDATE check_runs SET status = 'done' WHERE id = pg_temp.k('run1')$$, '55000', '⑨ queued から done へは行けない');
SELECT pg_temp.fails($$UPDATE check_results SET run_kind = 'batch', check_run_id = pg_temp.k('run1')
                        WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs')$$, '55000', '⑨ 実行中でないバッチの判定は書けない');
UPDATE check_runs SET status = 'running', subjects_total = 1 WHERE id = pg_temp.k('run1');
SELECT pg_temp.ok((SELECT started_at IS NOT NULL FROM check_runs WHERE id = pg_temp.k('run1')), '⑨ 実行を始めると開始日時が入る');
SELECT pg_temp.fails($$UPDATE check_results SET run_kind = 'batch' WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs')$$, '23514',
                     '⑨ バッチの判定には実行の記録が要る');
UPDATE check_results SET run_kind = 'batch', check_run_id = pg_temp.k('run1') WHERE study_id = 6 AND id = pg_temp.unit('EC.VS.001', 'vs');
UPDATE check_runs SET status = 'done', subjects_done = 1, evaluated = 3, fails = 1, queries_issued = 1, skipped_locked = 2 WHERE id = pg_temp.k('run1');
SELECT pg_temp.ok((SELECT finished_at IS NOT NULL FROM check_runs WHERE id = pg_temp.k('run1'))
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 6 AND action = 'check_run.request' AND target_id = pg_temp.k('run1')) = 1
                  AND (SELECT (new_value ->> 'fails')::int = 1 AND new_value ->> 'status' = 'done' AND (new_value ->> 'skipped_locked')::int = 2
                         FROM audit_events WHERE study_id = 6 AND action = 'check_run.finish' AND target_id = pg_temp.k('run1')),
                  '⑨ 依頼と終了（件数。ロック中のフォームのため外した評価の数を含む。DS-10 6.1）が監査証跡に残る');
SELECT pg_temp.fails($$UPDATE check_runs SET status = 'running' WHERE id = pg_temp.k('run1')$$, '55000', '⑨ 終わった実行は再開できない');
SELECT pg_temp.fails($$UPDATE check_runs SET fails = 9 WHERE id = pg_temp.k('run1')$$, '55000', '⑨ 終わった実行の件数は変えられない');
SELECT pg_temp.fails($$UPDATE check_results SET run_kind = 'batch', check_run_id = pg_temp.k('run1')
                        WHERE study_id = 6 AND id = pg_temp.unit('EC.AE.001', 'ae', 1)$$, '55000', '⑨ 終わったバッチの判定は書けない');
INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'manual', pg_temp.k('ver'));
SELECT pg_temp.fails($$UPDATE check_runs SET status = 'failed' WHERE study_id = 6 AND status = 'queued'$$, '23514', '⑨ 失敗には理由が要る');
UPDATE check_runs SET status = 'failed', error = '架空のジョブの失敗' WHERE study_id = 6 AND status = 'queued';
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', '{6}', 'system');
INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'nightly', edc_study_version_id(6));
SELECT pg_temp.ok((SELECT channel = 'system' FROM check_runs WHERE study_id = 6 AND kind = 'nightly'), '⑨ 毎晩の実行はシステムが依頼できる');
UPDATE check_runs SET status = 'failed', error = '架空の打ち切り' WHERE study_id = 6 AND kind = 'nightly';
COMMIT;

-- ---------------------------------------------------------------------
-- ⑩ UAT の試行（MCP の uat_check_run）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}', 'mcp');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'manual', pg_temp.k('ver'))$$, '42501',
                     '⑩ MCP からは全例バッチを依頼できない');
INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'uat_trial', pg_temp.k('ver'));
INSERT INTO k SELECT 'trial', max(id) FROM check_runs WHERE study_id = 6 AND kind = 'uat_trial';
SELECT pg_temp.fails($$INSERT INTO check_trial_results (study_id, check_run_id, subject_id, check_oid, event_oid, outcome, expected)
                       VALUES (6, pg_temp.k('trial'), pg_temp.subj(6, 'TEST-01'), 'EC.DM.001', 'SCR', 'fail', 'fail')$$, '55000',
                     '⑩ 実行中でない試行には書けない');
UPDATE check_runs SET status = 'running' WHERE id = pg_temp.k('trial');
INSERT INTO check_trial_results (study_id, check_run_id, subject_id, check_oid, event_oid, outcome, expected)
VALUES (6, pg_temp.k('trial'), pg_temp.subj(6, 'TEST-01'), 'EC.DM.001', 'SCR', 'fail', 'pass'),
       (6, pg_temp.k('trial'), pg_temp.subj(6, 'TEST-01'), 'EC.VS.001', 'W4', 'skip', NULL);
SELECT pg_temp.ok((SELECT array_agg(mismatch ORDER BY check_oid) FROM check_trial_results WHERE check_run_id = pg_temp.k('trial'))
                  = ARRAY[true, false],
                  '⑩ 期待との不一致は DB が計算する（期待なしは不一致にしない）');
SELECT pg_temp.fails($$INSERT INTO check_trial_results (study_id, check_run_id, subject_id, check_oid, event_oid, outcome)
                       VALUES (6, pg_temp.k('trial'), pg_temp.subj(6, '01-001'), 'EC.DM.001', 'SCR', 'pass')$$, '23514',
                     '⑩ 試行はテスト症例だけ', '%テスト症例%');
SELECT pg_temp.fails($$INSERT INTO check_trial_results (study_id, check_run_id, subject_id, check_oid, event_oid, outcome)
                       VALUES (6, pg_temp.k('run1'), pg_temp.subj(6, 'TEST-01'), 'EC.DM.001', 'SCR', 'pass')$$, '23514',
                     '⑩ 試行の結果は試行の実行にだけ書ける', '%uat_trial%');
SELECT pg_temp.fails($$UPDATE check_results SET run_kind = 'batch', check_run_id = pg_temp.k('trial')
                        WHERE study_id = 6 AND id = pg_temp.unit('EC.AE.001', 'ae', 1)$$, '23514', '⑩ 試行は判定の記録を書かない', '%試行%');
SELECT pg_temp.fails($$UPDATE check_trial_results SET outcome = 'pass' WHERE check_run_id = pg_temp.k('trial')$$, '42501',
                     '⑩ 試行の結果は変えられない');
SELECT pg_temp.fails($$UPDATE check_runs SET queries_issued = 1 WHERE id = pg_temp.k('trial')$$, '23514',
                     '⑩ 試行はクエリを出さない');
UPDATE check_runs SET status = 'done', evaluated = 2, mismatches = 1 WHERE id = pg_temp.k('trial');
SELECT pg_temp.ok((SELECT mismatches = 1 AND channel = 'mcp' FROM check_runs WHERE id = pg_temp.k('trial')),
                  '⑩ 試行の不一致の件数を残す（release_status の last_check_run）');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'production';
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}', 'mcp');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'uat_trial', pg_temp.k('ver'))$$, '42501',
                     '⑩ 本番では試行できない', '%UAT%');
SELECT pg_temp.fails($$INSERT INTO check_trial_results (study_id, check_run_id, subject_id, check_oid, event_oid, outcome)
                       VALUES (6, pg_temp.k('trial'), pg_temp.subj(6, 'TEST-01'), 'EC.DM.001', 'SCR', 'pass')$$, '42501',
                     '⑩ 本番では試行の結果を書けない');
COMMIT;
RESET ROLE;
UPDATE edc_environment SET env = 'uat';
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑪ テスト症例の削除で判定・試行の結果も消える（DS-05 の削除が edc_subject_dependents を見る）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
SELECT pg_temp.cr('EC.DM.001', 'tdm', 1, 'fail', 'a');
SELECT pg_temp.ok(uat_purge_test_subjects(6) = 1, '⑪ テスト症例を削除できる');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM check_results WHERE study_id = 6 AND form_instance_id = pg_temp.k('tdm'))
                  AND NOT EXISTS (SELECT 1 FROM check_trial_results WHERE study_id = 6)
                  AND (SELECT count(*) FROM check_results WHERE study_id = 6) = 4
                  AND (SELECT count(*) FROM check_runs WHERE study_id = 6) = 4,
                  '⑪ テスト症例の判定・試行の結果は消え、本当の症例の判定と実行の記録は残る');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ 削除・付け替えの禁止
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
SELECT pg_temp.fails($$DELETE FROM check_results WHERE study_id = 6$$, '42501', '⑫ アプリは判定を削除できない');
SELECT pg_temp.fails($$DELETE FROM check_runs WHERE study_id = 6$$, '42501', '⑫ アプリは実行の記録を削除できない');
SELECT pg_temp.fails($$UPDATE check_results SET check_oid = 'EC.DM.001' WHERE study_id = 6$$, '42501', '⑫ チェックは付け替えられない');
SELECT pg_temp.fails($$UPDATE check_results SET form_instance_id = pg_temp.k('dm') WHERE study_id = 6$$, '42501', '⑫ 対象のフォームは付け替えられない');
SELECT pg_temp.fails($$UPDATE check_runs SET kind = 'nightly' WHERE study_id = 6$$, '42501', '⑫ 実行の種類は変えられない');
COMMIT;
RESET ROLE;
SELECT pg_temp.fails($$DELETE FROM check_results WHERE study_id = 6$$, '42501', '⑫ 所有者でなければ（スーパーユーザーでも）判定は削除できない');
SELECT pg_temp.fails($$DELETE FROM check_runs WHERE study_id = 6$$, '42501', '⑫ 実行の記録は誰も削除できない');

-- ---------------------------------------------------------------------
-- ⑬ 試験スコープと非盲検の接続
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('ec.a', '{4}');
SELECT pg_temp.ok((SELECT count(*) FROM check_results WHERE study_id = 6) = 0 AND (SELECT count(*) FROM check_runs WHERE study_id = 6) = 0,
                  '⑬ スコープ外の試験の判定・実行の記録は見えない');
SELECT pg_temp.fails($$INSERT INTO check_runs (study_id, kind, study_version_id) VALUES (6, 'manual', pg_temp.k('ver'))$$, '42501',
                     '⑬ スコープ外の試験でバッチを依頼できない');
SELECT pg_temp.fails($$SELECT pg_temp.cr('EC.VS.001', 'vs', 1, 'fail', 'a')$$, '42501', '⑬ スコープ外の試験の判定は書けない');
COMMIT;
RESET ROLE;

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('ec.a', '{6}');
SELECT pg_temp.fails('SELECT count(*) FROM check_results', '42501', '⑬ 非盲検の接続は判定を読めない');
SELECT pg_temp.fails('SELECT count(*) FROM check_runs', '42501', '⑬ 非盲検の接続は実行の記録を読めない');
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
