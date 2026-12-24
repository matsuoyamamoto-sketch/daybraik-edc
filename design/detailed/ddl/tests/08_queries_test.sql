-- =====================================================================
-- 08_queries_test.sql  クエリの DDL のテスト（DS-07 15 章 ①〜⑬）
--
-- 実行: 00〜07 の DDL と 03〜07 のテストを適用したデータベース（run_tests.ps1 の edc_modules）に、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。環境は 07 のテストのあとの UAT。
--       試験 7 をこのテストで作る。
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

-- 名前で ID を覚える表（テストの中だけ）
CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
GRANT SELECT, INSERT ON k TO edc_app, edc_unblinded;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;

CREATE FUNCTION pg_temp.dg(p_text text) RETURNS bytea
LANGUAGE sql IMMUTABLE AS $$ SELECT sha256(convert_to(p_text, 'UTF8')) $$;

-- クエリ番号・下書き番号（架空の ULID）
CREATE FUNCTION pg_temp.qn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'qry_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.dn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'qdr_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.qid(p_n integer) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM queries WHERE study_id = 7 AND number = pg_temp.qn(p_n) $$;
CREATE FUNCTION pg_temp.q(p_n integer) RETURNS queries
LANGUAGE sql STABLE AS $$ SELECT * FROM queries WHERE study_id = 7 AND number = pg_temp.qn(p_n) $$;
CREATE FUNCTION pg_temp.d(p_n integer) RETURNS query_drafts
LANGUAGE sql STABLE AS $$ SELECT * FROM query_drafts WHERE study_id = 7 AND number = pg_temp.dn(p_n) $$;

-- 判定を記録する（DS-06。ID を返す）
CREATE FUNCTION pg_temp.cr(p_check text, p_form text, p_row integer, p_outcome text, p_dg text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id, run_kind)
  VALUES (7, p_check, pg_temp.k(p_form), p_row, p_outcome, CASE WHEN p_dg IS NULL THEN NULL ELSE pg_temp.dg(p_dg) END,
          edc_study_version_id(7), 'entry')
  RETURNING id
$$;

-- 手動クエリを出す（ID を返す）
CREATE FUNCTION pg_temp.raise(p_n integer, p_origin text, p_form text, p_group text, p_item text, p_row integer DEFAULT 1) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text)
  VALUES (7, pg_temp.qn(p_n), p_origin, pg_temp.k(p_form), p_group, p_row, p_item, '{"ja": "架空の確認です。ご確認ください。"}')
  RETURNING id
$$;

-- システムクエリを出す。対象はわざと違う値を渡す（DB が判定の記録から入れ直す）
CREATE FUNCTION pg_temp.sysq(p_n integer, p_result text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO queries (study_id, number, origin, check_result_id, form_instance_id, group_oid, row_no, item_oid, text)
  VALUES (7, pg_temp.qn(p_n), 'system', pg_temp.k(p_result), pg_temp.k('ae1'), 'AE', 9, 'AETERM',
          '{"ja": "架空のチェックの文面", "en": "Fictional check message"}')
  RETURNING id
$$;

-- やりとりを追記する
CREATE FUNCTION pg_temp.msg(p_n integer, p_kind text, p_body text, p_close text DEFAULT NULL) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES (7, pg_temp.qid(p_n), p_kind, p_close, p_body)
$$;

-- AI の下書きを作る（根拠は 1 点。ID を返す）
CREATE FUNCTION pg_temp.draft(p_n integer, p_form text, p_group text, p_item text,
                              p_ev_form text, p_ev_group text, p_ev_item text, p_v integer,
                              p_row integer DEFAULT 1, p_reason text DEFAULT '架空の判断理由: 生年月日と比べて確認が必要です') RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO query_drafts (study_id, number, form_instance_id, group_oid, row_no, item_oid, text, reason, evidence, evidence_versions)
  VALUES (7, pg_temp.dn(p_n), pg_temp.k(p_form), p_group, p_row, p_item, '{"ja": "架空の下書きの文面です。ご確認ください。"}',
          p_reason, '[{"point": "架空", "value_seen": "架空"}]',
          jsonb_build_array(jsonb_build_object('fi', pg_temp.k(p_ev_form), 'g', p_ev_group, 'r', 1, 'i', p_ev_item, 'v', p_v)))
  RETURNING id
$$;

-- 下書きを承認する（クエリを origin = ai_draft で出す。文面を渡せば修正して承認）
CREATE FUNCTION pg_temp.approve(p_draft integer, p_n integer, p_text jsonb DEFAULT NULL) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO queries (study_id, number, origin, approved_draft_id, form_instance_id, group_oid, row_no, item_oid, text)
  SELECT 7, pg_temp.qn(p_n), 'ai_draft', d.id, d.form_instance_id, d.group_oid, d.row_no, d.item_oid, coalesce(p_text, d.text)
    FROM query_drafts d WHERE d.study_id = 7 AND d.number = pg_temp.dn(p_draft)
  RETURNING id
$$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 7・施設 2 つ・UAT 版（チェック 2 本）・ロールと付与・症例
--   q.dm   DM（試験全体: query.read・raise・draft・approve_draft）
--   q.crc1 施設 01 の CRC（query.answer）  q.crc2 施設 02 の CRC  q.mon 施設 02 のモニター（query.raise）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{7}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['q.dm', 'q.crc1', 'q.crc2', 'q.mon', 'q.pi']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (7, 'EX-007', '架空試験 7', 'non_gcp', 'open', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(7) >= 1 AND to_regclass('queries_s7') IS NOT NULL
                  AND to_regclass('query_messages_s7') IS NOT NULL,
                  '準備 試験の区画（queries・query_messages を含む）を作れる');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (7, '01', '架空クエリ東病院'), (7, '02', '架空クエリ西病院');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (7, 'Q_PI', '架空 責任医師', '{form.sign}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('q.pi'), ss.study_id, ss.site_id, r.id, 1
  FROM study_sites ss JOIN roles r ON r.study_id = ss.study_id AND r.code = 'Q_PI'
 WHERE ss.study_id = 7;
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 7;
INSERT INTO k VALUES ('ver', pg_temp.uat_spec(7, $j${
  "study": {"oid": "EX-007", "subjects": {"withdrawal_data": "exclude"}},
  "events": [
    {"oid": "SCR", "type": "scheduled", "forms": ["DM"]},
    {"oid": "AE",  "type": "log", "forms": ["AE"]}
  ],
  "forms": [
    {"oid": "DM", "item_groups": [{"oid": "DM", "items": [{"oid": "BRTHDAT"}, {"oid": "SEX"}]}]},
    {"oid": "AE", "item_groups": [{"oid": "AE", "repeating": true, "items": [{"oid": "AETERM"}, {"oid": "AESTDAT"}]}]}
  ],
  "edit_checks": [
    {"oid": "EC.DM.001", "target": "DM.SEX", "assert": "is_present(DM.SEX)",
     "message": {"ja": "架空のチェックの文面", "en": "Fictional check message"}},
    {"oid": "EC.AE.001", "target": "AE.AESTDAT", "assert": "AE.AESTDAT >= DM.BRTHDAT", "deviation": true,
     "message": {"ja": "架空のチェックの文面", "en": "Fictional check message"}}
  ]}$j$::jsonb));
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', '{7}', 'system');
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES
  (7, 'Q_DM',  '架空 データマネージャー', '{query.read,query.raise,query.draft,query.approve_draft}'),
  (7, 'Q_CRC', '架空 CRC',               '{data.entry,query.read,query.answer}'),
  (7, 'Q_MON', '架空 モニター',           '{query.read,query.raise}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('q.dm'), 7, NULL, id, 1 FROM roles WHERE study_id = 7 AND code = 'Q_DM'
UNION ALL
SELECT pg_temp.uid('q.crc1'), 7, pg_temp.site('架空クエリ東病院', 7), id, 1 FROM roles WHERE study_id = 7 AND code = 'Q_CRC'
UNION ALL
SELECT pg_temp.uid('q.crc2'), 7, pg_temp.site('架空クエリ西病院', 7), id, 1 FROM roles WHERE study_id = 7 AND code = 'Q_CRC'
UNION ALL
SELECT pg_temp.uid('q.mon'), 7, pg_temp.site('架空クエリ西病院', 7), id, 1 FROM roles WHERE study_id = 7 AND code = 'Q_MON';
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE study_id = 7) = 6, '準備 ロールと付与（施設に限った付与を含む。責任医師 2 件を含む）を作れる');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (7, pg_temp.ss(7, '01'), 'X');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (7, pg_temp.ss(7, '01'), 'X');
INSERT INTO k VALUES ('ev1_scr', pg_temp.ev(7, '01-001', 'SCR')), ('ev1_ae', pg_temp.ev(7, '01-001', 'AE')),
                     ('ev12_scr', pg_temp.ev(7, '01-002', 'SCR'));
INSERT INTO k VALUES ('dm1', pg_temp.fi(7, pg_temp.k('ev1_scr'), 'DM')), ('ae1', pg_temp.fi(7, pg_temp.k('ev1_ae'), 'AE')),
                     ('dm12', pg_temp.fi(7, pg_temp.k('ev12_scr'), 'DM'));
SELECT pg_temp.grow(7, pg_temp.k('dm1'), 'DM'), pg_temp.grow(7, pg_temp.k('ae1'), 'AE', 1), pg_temp.grow(7, pg_temp.k('ae1'), 'AE', 2),
       pg_temp.grow(7, pg_temp.k('dm12'), 'DM');
INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES
  (7, pg_temp.k('dm1'), 'DM', 1, 'BRTHDAT', '1960-01-01'),
  (7, pg_temp.k('ae1'), 'AE', 1, 'AETERM', '架空の頭痛'),
  (7, pg_temp.k('ae1'), 'AE', 1, 'AESTDAT', '2026-11-01');
-- 01-002 は同意撤回（データを使わない設定。DS-05）
UPDATE subjects SET status = 'enrolled', eligibility_confirmed_on = pg_temp.today() WHERE study_id = 7 AND subject_no = '01-002';
UPDATE subjects SET status = 'discontinued', ended_on = pg_temp.today(), consent_withdrawn_on = pg_temp.today()
 WHERE study_id = 7 AND subject_no = '01-002';
COMMIT;

BEGIN;
SELECT pg_temp.ctx('q.crc2', '{7}');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (7, pg_temp.ss(7, '02'), 'X');
INSERT INTO k VALUES ('dm2', pg_temp.fi(7, pg_temp.ev(7, '02-001', 'SCR'), 'DM'));
SELECT pg_temp.grow(7, pg_temp.k('dm2'), 'DM');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 7) = 3
                  AND (SELECT withdrawal_data_use FROM subjects WHERE study_id = 7 AND subject_no = '01-002') = 'exclude',
                  '準備 症例 3 例（うち 1 例は同意撤回でデータを使わない）');
COMMIT;

-- ---------------------------------------------------------------------
-- ① 手動クエリの発行
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.raise(1, 'dm', 'dm1', 'DM', 'SEX');
SELECT pg_temp.ok((SELECT subject_id = pg_temp.subj(7, '01-001') AND event_instance_id = pg_temp.k('ev1_scr')
                          AND raised_by = pg_temp.uid('q.dm') AND channel = 'web' AND status = 'open'
                          AND study_version_id = pg_temp.k('ver') AND answer_count = 0 AND closed_at IS NULL
                     FROM queries WHERE study_id = 7 AND number = pg_temp.qn(1)),
                  '① 症例・Visit・発行者・経路・版・状態は DB が入れる');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 7 AND action = 'query.raise' AND target_ref = pg_temp.qn(1)
                      AND origin = 'human' AND item_oid = 'SEX' AND form_oid = 'DM' AND event_oid = 'SCR'
                      AND new_value ->> 'origin' = 'dm') = 1,
                  '① 発行は監査証跡に残る（対象の項目・発行元を含む）');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'dm', 'dm1', 'DM', 'AETERM')$$, '23514', '① 項目グループにない項目には出せない', '%項目グループ%');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'dm', 'ae1', 'AE', 'AETERM', 5)$$, '23514', '① ない行には出せない', '%行 5%');
SELECT pg_temp.fails($$INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text, check_oid)
                       VALUES (7, pg_temp.qn(2), 'dm', pg_temp.k('dm1'), 'DM', 1, 'SEX', '{"ja": "架空"}', 'EC.XX.999')$$,
                     '23514', '① 関連するチェックは最新の版にあるものだけ', '%最新の版%');
SELECT pg_temp.fails($$INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text)
                       VALUES (7, pg_temp.qn(2), 'dm', pg_temp.k('dm1'), 'DM', 1, 'SEX', '{"fr": "架空"}')$$,
                     '23514', '① 文面は日本語・英語の組だけ', '%q_text%');
SELECT pg_temp.fails($$INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text)
                       VALUES (7, 'Q-1', 'dm', pg_temp.k('dm1'), 'DM', 1, 'SEX', '{"ja": "架空"}')$$,
                     '23514', '① クエリ番号は qry_ と ULID', '%q_number%');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'system', 'dm1', 'DM', 'SEX')$$, '23514', '① 判定の記録のないシステムクエリは出せない', '%判定の記録%');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'ai_draft', 'dm1', 'DM', 'SEX')$$, '23514', '① 下書きのない AI 下書き由来のクエリは出せない', '%下書き%');
UPDATE item_group_rows SET remove_reason = '架空の重複入力' WHERE study_id = 7 AND form_instance_id = pg_temp.k('ae1') AND row_no = 2;
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'dm', 'ae1', 'AE', 'AETERM', 2)$$, '55000', '① 削除した行には出せない', '%削除した行%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'dm', 'dm1', 'DM', 'SEX')$$, '42501', '① MCP からはクエリを出せない（下書きまで）', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'dm', 'dm1', 'DM', 'SEX')$$, '42501', '① query.raise がなければ出せない', '%query.raise%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.raise(2, 'monitor', 'dm1', 'DM', 'SEX')$$, '42501', '① 施設に限ったモニターは他の施設の症例に出せない', '%query.raise%');
SELECT pg_temp.raise(3, 'monitor', 'dm2', 'DM', 'SEX');
SELECT pg_temp.ok((pg_temp.q(3)).origin = 'monitor' AND (pg_temp.q(3)).raised_by = pg_temp.uid('q.mon'),
                  '① モニターは担当施設の症例に出せる（発行元 monitor）');
COMMIT;

-- ---------------------------------------------------------------------
-- ② 回答・再質問・クローズ（DS-07 5 章、決定 1）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT pg_temp.msg(1, 'answer', '架空の回答: 確認して入力します');
SELECT pg_temp.ok((pg_temp.q(1)).status = 'answered' AND (pg_temp.q(1)).answer_count = 1 AND (pg_temp.q(1)).answered_at IS NOT NULL,
                  '② 回答で回答済みになる（回答回数・日時は DB が入れる）');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'answer', '架空の二度目の回答')$$, '55000', '② 回答済みのクエリには回答できない', '%open%');
SELECT pg_temp.fails($$SELECT pg_temp.msg(3, 'answer', '架空の回答')$$, '42501', '② 他の施設のクエリには回答できない', '%query.answer%');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'close', '架空の確認', 'resolved')$$, '42501', '② 施設はクエリを閉じられない', '%query.raise%');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'reply', '架空')$$, '23514', '② ない操作の種類は書けない', '%操作の種類%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(3, 'answer', '架空の回答')$$, '42501', '② query.answer がなければ回答できない', '%query.answer%');
SELECT pg_temp.msg(1, 'requery', '架空の再質問: 原資料をもう一度ご確認ください');
SELECT pg_temp.ok((pg_temp.q(1)).status = 'open' AND (pg_temp.q(1)).reopen_count = 1,
                  '② 再質問で同じクエリが未解決に戻る（決定 1）');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'requery', '架空の再質問')$$, '55000', '② 未解決のクエリには再質問できない', '%answered%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'answer', '架空の回答')$$, '42501', '② MCP からは回答できない', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT pg_temp.msg(1, 'answer', '架空の回答: 原資料を確認し入力しました');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'close', '架空の確認', 'resolved')$$, '42501', '② 施設に限ったモニターは他の施設のクエリを閉じられない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.msg(1, 'close', '架空: 回答を確認しました', 'resolved');
SELECT pg_temp.ok((pg_temp.q(1)).status = 'closed' AND (pg_temp.q(1)).close_kind = 'resolved' AND (pg_temp.q(1)).closed_by = pg_temp.uid('q.dm')
                  AND (pg_temp.q(1)).answer_count = 2 AND (pg_temp.q(1)).reopen_count = 1,
                  '② 発行者側が確認して閉じる（閉じた人・種類は DB が入れる）');
SELECT pg_temp.ok((SELECT array_agg(action ORDER BY seq) FROM audit_events WHERE study_id = 7 AND target_ref = pg_temp.qn(1))
                  = ARRAY['query.raise', 'query.answer', 'query.requery', 'query.answer', 'query.close']
                  AND (SELECT count(*) FROM query_messages WHERE study_id = 7 AND query_id = pg_temp.qid(1)) = 4
                  AND (SELECT bool_and(subject_id = pg_temp.subj(7, '01-001')) FROM query_messages WHERE study_id = 7 AND query_id = pg_temp.qid(1)),
                  '② やりとりの順に監査証跡が残る（やりとりの症例は DB が入れる）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(1, 'answer', '架空の回答')$$, '55000', '② 閉じたクエリには書けない', '%閉じた%');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ 手動クエリは値の修正で自動では閉じない（決定 2）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.crc2', '{7}');
SELECT pg_temp.msg(3, 'answer', '架空の回答: 入力しました');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(3, 'close', '再評価で解消', 'auto')$$, '23514', '③ 手動クエリは自動クローズできない', '%自動では閉じません%');
SELECT pg_temp.fails($$SELECT pg_temp.msg(3, 'close', '架空の確認', 'data_correct')$$, '23514', '③ 「データは正しい」はシステムクエリだけ', '%システムクエリだけ%');
SELECT pg_temp.msg(3, 'close', '架空: 入力を確認しました', 'resolved');
SELECT pg_temp.ok((pg_temp.q(3)).status = 'closed' AND (pg_temp.q(3)).closed_by = pg_temp.uid('q.mon'),
                  '③ モニターは担当施設のクエリを確認して閉じる');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ 取り消し（手動クエリだけ）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.raise(4, 'dm', 'dm1', 'DM', 'SEX');
SELECT pg_temp.msg(4, 'cancel', '架空: 誤って発行したため');
SELECT pg_temp.ok((pg_temp.q(4)).status = 'cancelled' AND (pg_temp.q(4)).close_kind = 'cancelled' AND (pg_temp.q(4)).closed_at IS NOT NULL,
                  '④ 誤発行の手動クエリは取り消せる');
SELECT pg_temp.fails($$SELECT pg_temp.msg(4, 'cancel', '架空: もう一度')$$, '55000', '④ 取り消したクエリには書けない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ システムクエリ（DS-07 6 章）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
INSERT INTO k VALUES ('r_dm1', pg_temp.cr('EC.DM.001', 'dm1', 1, 'fail', 'a'));
SELECT pg_temp.fails($$SELECT pg_temp.sysq(5, 'r_dm1')$$, '55000', '⑤ 入力中のフォームにはシステムクエリを出さない', '%入力完了%');
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 7 AND id = pg_temp.k('dm1');
SELECT pg_temp.sysq(5, 'r_dm1');
SELECT pg_temp.ok((SELECT form_instance_id = pg_temp.k('dm1') AND group_oid = 'DM' AND row_no = 1 AND item_oid = 'SEX'
                          AND check_oid = 'EC.DM.001' AND study_version_id = pg_temp.k('ver') AND raised_by = pg_temp.uid('q.crc1')
                     FROM queries WHERE study_id = 7 AND number = pg_temp.qn(5)),
                  '⑤ 対象・チェック・版は DB が判定の記録から入れる（指定しても上書き）');
SELECT pg_temp.ok((SELECT origin FROM audit_events WHERE study_id = 7 AND action = 'query.raise' AND target_ref = pg_temp.qn(5)) = 'system',
                  '⑤ システムクエリの発行は発生源 system で監査証跡に残る');
SELECT pg_temp.fails($$SELECT pg_temp.sysq(6, 'r_dm1')$$, '23505', '⑤ 未解決のシステムクエリは評価単位ごとに 1 件');
INSERT INTO k VALUES ('r_ae1', pg_temp.cr('EC.AE.001', 'ae1', 1, 'pass', 'p'));
-- 行ごとに入力完了にするフォーム（log の Visit の有害事象。DS-05 決定 12）では、対象の行が入力完了のときだけ出す
UPDATE check_results SET outcome = 'fail', refs_digest = pg_temp.dg('b') WHERE study_id = 7 AND id = pg_temp.k('r_ae1');
SELECT pg_temp.fails($$SELECT pg_temp.sysq(6, 'r_ae1')$$, '55000', '⑤ 行ごとに入力完了にするフォームでは、入力中の行にはシステムクエリを出さない',
                     '%入力完了の行%');
UPDATE check_results SET outcome = 'pass', refs_digest = pg_temp.dg('p') WHERE study_id = 7 AND id = pg_temp.k('r_ae1');
-- ほかの行（行 3）が入力中でフォームが入力中でも、対象の行が入力完了なら入力完了として扱う（edc_query_target は行の状態を優先する）
SELECT pg_temp.grow(7, pg_temp.k('ae1'), 'AE', 3);
UPDATE item_group_rows SET entry_status = 'complete' WHERE study_id = 7 AND form_instance_id = pg_temp.k('ae1') AND row_no = 1;
SELECT pg_temp.ok((SELECT entry_status FROM form_instances WHERE study_id = 7 AND id = pg_temp.k('ae1')) = 'in_progress'
                  AND (SELECT entry_status FROM edc_query_target(7, pg_temp.k('ver'), pg_temp.k('ae1'), 'AE', 1, 'AETERM')) = 'complete'
                  AND (SELECT entry_status FROM edc_query_target(7, pg_temp.k('ver'), pg_temp.k('ae1'), 'AE', 3, 'AETERM')) = 'in_progress',
                  '⑤ フォームが入力中でも、入力完了の行はシステムクエリの対象（対象の行の状態で決める）');
UPDATE item_group_rows SET remove_reason = '架空の空の行' WHERE study_id = 7 AND form_instance_id = pg_temp.k('ae1') AND row_no = 3;
SELECT pg_temp.ok((SELECT entry_status FROM form_instances WHERE study_id = 7 AND id = pg_temp.k('ae1')) = 'complete',
                  '⑤ 削除していない行がすべて入力完了ならフォームも入力完了（削除した行は数えない）');
SELECT pg_temp.fails($$SELECT pg_temp.sysq(6, 'r_ae1')$$, '23514', '⑤ pass の判定にはシステムクエリを出さない', '%fail%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 自動クローズ（pass・void のときだけ）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(5, 'close', '再評価で解消', 'auto')$$, '55000', '⑥ fail のままでは自動クローズできない', '%fail%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(5, 'close', '架空の確認', 'resolved')$$, '23514', '⑥ fail のシステムクエリは「データは正しい」で閉じる', '%データは正しい%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
UPDATE check_results SET outcome = 'pass', refs_digest = pg_temp.dg('b') WHERE study_id = 7 AND id = pg_temp.k('r_dm1');
SELECT pg_temp.msg(5, 'close', '再評価で解消', 'auto');
SELECT pg_temp.ok((pg_temp.q(5)).status = 'closed' AND (pg_temp.q(5)).close_kind = 'auto',
                  '⑥ 判定が pass になれば自動で閉じる（query.raise は要らない）');
SELECT pg_temp.ok((SELECT origin FROM audit_events WHERE study_id = 7 AND action = 'query.close' AND target_ref = pg_temp.qn(5)) = 'system',
                  '⑥ 自動クローズは発生源 system で監査証跡に残る');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 「データは正しい」（DS-06 決定 2、DS-07 決定 9）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
UPDATE check_results SET outcome = 'fail', refs_digest = pg_temp.dg('c') WHERE study_id = 7 AND id = pg_temp.k('r_ae1');
SELECT pg_temp.sysq(7, 'r_ae1');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.msg(7, 'cancel', '架空の取り消し')$$, '23514', '⑦ システムクエリは取り消せない', '%取り消せません%');
SELECT pg_temp.fails($$SELECT pg_temp.msg(7, 'close', '架空: 原資料で確認済み', 'data_correct')$$, '55000',
                     '⑦ 判定の記録に今の指紋の抑止がなければ「データは正しい」で閉じられない', '%抑止%');
UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = 7 AND id = pg_temp.k('r_ae1');
SELECT pg_temp.msg(7, 'close', '架空: 原資料で確認済み', 'data_correct');
SELECT pg_temp.ok((pg_temp.q(7)).status = 'closed' AND (pg_temp.q(7)).close_kind = 'data_correct',
                  '⑦ 抑止を付けてから「データは正しい」で閉じる');
SELECT pg_temp.ok((SELECT count(*) FROM deviations WHERE study_id = 7 AND query_id = pg_temp.qid(7) AND check_oid = 'EC.AE.001'
                      AND refs_digest = pg_temp.dg('c') AND recorded_by = pg_temp.uid('q.dm')) = 1,
                  '⑦ deviation: true のチェックなら逸脱を DB が記録する');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.sysq(8, 'r_ae1')$$, '23514', '⑦ 参照値が同じ（指紋が同じ）なら再発行しない', '%再発行しません%');
UPDATE check_results SET refs_digest = pg_temp.dg('d') WHERE study_id = 7 AND id = pg_temp.k('r_ae1');
SELECT pg_temp.sysq(8, 'r_ae1');
SELECT pg_temp.ok((pg_temp.q(8)).status = 'open', '⑦ 参照値が変われば（指紋が違えば）新しいクエリとして再発行する');
UPDATE check_results SET outcome = 'fail', refs_digest = pg_temp.dg('e') WHERE study_id = 7 AND id = pg_temp.k('r_dm1');
SELECT pg_temp.sysq(9, 'r_dm1');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = 7 AND id = pg_temp.k('r_dm1');
SELECT pg_temp.msg(9, 'close', '架空: 原資料で確認済み', 'data_correct');
SELECT pg_temp.ok((SELECT count(*) FROM deviations WHERE study_id = 7) = 1,
                  '⑦ deviation のないチェックを「データは正しい」で閉じても逸脱にはしない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ AI の下書きの作成（MCP の query_draft_apply）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}', 'mcp');
SELECT pg_temp.draft(1, 'dm1', 'DM', 'SEX', 'dm1', 'DM', 'BRTHDAT', 1);
SELECT pg_temp.ok((SELECT status = 'pending' AND subject_id = pg_temp.subj(7, '01-001') AND event_instance_id = pg_temp.k('ev1_scr')
                          AND mcp_plan_id = 'pln_' || repeat('7', 26) AND created_by = pg_temp.uid('q.dm') AND decided_at IS NULL
                     FROM query_drafts WHERE study_id = 7 AND number = pg_temp.dn(1)),
                  '⑧ 下書きの症例・Visit・plan・作成者は DB が入れる');
SELECT pg_temp.ok((SELECT origin FROM audit_events WHERE study_id = 7 AND action = 'query_draft.create' AND target_ref = pg_temp.dn(1))
                  = 'ai_assisted',
                  '⑧ 下書きの作成は AI 支援として監査証跡に残る');
SELECT pg_temp.draft(2, 'dm2', 'DM', 'SEX', 'dm2', 'DM', 'BRTHDAT', 0);
SELECT pg_temp.draft(3, 'dm1', 'DM', 'SEX', 'dm1', 'DM', 'BRTHDAT', 1);
SELECT pg_temp.draft(4, 'dm1', 'DM', 'SEX', 'dm1', 'DM', 'BRTHDAT', 1);
SELECT pg_temp.draft(5, 'ae1', 'AE', 'AESTDAT', 'ae1', 'AE', 'AESTDAT', 1);
SELECT pg_temp.ok((SELECT count(*) FROM query_drafts WHERE study_id = 7 AND status = 'pending') = 5,
                  '⑧ 値のない項目を根拠にするときは版 0 で記録できる');
SELECT pg_temp.fails($$SELECT pg_temp.draft(9, 'dm1', 'DM', 'SEX', 'dm1', 'DM', 'BRTHDAT', 2)$$, '23514',
                     '⑧ 根拠の版が今の版と違えば作れない', '%版%');
SELECT pg_temp.fails($$INSERT INTO query_drafts (study_id, number, form_instance_id, group_oid, row_no, item_oid, text, reason, evidence, evidence_versions)
                       VALUES (7, pg_temp.dn(9), pg_temp.k('dm1'), 'DM', 1, 'SEX', '{"ja": "架空"}', '架空の判断理由です。十分な長さ',
                               '[{"point": "架空"}]', '[{"fi": "x"}]')$$, '23514', '⑧ 根拠の版の形が違えば作れない');
SELECT pg_temp.fails($$INSERT INTO query_drafts (study_id, number, form_instance_id, group_oid, row_no, item_oid, text, reason, evidence, evidence_versions)
                       VALUES (7, pg_temp.dn(9), pg_temp.k('dm1'), 'DM', 1, 'SEX', '{"ja": "架空"}', '架空の判断理由です。十分な長さ',
                               '[{"point": "架空"}, {"point": "架空 2"}]',
                               jsonb_build_array(jsonb_build_object('fi', pg_temp.k('dm1'), 'g', 'DM', 'r', 1, 'i', 'BRTHDAT', 'v', 1)))$$,
                     '23514', '⑧ 根拠と根拠の版の数が合わなければ作れない', '%qd_evidence%');
SELECT pg_temp.fails($$SELECT pg_temp.draft(9, 'dm1', 'DM', 'SEX', 'dm1', 'DM', 'BRTHDAT', 1, 1, '短い理由')$$, '23514',
                     '⑧ 判断理由は 10 文字以上（URS-QRY-004）', '%qd_reason%');
SELECT pg_temp.fails($$SELECT pg_temp.draft(9, 'dm12', 'DM', 'SEX', 'dm12', 'DM', 'BRTHDAT', 0)$$, '42501',
                     '⑧ 同意撤回でデータを使わない症例には作れない', '%同意撤回%');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'approved' WHERE study_id = 7 AND number = pg_temp.dn(1)$$, '42501',
                     '⑧ MCP は下書きを承認できない', '%クエリの発行%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.draft(9, 'dm1', 'DM', 'SEX', 'dm1', 'DM', 'BRTHDAT', 1)$$, '42501',
                     '⑧ 下書きは MCP からだけ作れる', '%MCP%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.draft(9, 'dm2', 'DM', 'SEX', 'dm2', 'DM', 'BRTHDAT', 0)$$, '42501',
                     '⑧ query.draft がなければ作れない', '%query.draft%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ 承認・修正して承認・却下・期限切れ（決定 3、8）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'approved' WHERE study_id = 7 AND number = pg_temp.dn(1)$$, '42501',
                     '⑨ 下書きを直接「承認」にはできない（承認はクエリの発行で）', '%クエリの発行%');
SELECT pg_temp.approve(1, 11);
SELECT pg_temp.ok((pg_temp.d(1)).status = 'approved' AND (pg_temp.d(1)).decided_by = pg_temp.uid('q.dm')
                  AND (pg_temp.q(11)).origin = 'ai_draft' AND (pg_temp.q(11)).raised_by = pg_temp.uid('q.dm')
                  AND (pg_temp.q(11)).approved_draft_id = (pg_temp.d(1)).id,
                  '⑨ 承認でクエリが出て、下書きは approved（発行者は承認した人、元の下書きを残す）');
SELECT pg_temp.ok((SELECT count(*) FROM audit_events WHERE study_id = 7 AND action = 'query_draft.approved' AND target_ref = pg_temp.dn(1)) = 1
                  AND (SELECT new_value ->> 'draft' FROM audit_events WHERE study_id = 7 AND action = 'query.raise'
                        AND target_ref = pg_temp.qn(11)) = pg_temp.dn(1),
                  '⑨ 承認と発行（元の下書きの番号）が監査証跡に残る');
SELECT pg_temp.fails($$SELECT pg_temp.approve(1, 12)$$, '55000', '⑨ 決定済みの下書きは承認できない', '%決定済み%');
SELECT pg_temp.approve(3, 13, '{"ja": "架空の文面を DM が直しました。ご確認ください。"}');
SELECT pg_temp.ok((pg_temp.d(3)).status = 'edited_approved'
                  AND (SELECT (new_value ->> 'edited')::boolean FROM audit_events WHERE study_id = 7 AND action = 'query.raise'
                        AND target_ref = pg_temp.qn(13)),
                  '⑨ 文面を直して承認すると edited_approved');
SELECT pg_temp.fails($$INSERT INTO queries (study_id, number, origin, approved_draft_id, form_instance_id, group_oid, row_no, item_oid, text)
                       VALUES (7, pg_temp.qn(15), 'ai_draft', (pg_temp.d(4)).id, pg_temp.k('dm1'), 'DM', 1, 'BRTHDAT', '{"ja": "架空"}')$$,
                     '23514', '⑨ 下書きと違う対象には出せない', '%対象%');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'rejected' WHERE study_id = 7 AND number = pg_temp.dn(4)$$, '23514',
                     '⑨ 却下には理由が要る', '%qd_reject%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.approve(4, 15)$$, '42501', '⑨ query.approve_draft がなければ承認できない', '%approve_draft%');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'rejected', reject_reason = '架空の却下' WHERE study_id = 7 AND number = pg_temp.dn(4)$$,
                     '42501', '⑨ query.approve_draft がなければ却下できない', '%approve_draft%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.approve(4, 15)$$, '42501', '⑨ MCP からは承認できない（URS-AI-003）', '%画面%');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'rejected', reject_reason = '架空の却下' WHERE study_id = 7 AND number = pg_temp.dn(4)$$,
                     '42501', '⑨ MCP からは却下できない', '%画面%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
UPDATE query_drafts SET status = 'rejected', reject_reason = '架空: 既に施設に確認済みのため' WHERE study_id = 7 AND number = pg_temp.dn(4);
SELECT pg_temp.ok((pg_temp.d(4)).status = 'rejected' AND (pg_temp.d(4)).decided_by = pg_temp.uid('q.dm')
                  AND (SELECT reason FROM audit_events WHERE study_id = 7 AND action = 'query_draft.rejected' AND target_ref = pg_temp.dn(4))
                      = '架空: 既に施設に確認済みのため',
                  '⑨ 却下と理由が残る（URS-QRY-004）');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'expired', expire_reason = 'evidence_changed' WHERE study_id = 7 AND number = pg_temp.dn(2)$$,
                     '23514', '⑨ 根拠が変わっていない下書きは evidence_changed で期限切れにできない', '%当たりません%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.crc1', '{7}');
SELECT set_config('app.reason', '架空の転記ミスの訂正', true);
UPDATE item_data SET value = '2026-10-01' WHERE study_id = 7 AND form_instance_id = pg_temp.k('ae1') AND row_no = 1 AND item_oid = 'AESTDAT';
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.approve(5, 15)$$, '55000', '⑨ 根拠の値が変わった下書きは承認できない（決定 3）', '%根拠%');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'expired', expire_reason = 'target_not_found' WHERE study_id = 7 AND number = pg_temp.dn(5)$$,
                     '23514', '⑨ 期限切れの理由は本当でなければならない', '%当たりません%');
UPDATE query_drafts SET status = 'expired', expire_reason = 'evidence_changed' WHERE study_id = 7 AND number = pg_temp.dn(5);
SELECT pg_temp.ok((pg_temp.d(5)).status = 'expired', '⑨ 根拠が変わった下書きを期限切れにできる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑩ 施設の終了（DS-04 4.1）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.raise(14, 'monitor', 'dm2', 'DM', 'SEX');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(7, '02');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(7, '02')$$, '55000',
                     '⑩ 未解決のクエリがある施設は終了にできない', '%未解決のクエリ%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.msg(14, 'close', '架空: 確認しました', 'resolved');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(7, '02');
SELECT pg_temp.ok((SELECT status FROM study_sites WHERE id = pg_temp.ss(7, '02')) = 'closed', '⑩ 未解決のクエリがなくなれば終了にできる');
SELECT pg_temp.fails($$SELECT pg_temp.approve(2, 15)$$, '55000', '⑩ 終了した施設の症例の下書きは承認できない', '%施設の状態%');
UPDATE query_drafts SET status = 'expired', expire_reason = 'site_closed' WHERE study_id = 7 AND number = pg_temp.dn(2);
SELECT pg_temp.ok((SELECT array_agg(status ORDER BY number) FROM query_drafts WHERE study_id = 7)
                  = ARRAY['approved', 'expired', 'edited_approved', 'rejected', 'expired'],
                  '⑩ 終了した施設の下書きは site_closed で期限切れにでき、採用率の集計に使える状態がそろう');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('q.mon', '{7}');
SELECT pg_temp.fails($$SELECT pg_temp.raise(15, 'monitor', 'dm2', 'DM', 'SEX')$$, '55000', '⑩ 終了した施設の症例にはクエリを出せない', '%施設の状態%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑪ 変更・削除の禁止
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$UPDATE queries SET text = '{"ja": "架空の書き換え"}' WHERE study_id = 7$$, '42501', '⑪ アプリはクエリを直接変えられない');
SELECT pg_temp.fails($$DELETE FROM queries WHERE study_id = 7$$, '42501', '⑪ アプリはクエリを削除できない');
SELECT pg_temp.fails($$UPDATE query_messages SET body = '架空の書き換え' WHERE study_id = 7$$, '42501', '⑪ やりとりは変えられない');
SELECT pg_temp.fails($$DELETE FROM query_messages WHERE study_id = 7$$, '42501', '⑪ やりとりは削除できない');
SELECT pg_temp.fails($$UPDATE query_drafts SET text = '{"ja": "架空の書き換え"}' WHERE study_id = 7$$, '42501', '⑪ 下書きの文面は変えられない');
SELECT pg_temp.fails($$UPDATE query_drafts SET status = 'rejected', reject_reason = '架空の却下' WHERE study_id = 7 AND number = pg_temp.dn(1)$$,
                     '55000', '⑪ 決定済みの下書きは変えられない', '%決定済み%');
SELECT pg_temp.fails($$INSERT INTO deviations (study_id, query_id, check_result_id, check_oid, subject_id, event_instance_id, refs_digest, recorded_by)
                       VALUES (7, pg_temp.qid(8), pg_temp.k('r_ae1'), 'EC.AE.001', pg_temp.subj(7, '01-001'), pg_temp.k('ev1_ae'),
                               pg_temp.dg('d'), 1)$$, '42501', '⑪ アプリは逸脱を書けない（DB だけが書く）');
COMMIT;
RESET ROLE;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails($$UPDATE queries SET status = 'open' WHERE study_id = 7 AND number = pg_temp.qn(1)$$, '42501',
                     '⑪ スーパーユーザーでもクエリの状態を直接は変えられない', '%やりとり%');
SELECT pg_temp.fails($$DELETE FROM queries WHERE study_id = 7$$, '42501', '⑪ 所有者でなければ（スーパーユーザーでも）クエリは削除できない');
SELECT pg_temp.fails($$UPDATE deviations SET check_oid = 'EC.DM.001' WHERE study_id = 7$$, '42501', '⑪ 逸脱は変えられない');
COMMIT;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑫ テスト症例の削除でクエリ・やりとり・下書きも消える（UAT）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}', 'mcp');
INSERT INTO subjects (study_id, study_site_id, subject_no, is_test, status, enrolled_on)
VALUES (7, pg_temp.ss(7, '01'), 'TEST-01', true, 'enrolled', pg_temp.today() - 5);
INSERT INTO k VALUES ('tdm', pg_temp.fi(7, pg_temp.ev(7, 'TEST-01', 'SCR'), 'DM'));
SELECT pg_temp.grow(7, pg_temp.k('tdm'), 'DM');
UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 7 AND id = pg_temp.k('tdm');
INSERT INTO k VALUES ('r_t', pg_temp.cr('EC.DM.001', 'tdm', 1, 'fail', 't'));
INSERT INTO k VALUES ('q20', pg_temp.sysq(20, 'r_t'));
SELECT pg_temp.draft(6, 'tdm', 'DM', 'SEX', 'tdm', 'DM', 'BRTHDAT', 0);
UPDATE check_results SET outcome = 'pass', refs_digest = pg_temp.dg('u') WHERE study_id = 7 AND id = pg_temp.k('r_t');
SELECT pg_temp.msg(20, 'close', '再評価で解消', 'auto');
SELECT pg_temp.ok((pg_temp.q(20)).channel = 'mcp' AND (pg_temp.q(20)).status = 'closed',
                  '⑫ UAT のテスト症例では MCP のテストデータでもシステムクエリが出て自動で閉じる');
INSERT INTO k SELECT 'nq', count(*) FROM queries WHERE study_id = 7 AND subject_id <> pg_temp.subj(7, 'TEST-01');
INSERT INTO k SELECT 'nd', count(*) FROM query_drafts WHERE study_id = 7 AND subject_id <> pg_temp.subj(7, 'TEST-01');
SELECT pg_temp.ok(uat_purge_test_subjects(7) = 1, '⑫ テスト症例を削除できる');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM query_messages WHERE study_id = 7 AND query_id = pg_temp.k('q20'))
                  AND pg_temp.qid(20) IS NULL AND (pg_temp.d(6)).id IS NULL
                  AND (SELECT count(*) FROM queries WHERE study_id = 7) = pg_temp.k('nq')
                  AND (SELECT count(*) FROM query_drafts WHERE study_id = 7) = pg_temp.k('nd')
                  AND (SELECT count(*) FROM deviations WHERE study_id = 7) = 1,
                  '⑫ テスト症例のクエリ・やりとり・下書きは消え、本当の症例のものは残る');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ 試験スコープと非盲検の接続
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('q.dm', '{4}');
SELECT pg_temp.ok((SELECT count(*) FROM queries WHERE study_id = 7) = 0 AND (SELECT count(*) FROM query_messages WHERE study_id = 7) = 0
                  AND (SELECT count(*) FROM query_drafts WHERE study_id = 7) = 0 AND (SELECT count(*) FROM deviations WHERE study_id = 7) = 0,
                  '⑬ スコープ外の試験のクエリ・やりとり・下書き・逸脱は見えない');
SELECT pg_temp.fails($$SELECT pg_temp.raise(16, 'dm', 'dm1', 'DM', 'SEX')$$, '42501', '⑬ スコープ外の試験にはクエリを出せない', '%スコープ%');
SELECT pg_temp.fails($$INSERT INTO query_messages (study_id, query_id, kind, body) VALUES (7, 1, 'answer', '架空の回答')$$, '42501',
                     '⑬ スコープ外の試験のクエリには書けない', '%スコープ%');
COMMIT;
RESET ROLE;

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('q.dm', '{7}');
SELECT pg_temp.fails('SELECT count(*) FROM queries', '42501', '⑬ 非盲検の接続はクエリを読めない');
SELECT pg_temp.fails('SELECT count(*) FROM query_drafts', '42501', '⑬ 非盲検の接続は下書きを読めない');
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
