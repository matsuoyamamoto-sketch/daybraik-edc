-- =====================================================================
-- 14_archive_test.sql  試験の終了・アーカイブ・DB からの削除・廃棄の DDL のテスト（DS-13 16 章 ①〜⑬）
--
-- 実行: 13_exports_test.sql の後に 13_archive.sql を当ててから（run_tests.ps1）、スーパーユーザーで
--       psql -v ON_ERROR_STOP=1 -v archive_dir=<アーカイブのフォルダ> -v work_dir=<作業フォルダ> [-v python=<Python のコマンド>] -f で
--       実行する（python の既定は python）。環境は UAT。
--       フォルダは / で区切り、空白を含めない（psql のメタコマンドに渡すため）。archive_dir には db・db_unblinded・audit・addendum・
--       crf・casebooks・data・documents・tools のフォルダと、tools/verify_archive.py（独立した検証ツールの写し）を置いておく。
--       試験 24（UAT。2 施設・症例 2 例・割付 2 件）をこのテストで作る。ワーカーの処理は REPEATABLE READ のトランザクションで再現し、
--       DB が返す行を psql の \o でアーカイブのフォルダに書く。検証はアーカイブの中の verify_archive.py を \! で実行し、結果を DB に記録する。
--       DB からの削除は管理タスク（edc_owner）として、切り離しの文を \gexec でトランザクションの外で実行する。
--       保存期間の経過は、所有者が満了日を近づけて再現する（テストだけの操作。満了日を短くさせない検査のトリガをその間だけ止める）。
--       決定 20〜22（保存期間の延長・終了の後の付与の取り消し・利用者の一覧）も確かめる。
-- 合格: 最後に「結果: すべて合格」と出る。データはすべて架空。
-- =====================================================================
\set ON_ERROR_STOP on
-- \! で呼ぶ Python のコマンド（run_tests.ps1 が -v python=... で渡す。Linux は python3、Windows は python が多い）
\if :{?python}
\else
\set python python
\endif
SET client_min_messages = notice;
\pset format unaligned
\pset tuples_only on
\o :work_dir/psql_sink.txt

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

-- 文脈。p_local = false はセッションの設定（管理タスクの切り離しはトランザクションの外で実行するため）
CREATE FUNCTION pg_temp.ctx(p_login text, p_channel text DEFAULT 'web', p_global boolean DEFAULT false, p_local boolean DEFAULT true)
RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, p_local),
         set_config('app.study_ids', '{24}', p_local),
         set_config('app.channel', p_channel, p_local),
         set_config('app.origin', CASE p_channel WHEN 'mcp' THEN 'ai_assisted' WHEN 'system' THEN 'system' ELSE 'human' END, p_local),
         set_config('app.request_id', 'req_7' || lpad(coalesce(pg_temp.uid(p_login), 1)::text, 25, '0'), p_local),
         set_config('app.mcp_plan_id', '', p_local),
         set_config('app.tz', 'Asia/Tokyo', p_local),
         set_config('app.global_read', CASE WHEN p_global THEN 'on' ELSE 'off' END, p_local),
         set_config('app.reason', '', p_local);
$$;

CREATE FUNCTION pg_temp.today() RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (now() AT TIME ZONE 'Asia/Tokyo')::date $$;

CREATE TEMP TABLE k (name text PRIMARY KEY, id bigint);
CREATE TEMP TABLE kt (name text PRIMARY KEY, v text);
-- テストが別に計算した要約値（part: archive・unblinded・addendum）とファイルの一覧
CREATE TEMP TABLE dig (part text, name text, file text, d jsonb, PRIMARY KEY (part, name));
CREATE TEMP TABLE fl (part text, name text, e jsonb, PRIMARY KEY (part, name));
GRANT SELECT, INSERT ON k, kt, dig, fl TO edc_app, edc_unblinded, edc_owner;
CREATE FUNCTION pg_temp.k(p_name text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM k WHERE name = p_name $$;
CREATE FUNCTION pg_temp.kt(p_name text) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT v FROM kt WHERE name = p_name $$;
CREATE FUNCTION pg_temp.ktj(p_name text) RETURNS jsonb
LANGUAGE sql STABLE AS $$ SELECT v::jsonb FROM kt WHERE name = p_name $$;

-- 番号（架空の ULID）
CREATE FUNCTION pg_temp.lcr(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'lcr_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.arcn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'arc_' || lpad(p_n::text, 26, '0') $$;
CREATE FUNCTION pg_temp.qn(p_n integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT 'qry_7' || lpad(p_n::text, 25, '0') $$;
CREATE FUNCTION pg_temp.qid(p_n integer) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM queries WHERE study_id = 24 AND number = pg_temp.qn(p_n) $$;
CREATE FUNCTION pg_temp.req(p_n integer) RETURNS study_lifecycle_requests
LANGUAGE sql STABLE AS $$ SELECT * FROM study_lifecycle_requests WHERE number = pg_temp.lcr(p_n) $$;
CREATE FUNCTION pg_temp.st() RETURNS studies
LANGUAGE sql STABLE AS $$ SELECT * FROM studies WHERE id = 24 $$;
CREATE FUNCTION pg_temp.arc(p_name text DEFAULT 'arc') RETURNS study_archives
LANGUAGE sql STABLE AS $$ SELECT * FROM study_archives WHERE id = pg_temp.k(p_name) $$;
CREATE FUNCTION pg_temp.audits(p_action text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT count(*) FROM audit_events WHERE study_id = 24 AND action = p_action $$;

-- セッションと署名の再認証
CREATE FUNCTION pg_temp.newsess(p_login text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
  VALUES (pg_temp.uid(p_login), sha256(convert_to(p_login || clock_timestamp()::text, 'UTF8')), now() + interval '12 hours', now())
  RETURNING id
$$;
CREATE FUNCTION pg_temp.sess(p_login text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM user_sessions WHERE user_id = pg_temp.uid(p_login) AND ended_at IS NULL $$;
-- そのセッションで最初の署名は ID とパスワード、2 回目からはパスワード（§11.200(a)(1)）
CREATE FUNCTION pg_temp.reauth(p_login text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO signature_reauths (session_id, kind)
  VALUES (pg_temp.sess(p_login),
          CASE WHEN EXISTS (SELECT 1 FROM signature_reauths r WHERE r.session_id = pg_temp.sess(p_login) AND r.consumed_at IS NOT NULL)
               THEN 'password' ELSE 'id_password' END)
  RETURNING id
$$;

-- 要約値（DS-13 7.3）をテストで別に計算する（行を 1 行ずつ読み、10,000 行ごとに塊の SHA-256 を足す）
CREATE FUNCTION pg_temp.dg(p_sql text) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
  r       record;
  v_chunk text := '';
  v_k     integer := 0;
  v_n     bigint := 0;
  v_parts bytea := ''::bytea;
BEGIN
  FOR r IN EXECUTE p_sql LOOP
    v_chunk := v_chunk || r.line || chr(10);
    v_k := v_k + 1;
    v_n := v_n + 1;
    IF v_k = 10000 THEN
      v_parts := v_parts || sha256(convert_to(v_chunk, 'UTF8'));
      v_chunk := '';
      v_k := 0;
    END IF;
  END LOOP;
  IF v_k > 0 THEN
    v_parts := v_parts || sha256(convert_to(v_chunk, 'UTF8'));
  END IF;
  RETURN jsonb_build_object('rows', v_n, 'sha256', encode(sha256(v_parts), 'hex'));
END $$;
-- 書いたファイルのバイト数と SHA-256（スーパーユーザーだけ。ワーカーが書いた後にファイルから求める値の代わり）
CREATE FUNCTION pg_temp.finfo(p_dir text, p_name text, p_rows bigint) RETURNS jsonb
LANGUAGE sql AS $$
  SELECT jsonb_build_object('name', p_name, 'rows', p_rows, 'bytes', octet_length(b), 'sha256', encode(sha256(b), 'hex'))
    FROM (SELECT pg_read_binary_file(p_dir || '/' || p_name) AS b) x
$$;
CREATE FUNCTION pg_temp.files(p_part text) RETURNS jsonb
LANGUAGE sql STABLE AS $$ SELECT jsonb_agg(e ORDER BY name) FROM fl WHERE part = p_part $$;
CREATE FUNCTION pg_temp.digests(p_part text) RETURNS jsonb
LANGUAGE sql STABLE AS $$ SELECT jsonb_object_agg(name, d) FROM dig WHERE part = p_part $$;
-- 要約値・ファイルの一覧の 1 つを書き換えたもの（照合の失敗の確認用）
CREATE FUNCTION pg_temp.digests_with(p_part text, p_name text, p_value jsonb) RETURNS jsonb
LANGUAGE sql STABLE AS $$ SELECT pg_temp.digests(p_part) || jsonb_build_object(p_name, p_value) $$;
CREATE FUNCTION pg_temp.files_without(p_part text, p_name text) RETURNS jsonb
LANGUAGE sql STABLE AS $$ SELECT jsonb_agg(e ORDER BY name) FROM fl WHERE part = p_part AND name <> p_name $$;
CREATE FUNCTION pg_temp.files_rows(p_part text, p_name text, p_rows integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT jsonb_agg(CASE WHEN name = p_name THEN e || jsonb_build_object('rows', p_rows) ELSE e END ORDER BY name) FROM fl WHERE part = p_part
$$;

-- 試験の定義（架空）。登録時に適格性確認済み。DM の NAME は identifiable。置換ブロック法の割付
CREATE FUNCTION pg_temp.spec() RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$ SELECT $j$
{"spec_version": "0.1",
 "study": {"oid": "EX-024", "name": "架空試験 24", "protocol": {"number": "P-EX-024", "version": "1.0"},
           "regulatory_category": "non_gcp", "blinding": "double", "languages": ["ja"],
           "subjects": {"registration": "after_eligibility"}},
 "codelists": [{"oid": "CL.SEX", "items": [{"code": "M"}, {"code": "F"}]}],
 "randomization": {"method": "permuted_block", "block_sizes": [2], "trigger_event": "RAND",
                   "arms": [{"code": "A", "name": {"ja": "架空 A"}, "ratio": 1}, {"code": "B", "name": {"ja": "架空 B"}, "ratio": 1}]},
 "events": [
   {"oid": "SCR", "type": "scheduled", "visitnum": 1, "forms": ["DM"]},
   {"oid": "RAND", "type": "scheduled", "visitnum": 2, "window": {"anchor": "SYS.RANDDT", "target_day": 1}, "forms": ["VS"]}],
 "forms": [
   {"oid": "DM", "name": "人口統計", "item_groups": [{"oid": "DM_MAIN", "items": [
      {"oid": "NAME", "label": "氏名", "data_type": "text", "length": 20, "identifiable": true},
      {"oid": "SEX", "label": "性別", "data_type": "single_choice", "codelist": "CL.SEX"},
      {"oid": "NOTE", "label": "備考", "data_type": "text", "length": 100}]}]},
   {"oid": "VS", "name": "バイタルサイン", "item_groups": [{"oid": "VS_MAIN", "items": [
      {"oid": "VSDAT", "label": "測定日", "data_type": "date"},
      {"oid": "SYSBP", "label": "収縮期血圧", "data_type": "integer"}]}]}],
 "edit_checks": [{"oid": "EC.VS.001", "target": "VS.VSDAT", "assert": "in_window(VS.VSDAT)", "deviation": true,
                  "message": {"ja": "架空: Visit のウィンドウ外です"}}]}
$j$::jsonb $$;

-- 入力の部品
CREATE FUNCTION pg_temp.ss(p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = 24 AND site_code = p_code $$;
CREATE FUNCTION pg_temp.subj(p_no text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM subjects WHERE study_id = 24 AND subject_no = p_no $$;
CREATE FUNCTION pg_temp.openev(p_no text, p_event text) RETURNS bigint
LANGUAGE sql AS $$ INSERT INTO event_instances (study_id, subject_id, event_oid) VALUES (24, pg_temp.subj(p_no), p_event) RETURNING id $$;
CREATE FUNCTION pg_temp.fi(p_event bigint, p_form text) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO form_instances (study_id, event_instance_id, form_oid, study_version_id)
  VALUES (24, p_event, p_form, edc_study_version_id(24)) RETURNING id
$$;
CREATE FUNCTION pg_temp.put(p_fi bigint, p_group text, p_item text, p_value text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM item_group_rows WHERE study_id = 24 AND form_instance_id = p_fi AND group_oid = p_group AND row_no = 1) THEN
    INSERT INTO item_group_rows (study_id, form_instance_id, group_oid, row_no) VALUES (24, p_fi, p_group, 1);
  END IF;
  INSERT INTO item_data (study_id, form_instance_id, group_oid, row_no, item_oid, value) VALUES (24, p_fi, p_group, 1, p_item, p_value);
END $$;
CREATE FUNCTION pg_temp.done(p_fi bigint) RETURNS void
LANGUAGE sql AS $$ UPDATE form_instances SET entry_status = 'complete' WHERE study_id = 24 AND id = p_fi $$;

-- ---------------------------------------------------------------------
-- 準備: 利用者・試験 24・2 施設・ロールと付与
--   arc.dm   DM（試験全体: 入力の確認・クエリ・ロック・出力・定義・UAT 展開・終了等の申請と承認）
--   arc.pm   試験の責任者（終了等の承認だけ）   arc.crc 施設 01 の入力担当（割付を含む）   arc.none 試験の閲覧だけ
--   arc.mgr  アーカイブの管理（管理者権限: archive.manage・archive.approve）   arc.apr アーカイブの承認（管理者権限: archive.approve）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
INSERT INTO users (login, email, name_ja, name_en, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'Fictional ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['arc.dm', 'arc.pm', 'arc.crc', 'arc.mgr', 'arc.apr', 'arc.none', 'arc.pi']) AS l;
SELECT pg_temp.fails($$INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status)
                       VALUES (24, 'EX-024', '架空試験 24', 'non_gcp', 'double', 10, 'active')$$, '23514',
                     '① 試験は setup の状態で作る（active では作れない）', 'STUDY_LIFECYCLE%');
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (24, 'EX-024', '架空試験 24', 'non_gcp', 'double', 10, 'setup');
SELECT pg_temp.ok(edc_create_study_partitions(24) >= 1, '準備 試験 24 の区画を作れる');
INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES
  (24, 'A_DM', '架空 DM', '{study.read,data.view,query.read,query.raise,form.lock,export.blinded,spec.define,release.request,study.lifecycle,study.lifecycle_approve}', true),
  (24, 'A_PM', '架空 試験責任者', '{study.read,study.lifecycle_approve}', true),
  (24, 'A_ENT', '架空 入力担当', '{data.entry,data.view,query.read,query.answer,rand.allocate}', true),
  (24, 'A_NONE', '架空 閲覧', '{study.read}', true),
  (24, 'A_PI', '架空 責任医師', '{form.sign}', true),
  (NULL, 'A_MGR', '架空 アーカイブ管理', '{archive.manage,archive.approve}', true),
  (NULL, 'A_APR', '架空 アーカイブ承認', '{archive.approve}', true);
COMMIT;

BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (24, '01', '架空保存病院A'), (24, '02', '架空保存病院B');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid(v.u), CASE WHEN v.r IN ('A_MGR', 'A_APR') THEN NULL ELSE 24 END,
       (SELECT site_id FROM study_sites WHERE study_id = 24 AND name_ja = v.site), (SELECT r.id FROM roles r WHERE r.code = v.r), 1
  FROM (VALUES ('arc.dm', NULL, 'A_DM'), ('arc.pm', NULL, 'A_PM'), ('arc.crc', '架空保存病院A', 'A_ENT'),
               ('arc.none', NULL, 'A_NONE'), ('arc.mgr', NULL, 'A_MGR'), ('arc.apr', NULL, 'A_APR'),
               ('arc.pi', '架空保存病院A', 'A_PI'), ('arc.pi', '架空保存病院B', 'A_PI')) v(u, site, r);
SELECT pg_temp.ok((SELECT count(*) FROM role_assignments WHERE user_id IN (SELECT id FROM users WHERE login LIKE 'arc.%')) = 8, '準備 付与 8 件（責任医師 2 件を含む）');
SELECT pg_temp.newsess('arc.pm'), pg_temp.newsess('arc.apr'), pg_temp.newsess('arc.dm'), pg_temp.newsess('arc.mgr');
COMMIT;

-- ---------------------------------------------------------------------
-- ① 試験の状態（4 章）: setup で作り、入力に使う版（UAT 環境では UAT 版）ができたら active。状態は関数だけが変える
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.dm');
-- 登録中にするには、その施設に限った付与で form.sign を持つ責任医師と実施医療機関の長の許可の確認が要る（GCP 非適用も。DS-04 4.2。2026-12-16）
UPDATE study_sites SET irb_approved = true, head_approved = true, status = 'enrolling' WHERE study_id = 24;
WITH x AS (
  INSERT INTO study_versions (study_id, kind, seq, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256, change_reason)
  VALUES (24, 'draft', 1, '0.1', 'yaml: ' || pg_temp.spec()::text, pg_temp.spec(), sha256(convert_to('yaml: ' || pg_temp.spec()::text, 'UTF8')),
          sha256(convert_to(pg_temp.spec()::text, 'UTF8')), '架空の初版') RETURNING id)
INSERT INTO k SELECT 'd1', id FROM x;
SELECT pg_temp.ok((pg_temp.st()).status = 'setup' AND (pg_temp.st()).closed_at IS NULL, '① 定義の下書きの間は setup');
INSERT INTO k VALUES ('u1', release_deploy_uat(24, NULL, '架空の初回展開'));
SELECT pg_temp.ok((pg_temp.st()).status = 'active' AND pg_temp.audits('study.activate') = 1
                  AND (SELECT new_value ->> 'kind' FROM audit_events WHERE study_id = 24 AND action = 'study.activate') = 'uat',
                  '① 入力に使う版（UAT 環境では UAT 版）ができたら active になり、監査証跡に残る');
SELECT pg_temp.fails($$UPDATE studies SET status = 'closed' WHERE id = 24$$, '42501', '① アプリは試験の状態を直接変えられない', 'STUDY_LIFECYCLE%');
SELECT pg_temp.fails($$UPDATE studies SET retain_until = '2030-01-01' WHERE id = 24$$, '42501', '① 保存期間の満了日も直接変えられない', 'STUDY_LIFECYCLE%');
-- ライブラリに試験 24 の版から取り込んだフォーム（DB から削除するときに参照を外す）
INSERT INTO library_forms (form_oid, version, name_ja, content_json, content_sha256, source_version_id)
VALUES ('ARC24DM', 1, '架空 DM（試験 24 から）', '{"form": {"oid": "ARC24DM"}, "codelists": [], "edit_checks": []}', sha256('arc24-lib-1'),
        pg_temp.k('d1'));
COMMIT;

-- 症例（架空）: 施設 01 に 2 例。SCR の DM・RAND の VS は入力完了。2 例とも割付（置換ブロック法）
BEGIN;
SELECT pg_temp.ctx('arc.crc');
INSERT INTO subjects (study_id, study_site_id, subject_no) VALUES (24, pg_temp.ss('01'), 'X'), (24, pg_temp.ss('01'), 'X');
SELECT pg_temp.ok((SELECT array_agg(subject_no ORDER BY id) FROM subjects WHERE study_id = 24) = ARRAY['01-001', '01-002']
                  AND (SELECT bool_and(status = 'enrolled') FROM subjects WHERE study_id = 24), '準備 症例 2 例（登録時に適格性確認済み）');
INSERT INTO k VALUES ('scr1', pg_temp.openev('01-001', 'SCR')), ('rand1', pg_temp.openev('01-001', 'RAND')),
                     ('scr2', pg_temp.openev('01-002', 'SCR')), ('rand2', pg_temp.openev('01-002', 'RAND'));
INSERT INTO k VALUES ('dm1', pg_temp.fi(pg_temp.k('scr1'), 'DM')), ('vs1', pg_temp.fi(pg_temp.k('rand1'), 'VS')),
                     ('dm2', pg_temp.fi(pg_temp.k('scr2'), 'DM')), ('vs2', pg_temp.fi(pg_temp.k('rand2'), 'VS'));
SELECT pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 'NAME', '架空 一郎'), pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 'SEX', 'M'),
       pg_temp.put(pg_temp.k('dm1'), 'DM_MAIN', 'NOTE', '架空の備考 "引用符" と \ 記号');
SELECT pg_temp.done(pg_temp.k('dm1'));
SELECT pg_temp.put(pg_temp.k('vs1'), 'VS_MAIN', 'VSDAT', to_char(pg_temp.today() - 30, 'YYYY-MM-DD')),
       pg_temp.put(pg_temp.k('vs1'), 'VS_MAIN', 'SYSBP', '120');
SELECT pg_temp.done(pg_temp.k('vs1'));
SELECT pg_temp.put(pg_temp.k('dm2'), 'DM_MAIN', 'NAME', '架空 二郎'), pg_temp.put(pg_temp.k('dm2'), 'DM_MAIN', 'SEX', 'F');
SELECT pg_temp.done(pg_temp.k('dm2'));
SELECT pg_temp.put(pg_temp.k('vs2'), 'VS_MAIN', 'VSDAT', to_char(pg_temp.today() - 20, 'YYYY-MM-DD')),
       pg_temp.put(pg_temp.k('vs2'), 'VS_MAIN', 'SYSBP', '118');
SELECT pg_temp.done(pg_temp.k('vs2'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.crc');
SELECT pg_temp.ok((SELECT out_allocation_no FROM rand_allocate(24, pg_temp.subj('01-001'))) = 'R0001', '準備 割付 R0001');
SELECT pg_temp.ok((SELECT out_allocation_no FROM rand_allocate(24, pg_temp.subj('01-002'))) = 'R0002', '準備 割付 R0002');
COMMIT;

-- クエリ: q1（DM が発行、回答あり）・q2（システムクエリ →「データは正しい」で閉じて逸脱 1 件）
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO queries (study_id, number, origin, form_instance_id, group_oid, row_no, item_oid, text) VALUES
  (24, pg_temp.qn(1), 'dm', pg_temp.k('dm1'), 'DM_MAIN', 1, 'SEX', '{"ja": "架空の確認です。ご確認ください。"}');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.crc');
INSERT INTO query_messages (study_id, query_id, kind, body) VALUES (24, pg_temp.qid(1), 'answer', '架空の回答です。原資料どおりです。');
WITH x AS (
  INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id, run_kind)
  VALUES (24, 'EC.VS.001', pg_temp.k('vs1'), 1, 'fail', sha256(convert_to('架空の指紋 24', 'UTF8')), edc_study_version_id(24), 'entry') RETURNING id)
INSERT INTO k SELECT 'cr1', id FROM x;
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.crc');
INSERT INTO queries (study_id, number, origin, check_result_id, form_instance_id, group_oid, row_no, item_oid, text)
VALUES (24, pg_temp.qn(2), 'system', pg_temp.k('cr1'), pg_temp.k('vs1'), 'VS_MAIN', 1, 'VSDAT', '{"ja": "架空: Visit のウィンドウ外です"}');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.dm');
UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = 24 AND id = pg_temp.k('cr1');
INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES (24, pg_temp.qid(2), 'close', 'data_correct', '架空: 原資料で確認済み');
SELECT pg_temp.ok((SELECT count(*) FROM deviations WHERE study_id = 24) = 1
                  AND (SELECT status FROM queries WHERE id = pg_temp.qid(1)) = 'answered', '準備 クエリ 2 件（逸脱 1 件、回答済み 1 件）');
COMMIT;

-- アクセスログ（架空）: 1〜2 時間前の閲覧の記録。記録の時刻は DB が付けるため、テストだけトリガを止めて過去の時刻で入れる
RESET ROLE;
SET session_replication_role = replica;
INSERT INTO access_logs (study_id, occurred_at, event, actor_id, channel, tool, filters, returned, request_id) VALUES
  (24, now() - interval '2 hours', 'data_read', pg_temp.uid('arc.dm'), 'web', 'subject_view', '{"subject": "01-001"}', '{"rows": 1}',
   'req_7' || lpad('91', 25, '0')),
  (24, now() - interval '1 hour', 'data_read', pg_temp.uid('arc.crc'), 'web', 'form_view', '{"form": "DM"}', '{"rows": 3}',
   'req_7' || lpad('92', 25, '0'));
RESET session_replication_role;
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ② 終了の条件・申請・承認（6.1〜6.3）。条件を満たさなければ申請できない。承認は別の人が電子署名で
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.ok((SELECT array_agg(name ORDER BY name) FROM study_close_preconditions(24) WHERE NOT ok) = ARRAY['no_open_query', 'study_locked'],
                  '② 終了の条件: 未解決のクエリ（回答済みを含む）と試験全体のロックが足りない');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'close', '架空の試験終了の申請')$$, '55000',
                     '② 条件を満たさなければ終了を申請できない', 'LIFECYCLE_PRECONDITION%no_open_query%study_locked%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'reopen', '架空の再開の申請')$$, '55000',
                     '② active の試験は再開できない', 'LIFECYCLE_STATE%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'finalize', '架空の確定の申請')$$, '55000',
                     '② アーカイブがなければ確定できない', 'LIFECYCLE_STATE%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'pause', '架空の申請です')$$, '23514', '② 知らない種類', 'LIFECYCLE_KIND%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'close', '短い')$$, '23514', '② 理由は 5 文字以上', 'LIFECYCLE_REASON%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, 'lcr_x', 'close', '架空の試験終了の申請')$$, '23514', '② 番号は lcr_ + ULID',
                     'LIFECYCLE_NUMBER%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'dispose', '架空の廃棄の申請です')$$, '42501',
                     '② 廃棄は全体の読み取りの文脈で行う', '%全体の読み取り%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.dm', 'mcp');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'close', '架空の試験終了の申請')$$, '42501',
                     '② MCP からは申請できない（画面だけ）', 'LIFECYCLE_CHANNEL%');
SELECT pg_temp.ctx('arc.none');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(1), 'close', '架空の試験終了の申請')$$, '42501',
                     '② study.lifecycle の権限がなければ申請できない', 'LIFECYCLE_PERMISSION%');
COMMIT;
-- q1 を閉じ、試験全体をロックする
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES (24, pg_temp.qid(1), 'close', 'resolved', '架空: 回答で解決');
INSERT INTO k VALUES ('lock', lock_apply(24, 'study', NULL, 'lock', '架空のデータベースの固定'));
SELECT pg_temp.ok((SELECT bool_and(ok) AND count(*) = 9 FROM study_close_preconditions(24)), '② クエリを閉じて試験全体をロックすると、終了の条件 9 つをすべて満たす');
INSERT INTO k VALUES ('r1', study_lifecycle_request(24, pg_temp.lcr(1), 'close', '架空の試験終了（最終解析の完了）'));
SELECT pg_temp.ok((pg_temp.req(1)).status = 'pending' AND ((pg_temp.req(1)).payload ->> 'study_locked')::boolean
                  AND pg_temp.audits('study.lifecycle_request') = 1, '② 終了の申請（条件の結果を申請に残し、監査証跡に残る）');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(2), 'close', '架空の 2 回目の申請')$$, '55000',
                     '② 決定を待つ申請は試験ごとに 1 件', 'LIFECYCLE_PENDING%');
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r1'), 0)$$, '42501', '② 申請した人は承認できない（承認の権限があっても）',
                     'SOD_VIOLATION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.none');
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r1'), 0)$$, '42501', '② study.lifecycle_approve がなければ承認できない',
                     'LIFECYCLE_PERMISSION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm');
INSERT INTO k VALUES ('sig1', study_lifecycle_approve(24, pg_temp.k('r1'), pg_temp.reauth('arc.pm'), '架空の確認済み'));
INSERT INTO k SELECT 'arc1', id FROM study_archives WHERE study_id = 24 AND status = 'requested';
SELECT pg_temp.ok((pg_temp.st()).status = 'closed' AND (pg_temp.st()).closed_at IS NOT NULL
                  AND (pg_temp.st()).retain_until = (pg_temp.today() + interval '10 years')::date,
                  '② 承認で試験は closed、保存期間の満了日 = 承認日（日本時間）+ 10 年');
SELECT pg_temp.ok((pg_temp.arc('arc1')).number = pg_temp.arcn(1) AND (pg_temp.arc('arc1')).object_prefix = 'archive/EX-024/' || pg_temp.arcn(1)
                  AND (pg_temp.arc('arc1')).requested_audit_seq = (SELECT seq FROM audit_events WHERE study_id = 24 AND action = 'study.close')
                  AND (pg_temp.arc('arc1')).retain_until = (pg_temp.st()).retain_until,
                  '② 承認と同時にアーカイブを依頼（番号は申請と同じ ULID、監査証跡の終了の記録までを含める）');
SELECT pg_temp.ok((SELECT signer_login = 'arc.pm' AND kind = 'close' AND meaning = 'approval' AND octet_length(content_sha256) = 32
                     AND signer_name LIKE '架空 arc.pm%' FROM study_lifecycle_approvals WHERE id = pg_temp.k('sig1'))
                  AND (pg_temp.req(1)).status = 'approved' AND (pg_temp.req(1)).decided_by = pg_temp.uid('arc.pm')
                  AND (SELECT new_value ->> 'content_sha256' FROM audit_events WHERE study_id = 24 AND action = 'study.close')
                      = (SELECT encode(content_sha256, 'hex') FROM study_lifecycle_approvals WHERE id = pg_temp.k('sig1')),
                  '② 署名（氏名・意味・内容の SHA-256・再認証）を残し、監査証跡の SHA-256 と一致する');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ 終了の後の書き込みの拒否（4.3）。監査証跡・アクセスログは書ける
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT export_request(24, 'exp_' || lpad('241', 26, '0'), 'data', ARRAY['csv'])$$, '55000',
                     '③ 終了した試験の出力は依頼できない（アーカイブの data/ を使う）', 'STUDY_CLOSED%export_jobs%');
SELECT pg_temp.fails($$UPDATE studies SET retention_years = 15 WHERE id = 24$$, '55000', '③ 終了の後は保存期間を変えられない', 'STUDY_CLOSED%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
SELECT pg_temp.fails($$INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES (24, 'A_LATE', '架空 追加', '{study.read}', true)$$,
                     '55000', '③ 終了の後はロールを足せない', 'STUDY_CLOSED%roles%');
SELECT pg_temp.fails($$UPDATE role_assignments SET revoked_by = 1, revoked_at = now(), revoke_reason = '架空の異動'
                        WHERE study_id = 24 AND user_id = pg_temp.uid('arc.none')$$,
                     '55000', '③ アーカイブの作成中は付与を取り消せない（作成の後に取り消す）', 'STUDY_CLOSED%requested%');
SELECT pg_temp.fails($$UPDATE role_assignments SET site_id = NULL, revoked_by = 1, revoked_at = now(), revoke_reason = '架空の異動'
                        WHERE study_id = 24 AND user_id = pg_temp.uid('arc.crc')$$,
                     '55000', '③ 終了の後は取り消し以外の付与の変更はできない', 'STUDY_CLOSED%closed%role_assignments%');
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, role_id, granted_by)
                        VALUES (pg_temp.uid('arc.mgr'), 24, (SELECT id FROM roles WHERE study_id = 24 AND code = 'A_NONE'), 1)$$,
                     '55000', '③ 終了の後は付与を足せない', 'STUDY_CLOSED%closed%role_assignments%');
INSERT INTO access_logs (study_id, event, actor_id, channel, tool, request_id)
VALUES (24, 'audit_view', 1, 'system', 'archive_test', 'req_7' || lpad('93', 25, '0'));
SELECT pg_temp.ok((SELECT count(*) FROM access_logs WHERE study_id = 24) = 3, '③ アクセスログは終了の後も書ける');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ 再開（作ったアーカイブは無効）・取り下げ・却下・再度の終了・作り直し
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(2), 'finalize', '架空の確定の申請')$$, '55000',
                     '④ 検証済みでないアーカイブは確定できない', 'LIFECYCLE_STATE%');
INSERT INTO k VALUES ('r2', study_lifecycle_request(24, pg_temp.lcr(2), 'reopen', '架空: 解析で確認の要る点が見つかった'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm');
SELECT study_lifecycle_approve(24, pg_temp.k('r2'), pg_temp.reauth('arc.pm'));
SELECT pg_temp.ok((pg_temp.st()).status = 'active' AND (pg_temp.st()).closed_at IS NULL AND (pg_temp.st()).retain_until IS NULL
                  AND (pg_temp.arc('arc1')).status = 'void' AND pg_temp.audits('study.reopen') = 1,
                  '④ 再開の承認で active に戻り、作りかけのアーカイブは無効になる');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
INSERT INTO roles (study_id, code, name_ja, permissions, blinded) VALUES (24, 'A_LATE', '架空 追加', '{study.read}', true);
SELECT pg_temp.ok((SELECT count(*) FROM roles WHERE study_id = 24) = 6, '④ 再開の後は書ける');
COMMIT;
-- 取り下げ（申請した本人だけ）と却下（別の人。理由 5 文字以上）
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO k VALUES ('r3', study_lifecycle_request(24, pg_temp.lcr(3), 'close', '架空の試験終了（取り下げる）'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm');
SELECT pg_temp.fails($$SELECT study_lifecycle_withdraw(24, pg_temp.k('r3'))$$, '42501', '④ 取り下げられるのは申請した本人だけ', 'LIFECYCLE_PERMISSION%');
SELECT pg_temp.ctx('arc.dm');
SELECT study_lifecycle_withdraw(24, pg_temp.k('r3'));
SELECT pg_temp.ok((pg_temp.req(3)).status = 'withdrawn' AND (pg_temp.req(3)).decided_by = pg_temp.uid('arc.dm')
                  AND pg_temp.audits('study.lifecycle_withdraw') = 1, '④ 取り下げ');
INSERT INTO k VALUES ('r4', study_lifecycle_request(24, pg_temp.lcr(4), 'close', '架空の試験終了（却下される）'));
SELECT pg_temp.fails($$SELECT study_lifecycle_reject(24, pg_temp.k('r4'), '架空の却下の理由')$$, '42501', '④ 申請した人は却下できない', 'SOD_VIOLATION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm');
SELECT pg_temp.fails($$SELECT study_lifecycle_reject(24, pg_temp.k('r4'), '短い')$$, '23514', '④ 却下の理由は 5 文字以上', 'LIFECYCLE_REASON%');
SELECT study_lifecycle_reject(24, pg_temp.k('r4'), '架空: 安全性の集計が未了');
SELECT pg_temp.ok((pg_temp.req(4)).status = 'rejected' AND (pg_temp.st()).status = 'active' AND pg_temp.audits('study.lifecycle_reject') = 1,
                  '④ 却下では状態が変わらない');
SELECT pg_temp.fails($$UPDATE study_lifecycle_requests SET reason = '架空の書き換えです' WHERE id = pg_temp.k('r4')$$, '42501',
                     '④ 申請の記録は書き換えられない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO k VALUES ('r5', study_lifecycle_request(24, pg_temp.lcr(5), 'close', '架空の試験終了（確認の後）'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm');
SELECT study_lifecycle_approve(24, pg_temp.k('r5'), pg_temp.reauth('arc.pm'));
INSERT INTO k SELECT 'arc2', id FROM study_archives WHERE study_id = 24 AND status = 'requested';
SELECT pg_temp.ok((pg_temp.st()).status = 'closed' AND (pg_temp.arc('arc2')).number = pg_temp.arcn(5) AND pg_temp.audits('study.close') = 2,
                  '④ 再度の終了で新しいアーカイブを依頼する');
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r5'), pg_temp.reauth('arc.pm'))$$, '55000', '④ 決定済みの申請は承認できない',
                     'LIFECYCLE_STATE%');
COMMIT;
-- 作成の失敗と作り直し
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT archive_retry(24, pg_temp.arcn(90))$$, '55000', '④ 今のアーカイブがあれば作り直せない', 'ARCHIVE_STATE%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT archive_fail(pg_temp.k('arc2'), '架空の失敗')$$, '42501', '④ 失敗の記録はワーカー（system）だけ', 'LIFECYCLE_CHANNEL%');
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_fail(pg_temp.k('arc2'), '')$$, '23514', '④ 失敗の内容が要る', 'ARCHIVE_FAIL%');
SELECT archive_fail(pg_temp.k('arc2'), '架空: S3 への書き込みが時間切れ');
SELECT pg_temp.ok((pg_temp.arc('arc2')).status = 'failed' AND pg_temp.audits('archive.fail') = 1, '④ 作成の失敗を記録する');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO k VALUES ('arc', archive_retry(24, pg_temp.arcn(90)));
SELECT pg_temp.ok((pg_temp.arc()).status = 'requested' AND (pg_temp.arc()).close_request_id = pg_temp.k('r5')
                  AND (pg_temp.arc()).retain_until = (pg_temp.st()).retain_until AND pg_temp.audits('archive.retry') = 1,
                  '④ 作り直し（同じ終了の申請・満了日で新しいアーカイブを依頼）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ アーカイブの作成（7.1〜7.3）: REPEATABLE READ で区切りと行を読んでファイルに書き、コミットの後に別のトランザクションで完了を記録する
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_start(pg_temp.k('arc'))$$, '55000', '⑤ 行は REPEATABLE READ で読む（READ COMMITTED では始められない）',
                     'ARCHIVE_SNAPSHOT%');
SELECT pg_temp.fails($$SELECT * FROM archive_data_item_rows(pg_temp.k('arc'))$$, '55000',
                     '⑤ data/ の行も REPEATABLE READ で読む', 'ARCHIVE_SNAPSHOT%');
SELECT pg_temp.fails($$SELECT * FROM archive_casebook_audit_rows(pg_temp.k('arc'))$$, '55000',
                     '⑤ 症例 PDF の変更の履歴も REPEATABLE READ で読む', 'ARCHIVE_SNAPSHOT%');
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT archive_start(pg_temp.k('arc'))$$, '42501', '⑤ 画面からは作れない（ワーカーだけ）', 'LIFECYCLE_CHANNEL%');
SELECT pg_temp.fails($$SELECT * FROM archive_data_subject_rows(pg_temp.k('arc'))$$, '42501', '⑤ data/ の行も画面からは読めない',
                     'LIFECYCLE_CHANNEL%');
SELECT pg_temp.fails($$SELECT * FROM archive_casebook_query_rows(pg_temp.k('arc'))$$, '42501', '⑤ 症例 PDF のクエリも画面からは読めない',
                     'LIFECYCLE_CHANNEL%');
COMMIT;

BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT archive_start(pg_temp.k('arc'))::text AS start, pg_temp.k('arc') AS arc \gset
SELECT (:'start'::jsonb -> 'markers')::text AS markers \gset
INSERT INTO kt VALUES ('markers', :'markers');
SELECT pg_temp.ok((:'start'::jsonb ->> 'archive') = pg_temp.arcn(90) AND (:'start'::jsonb -> 'sites') = '["01"]'
                  AND (:'start'::jsonb ->> 'documents')::integer = 0,
                  '⑤ 開始: 番号・症例のいる施設（01 だけ）・文書の数を返す');
SELECT pg_temp.ok((:'start'::jsonb -> 'tables') ?& ARRAY['subjects', 'item_data', 'audit_events', 'access_logs', 'studies', 'study_lifecycle_requests',
                                                       'study_lifecycle_approvals', 'roles', 'export_jobs', 'users']
                  AND NOT ((:'start'::jsonb -> 'tables') ?| ARRAY['audit_heads', 'study_archives', 'audit_verifications', 'sig_verifications', 'mcp_daily_reads',
                                                                 'subject_counters', 'allocation_arms']),
                  '⑤ 盲検の部分の表: データ・監査証跡・アクセスログ・試験と終了の記録・利用者の一覧（件数の集計・連鎖の先頭・非盲検の表は入れない）');
SELECT pg_temp.ok((:'markers'::jsonb ->> 'audit_through_seq')::bigint = (SELECT max(seq) FROM audit_events WHERE study_id = 24)
                  AND (:'markers'::jsonb ->> 'audit_through_seq')::bigint >= (pg_temp.arc()).requested_audit_seq
                  AND (:'markers'::jsonb ->> 'access_cutoff')::timestamptz = (:'markers'::jsonb ->> 'snapshot_at')::timestamptz - interval '10 minutes'
                  AND (:'markers'::jsonb ->> 'study_version_id')::bigint = pg_temp.k('u1'),
                  '⑤ 区切り: 監査証跡は抽出時点の末尾まで、アクセスログは抽出時点の 10 分前まで、入力に使う版');
SELECT pg_temp.fails($$SELECT * FROM archive_table_rows(pg_temp.k('arc'), 'allocation_arms', pg_temp.ktj('markers'))$$, '23514',
                     '⑤ 非盲検の表は盲検の部分では読めない', 'ARCHIVE_TABLE%');
SELECT pg_temp.fails($$SELECT * FROM archive_table_rows(pg_temp.k('arc'), 'subjects', pg_temp.ktj('markers') || '{"audit_through_seq": 1}')$$,
                     '23514', '⑤ 区切りが合わなければ読めない', 'ARCHIVE_MARKERS%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), '[]', repeat('a', 64), '{}')$$, '55000',
                     '⑤ 完了は REPEATABLE READ のトランザクションでは記録できない（監査証跡を書くため）', 'ARCHIVE_SNAPSHOT%');
-- 行をファイルに書く（DB が返す行の文字列をそのまま 1 行ずつ）
\o :work_dir/gen_dump.sql
SELECT format(E'\\o %s/db/%s.jsonl\nSELECT line FROM archive_table_rows(%s, %L, %L) ORDER BY n;', :'archive_dir', t, :arc, t, :'markers')
  FROM jsonb_array_elements_text(:'start'::jsonb -> 'tables') t
UNION ALL
SELECT format(E'\\o %s/audit/audit_chain.tsv\nSELECT line FROM archive_table_rows(%s, %L, %L) ORDER BY n;', :'archive_dir', :arc, 'audit_chain', :'markers');
\o :work_dir/psql_sink.txt
\i :work_dir/gen_dump.sql
\o :work_dir/psql_sink.txt
-- 要約値をテストで別に計算する（同じスナップショット）
INSERT INTO dig
SELECT 'archive', t, 'db/' || t || '.jsonl', pg_temp.dg(format('SELECT n, line FROM archive_table_rows(%s, %L, %L) ORDER BY n', :arc, t, :'markers'))
  FROM jsonb_array_elements_text(:'start'::jsonb -> 'tables') t;
INSERT INTO dig VALUES ('archive', 'audit_chain', 'audit/audit_chain.tsv',
                        pg_temp.dg(format('SELECT n, line FROM archive_table_rows(%s, %L, %L) ORDER BY n', :arc, 'audit_chain', :'markers')));
INSERT INTO kt SELECT 'last_hash', split_part(line, chr(9), 1) FROM archive_table_rows(:arc, 'audit_chain', :'markers') ORDER BY n DESC LIMIT 1;
SELECT pg_temp.ok((SELECT (d ->> 'rows')::bigint FROM dig WHERE part = 'archive' AND name = 'audit_chain') = (:'markers'::jsonb ->> 'audit_through_seq')::bigint
                  AND (SELECT (d ->> 'rows')::bigint FROM dig WHERE part = 'archive' AND name = 'subjects') = 2
                  AND (SELECT (d ->> 'rows')::bigint FROM dig WHERE part = 'archive' AND name = 'access_logs') = 2
                  AND (SELECT (d ->> 'rows')::bigint FROM dig WHERE part = 'archive' AND name = 'study_lifecycle_requests') = 5,
                  '⑤ 行数: 監査証跡 = 区切りの連番、症例 2、アクセスログは区切りより前の 2、終了等の申請 5');
SELECT pg_temp.ok((SELECT array_agg(line::jsonb ->> 'login' ORDER BY n) FROM archive_table_rows(:arc, 'users', :'markers'))
                    @> ARRAY['arc.dm', 'arc.pm', 'arc.crc', 'arc.none']
                  AND NOT (SELECT bool_or(line::jsonb ->> 'login' IN ('arc.mgr', 'arc.apr')) FROM archive_table_rows(:arc, 'users', :'markers'))
                  AND (SELECT bool_and(line::jsonb ?& ARRAY['id', 'kind', 'login', 'name_ja', 'name_en'] AND NOT line::jsonb ? 'email')
                         FROM archive_table_rows(:arc, 'users', :'markers')),
                  '⑤ 利用者の一覧: 付与の対象者と操作者（ID・種類・ログイン ID・氏名だけ。メールを入れない。試験に関わっていない人は入らない）');
-- data/ の行（2026-12-18 のユーザーの選択「すべて入れる」）: データの出力と同じ問い合わせで、すべての施設・identifiable の値を含める
SELECT pg_temp.ok((SELECT count(*) FROM archive_data_subject_rows(:arc)) = 2
                  AND (SELECT array_agg(site_code || '-' || subject_no ORDER BY subject_no) FROM archive_data_subject_rows(:arc))
                      = (SELECT array_agg(ss.site_code || '-' || s.subject_no ORDER BY s.subject_no) FROM subjects s
                           JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id WHERE s.study_id = 24),
                  '⑤ data/ の症例: 試験のすべての症例');
SELECT pg_temp.ok((SELECT count(*) FROM archive_data_item_rows(:arc)) = (SELECT count(*) FROM item_data WHERE study_id = 24)
                  AND (SELECT value FROM archive_data_item_rows(:arc, 'DM') WHERE item_oid = 'NAME' AND value = '架空 一郎') IS NOT NULL
                  AND NOT (SELECT bool_or(masked) FROM archive_data_item_rows(:arc))
                  AND (SELECT count(*) FROM archive_data_item_rows(:arc, 'VS')) = (SELECT count(*) FROM archive_data_item_rows(:arc) WHERE form_oid = 'VS'),
                  '⑤ data/ の値: 試験のすべての値で、identifiable の値も伏せない。フォームで絞れる');
SELECT pg_temp.fails(format('SELECT * FROM archive_data_key_open_rows(%s)', :arc), '42501',
                     '⑤ キーオープンの前は data/ に群を入れない（群の行を読めない）', 'ARCHIVE_KEY_OPEN%');
SELECT pg_temp.fails(format('SELECT * FROM edc_data_key_open_rows(24, NULL)'), '42501', '⑤ アプリは群の行の共通の部品を直接呼べない');
-- 症例 PDF の変更の履歴・クエリ・署名（段階 16 の 16-3。2026-12-18 のユーザーの選択「症例の監査証跡すべて」「すべて」）
SELECT pg_temp.ok((SELECT count(*) FROM archive_casebook_audit_rows(:arc))
                    = (SELECT count(*) FROM audit_events WHERE study_id = 24 AND subject_id IS NOT NULL)
                  AND (SELECT array_agg(seq ORDER BY seq) FROM archive_casebook_audit_rows(:arc) WHERE subject_no = '01-001')
                      = (SELECT array_agg(e.seq ORDER BY e.seq) FROM audit_events e WHERE e.study_id = 24 AND e.subject_id = pg_temp.subj('01-001'))
                  AND EXISTS (SELECT 1 FROM archive_casebook_audit_rows(:arc)
                               WHERE action = 'item_data.create' AND item_oid = 'NAME' AND new_value ->> 'value' = '架空 一郎'
                                 AND site_code = '01' AND subject_no = '01-001' AND event_oid = 'SCR' AND repeat_no = 1 AND form_oid = 'DM'),
                  '⑤ 症例 PDF の変更の履歴: 症例に結び付いた監査証跡のすべて（identifiable の値も伏せない）');
SELECT pg_temp.ok((SELECT bool_and(form_oid IS NOT NULL AND repeat_no = 1) FROM archive_casebook_audit_rows(:arc)
                    WHERE target_type IN ('item_data', 'query'))
                  AND (SELECT count(*) FROM archive_casebook_audit_rows(:arc) WHERE target_type = 'query' AND form_oid = 'VS' AND event_oid = 'RAND') >= 1
                  AND (SELECT count(*) FROM archive_casebook_audit_rows(:arc)
                        WHERE target_type = 'allocation' AND form_oid IS NULL AND event_oid = 'RAND' AND repeat_no IS NULL) = 2
                  AND NOT EXISTS (SELECT 1 FROM archive_casebook_audit_rows(:arc)
                                   WHERE form_oid IS NOT NULL
                                     AND target_type NOT IN ('item_data', 'form_instance', 'query', 'query_draft', 'sdv_record', 'signature')),
                  '⑤ 症例 PDF の変更の履歴: フォームの記録（値・クエリ）に結び付く行に Visit・回・フォーム、症例・割付・Visit の行はフォームなし');
SELECT pg_temp.ok((SELECT array_agg(number || ':' || status ORDER BY number) FROM archive_casebook_query_rows(:arc))
                      = ARRAY[pg_temp.qn(1) || ':closed', pg_temp.qn(2) || ':closed']
                  AND (SELECT jsonb_array_length(messages) FROM archive_casebook_query_rows(:arc) WHERE number = pg_temp.qn(1))
                      = (SELECT count(*) FROM query_messages WHERE study_id = 24 AND query_id = pg_temp.qid(1))
                  AND (SELECT messages @> '[{"kind": "answer", "body": "架空の回答です。原資料どおりです。"}]'
                         FROM archive_casebook_query_rows(:arc) WHERE number = pg_temp.qn(1))
                  AND (SELECT form_oid || '/' || event_oid FROM archive_casebook_query_rows(:arc) WHERE number = pg_temp.qn(2)) = 'VS/RAND',
                  '⑤ 症例 PDF のクエリ: 閉じたものも、やりとりを含めすべて');
SELECT pg_temp.ok((SELECT count(*) FROM archive_casebook_signature_rows(:arc)) = (SELECT count(*) FROM signatures WHERE study_id = 24),
                  '⑤ 症例 PDF の署名: 試験の署名の記録のすべて');
COMMIT;

-- 区切りの後のアクセスログ（追補に入る）
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO access_logs (study_id, event, actor_id, channel, tool, request_id)
VALUES (24, 'audit_view', pg_temp.uid('arc.dm'), 'web', 'audit_search', 'req_7' || lpad('94', 25, '0'));
COMMIT;

-- 代わりのファイル（CRF・症例 PDF・データの出力）と、ファイルの一覧・manifest（スーパーユーザーがファイルを読む）
RESET ROLE;
\o :archive_dir/crf/crf_blank.pdf
SELECT '架空の CRF 見本（試作のテストの代わりのファイル）';
\o :archive_dir/crf/acrf.pdf
SELECT '架空の注釈付き CRF（試作のテストの代わりのファイル）';
\o :archive_dir/casebooks/01.zip
SELECT '架空の施設 01 の症例 PDF（試作のテストの代わりのファイル）';
\o :archive_dir/data/EX-024_data_csv.zip
SELECT '架空のデータの出力（識別情報を含む。試作のテストの代わりのファイル）';
\o :work_dir/psql_sink.txt
INSERT INTO fl SELECT 'archive', file, pg_temp.finfo(:'archive_dir', file, (d ->> 'rows')::bigint) FROM dig WHERE part = 'archive';
INSERT INTO fl SELECT 'archive', x, pg_temp.finfo(:'archive_dir', x, 0)
  FROM unnest(ARRAY['crf/crf_blank.pdf', 'crf/acrf.pdf', 'casebooks/01.zip', 'data/EX-024_data_csv.zip', 'tools/verify_archive.py']) x;
INSERT INTO kt SELECT 'manifest', jsonb_build_object(
  'format', 'edc-archive/1', 'archive', pg_temp.arcn(90), 'study', 'EX-024', 'markers', pg_temp.ktj('markers'),
  'tables', (SELECT jsonb_object_agg(name, d || jsonb_build_object('file', file)) FROM dig WHERE part = 'archive' AND name <> 'audit_chain'),
  'audit_chain', (SELECT d || jsonb_build_object('file', file, 'last_hash', pg_temp.kt('last_hash')) FROM dig WHERE part = 'archive' AND name = 'audit_chain'),
  'files', pg_temp.files('archive'))::text;
\o :archive_dir/manifest.json
SELECT pg_temp.kt('manifest');
\o :work_dir/psql_sink.txt
INSERT INTO fl SELECT 'archive', 'manifest.json', pg_temp.finfo(:'archive_dir', 'manifest.json', 0);
INSERT INTO kt SELECT 'manifest_sha', e ->> 'sha256' FROM fl WHERE part = 'archive' AND name = 'manifest.json';
SET ROLE edc_app;

-- 完了（READ COMMITTED）: DB が要約値を計算し直して照合する
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers') || jsonb_build_object('snapshot_at', '2000-01-01T00:00:00.000000Z'),
                                             pg_temp.files('archive'), pg_temp.kt('manifest_sha'), pg_temp.digests('archive'))$$, '23514',
                     '⑤ 区切りが開始のときと合わなければ記録できない', 'ARCHIVE_MARKERS%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files_without('archive', 'casebooks/01.zip'),
                                             pg_temp.kt('manifest_sha'), pg_temp.digests('archive'))$$, '23514',
                     '⑤ 症例のいる施設の症例 PDF がなければ記録できない', 'ARCHIVE_FILES%casebooks/01.zip%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files_without('archive', 'tools/verify_archive.py'),
                                             pg_temp.kt('manifest_sha'), pg_temp.digests('archive'))$$, '23514',
                     '⑤ 検証ツールがなければ記録できない', 'ARCHIVE_FILES%tools/verify_archive.py%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files_without('archive', 'db/users.jsonl'),
                                             pg_temp.kt('manifest_sha'), pg_temp.digests('archive'))$$, '23514',
                     '⑤ 利用者の一覧がなければ記録できない', 'ARCHIVE_FILES%db/users.jsonl%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files('archive'), pg_temp.kt('manifest_sha'),
                                             pg_temp.digests('archive') - 'roles')$$, '23514', '⑤ 表の要約値が欠けていれば記録できない', 'ARCHIVE_DIGESTS%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files('archive'), pg_temp.kt('manifest_sha'),
                                             pg_temp.digests_with('archive', 'users', jsonb_build_object('rows', 1, 'sha256', repeat('0', 64))))$$,
                     '55000', '⑤ 利用者の一覧の要約値が DB と違えば記録できない', 'ARCHIVE_DIGEST_MISMATCH%users%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files('archive'), pg_temp.kt('manifest_sha'),
                                             pg_temp.digests_with('archive', 'subjects', jsonb_build_object('rows', 2, 'sha256', repeat('0', 64))))$$,
                     '55000', '⑤ 要約値が DB と違えば記録できない', 'ARCHIVE_DIGEST_MISMATCH%subjects%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files('archive'), pg_temp.kt('manifest_sha'),
                                             pg_temp.digests_with('archive', 'audit_chain', jsonb_build_object('rows', 1, 'sha256', repeat('0', 64))))$$,
                     '55000', '⑤ 監査証跡の連鎖のファイルの要約値が違えば記録できない', 'ARCHIVE_DIGEST_MISMATCH%audit_chain%');
SELECT pg_temp.fails($$SELECT archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files_rows('archive', 'db/subjects.jsonl', 3),
                                             pg_temp.kt('manifest_sha'), pg_temp.digests('archive'))$$, '23514',
                     '⑤ ファイルの行数が DB と違えば記録できない', 'ARCHIVE_FILES%db/subjects.jsonl%');
SELECT pg_temp.ok((archive_finish(pg_temp.k('arc'), pg_temp.ktj('markers'), pg_temp.files('archive'), pg_temp.kt('manifest_sha'),
                                  pg_temp.digests('archive'))).status = 'built', '⑤ 完了: DB が全表の要約値を計算し直して一致');
SELECT pg_temp.ok((pg_temp.arc()).table_digests = pg_temp.digests('archive') AND (pg_temp.arc()).manifest_sha256 = pg_temp.kt('manifest_sha')
                  AND (pg_temp.arc()).audit_through_seq = (pg_temp.ktj('markers') ->> 'audit_through_seq')::bigint
                  AND pg_temp.audits('archive.build') = 1
                  AND (SELECT (new_value ->> 'files')::integer FROM audit_events WHERE study_id = 24 AND action = 'archive.build')
                      = jsonb_array_length(pg_temp.files('archive')),
                  '⑤ 区切り・要約値・manifest の SHA-256 を記録し、監査証跡に残る');
COMMIT;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT * FROM archive_data_subject_rows(pg_temp.k('arc'))$$, '55000', '⑤ 作成の後は data/ の行を読めない', 'ARCHIVE_STATE%');
COMMIT;

-- 作成の後は付与を取り消せる（決定 21）。付与の最終の状態は DB から削除するときに追補に入れて照合する
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
UPDATE role_assignments SET revoked_by = pg_temp.uid('arc.dm'), revoked_at = now(), revoke_reason = '架空の異動（終了の後の取り消し）',
                            lock_version = lock_version + 1
 WHERE study_id = 24 AND user_id = pg_temp.uid('arc.none');
SELECT pg_temp.ok((SELECT revoked_at IS NOT NULL FROM role_assignments WHERE study_id = 24 AND user_id = pg_temp.uid('arc.none'))
                  AND NOT EXISTS (SELECT 1 FROM access_effective_permissions WHERE study_id = 24 AND user_id = pg_temp.uid('arc.none'))
                  AND EXISTS (SELECT 1 FROM access_effective_permissions WHERE study_id = 24 AND user_id = pg_temp.uid('arc.dm')),
                  '⑤ 作成の後は、終了した試験でも付与を取り消せる（異動した人の試験の権限を外す）');
SELECT pg_temp.fails($$UPDATE role_assignments SET revoke_reason = '架空の書き換えです' WHERE study_id = 24 AND user_id = pg_temp.uid('arc.none')$$,
                     '55000', '⑤ 取り消した付与は書き換えられない', 'STUDY_CLOSED%role_assignments%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 非盲検の部分（7.2）: edc_unblinded が別に作り、要約値は unblinded.archive_parts だけに残す
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT * FROM unblinded.archive_unblinded_rows(pg_temp.k('arc'), 'allocation_arms')$$, '42501',
                     '⑥ edc_app は非盲検の部分の行を読めない');
SELECT pg_temp.fails($$SELECT * FROM unblinded.archive_parts$$, '42501', '⑥ edc_app は非盲検の部分の記録を読めない');
SELECT pg_temp.fails($$SELECT archive_record_verification(pg_temp.k('arc'), true, '{}')$$, '55000', '⑥ 非盲検の部分の前は検証を記録できない',
                     'ARCHIVE_STATE%');
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(6), 'finalize', '架空のアーカイブの確定')$$, '55000',
                     '⑥ 検証の前は確定を申請できない', 'LIFECYCLE_STATE%');
COMMIT;
RESET ROLE;
SET ROLE edc_unblinded;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT * FROM unblinded.archive_unblinded_rows(pg_temp.k('arc'), 'subjects')$$, '23514', '⑥ 盲検の表は非盲検の部分では読めない',
                     'ARCHIVE_TABLE%');
\o :work_dir/gen_unb.sql
SELECT format(E'\\o %s/db_unblinded/%s.jsonl\nSELECT line FROM unblinded.archive_unblinded_rows(%s, %L) ORDER BY n;', :'archive_dir', t, :arc, t)
  FROM unnest(ARRAY['allocation_arms', 'allocation_list_entries', 'allocation_lists']) t;
\o :work_dir/psql_sink.txt
\i :work_dir/gen_unb.sql
\o :work_dir/psql_sink.txt
INSERT INTO dig
SELECT 'unblinded', t, 'db_unblinded/' || t || '.jsonl', pg_temp.dg(format('SELECT n, line FROM unblinded.archive_unblinded_rows(%s, %L) ORDER BY n', :arc, t))
  FROM unnest(ARRAY['allocation_arms', 'allocation_list_entries', 'allocation_lists']) t;
SELECT pg_temp.ok((SELECT (d ->> 'rows')::integer FROM dig WHERE part = 'unblinded' AND name = 'allocation_arms') = 2, '⑥ 割付群 2 行');
COMMIT;
RESET ROLE;
INSERT INTO fl SELECT 'unblinded', file, pg_temp.finfo(:'archive_dir', file, (d ->> 'rows')::bigint) FROM dig WHERE part = 'unblinded';
INSERT INTO kt SELECT 'umanifest', jsonb_build_object(
  'format', 'edc-archive-unblinded/1', 'archive', pg_temp.arcn(90),
  'tables', (SELECT jsonb_object_agg(name, d || jsonb_build_object('file', file)) FROM dig WHERE part = 'unblinded'),
  'files', pg_temp.files('unblinded'))::text;
\o :archive_dir/db_unblinded/manifest.json
SELECT pg_temp.kt('umanifest');
\o :work_dir/psql_sink.txt
INSERT INTO fl SELECT 'unblinded', 'db_unblinded/manifest.json', pg_temp.finfo(:'archive_dir', 'db_unblinded/manifest.json', 0);
INSERT INTO kt SELECT 'umanifest_sha', e ->> 'sha256' FROM fl WHERE part = 'unblinded' AND name = 'db_unblinded/manifest.json';
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT unblinded.archive_unblinded_finish(pg_temp.k('arc'), pg_temp.files('unblinded'), pg_temp.kt('umanifest_sha'),
                         pg_temp.digests_with('unblinded', 'allocation_arms', jsonb_build_object('rows', 2, 'sha256', repeat('0', 64))))$$,
                     '55000', '⑥ 非盲検の表の要約値が DB と違えば記録できない', 'ARCHIVE_DIGEST_MISMATCH%allocation_arms%');
SELECT pg_temp.fails($$SELECT unblinded.archive_unblinded_finish(pg_temp.k('arc'),
                         pg_temp.files('unblinded') || '[{"name": "db/extra.jsonl", "rows": 0, "bytes": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}]',
                         pg_temp.kt('umanifest_sha'), pg_temp.digests('unblinded'))$$,
                     '23514', '⑥ 非盲検の部分のファイルは db_unblinded/ にだけ置く', 'ARCHIVE_FILES%');
SELECT unblinded.archive_unblinded_finish(pg_temp.k('arc'), pg_temp.files('unblinded'), pg_temp.kt('umanifest_sha'), pg_temp.digests('unblinded'));
SELECT pg_temp.ok((SELECT table_digests = pg_temp.digests('unblinded') FROM unblinded.archive_parts WHERE archive_id = pg_temp.k('arc')),
                  '⑥ 非盲検の部分の要約値は unblinded.archive_parts に残る');
SELECT pg_temp.fails($$SELECT unblinded.archive_unblinded_finish(pg_temp.k('arc'), pg_temp.files('unblinded'), pg_temp.kt('umanifest_sha'),
                         pg_temp.digests('unblinded'))$$, '55000', '⑥ 非盲検の部分は 1 回だけ', 'ARCHIVE_STATE%');
COMMIT;
RESET ROLE;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok((pg_temp.arc()).unblinded_at IS NOT NULL
                  AND (SELECT NOT (new_value::text LIKE '%sha256%') AND (new_value ->> 'rows')::integer = 2
                         FROM audit_events WHERE study_id = 24 AND action = 'archive.build_unblinded'),
                  '⑥ 非盲検の部分ができた時刻を記録し、監査証跡には表と行の数だけ（要約値・群を書かない）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 独立した検証（7.4）: アーカイブの中の verify_archive.py を DB なしで実行し、結果を記録する
-- ---------------------------------------------------------------------
\o :work_dir/gen_verify.sql
SELECT format('\! %s -I %s/tools/verify_archive.py %s --report %s/verify_report.json --manifest-sha256 %s',
              :'python', :'archive_dir', :'archive_dir', :'work_dir', pg_temp.kt('manifest_sha'));
\o :work_dir/psql_sink.txt
\i :work_dir/gen_verify.sql
SELECT pg_temp.ok(:SHELL_EXIT_CODE = 0, '⑦ 独立した検証ツール（アーカイブの中の verify_archive.py）が DB なしで合格');
RESET ROLE;
INSERT INTO kt SELECT 'report', pg_read_file(:'work_dir' || '/verify_report.json');
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_record_verification(pg_temp.k('arc'), true, '{"tool": "x"}')$$, '23514', '⑦ 結果の形が違えば記録できない',
                     'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_record_verification(pg_temp.k('arc'), true, pg_temp.ktj('report') || '{"problems": ["架空の問題"]}')$$, '23514',
                     '⑦ 問題があれば合格にできない', 'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_record_verification(pg_temp.k('arc'), true, pg_temp.ktj('report') || '{"files_checked": 1}')$$, '23514',
                     '⑦ 全ファイルを確かめていなければ合格にできない', 'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_record_verification(pg_temp.k('arc'), true, pg_temp.ktj('report') || jsonb_build_object('manifest_sha256', repeat('0', 64)))$$,
                     '23514', '⑦ 別の manifest を確かめた結果では合格にできない', 'ARCHIVE_VERIFY%');
SELECT archive_record_verification(pg_temp.k('arc'), true, pg_temp.ktj('report'));
SELECT pg_temp.ok((pg_temp.arc()).status = 'verified' AND (pg_temp.arc()).verification ->> 'tool' = 'verify_archive.py'
                  AND ((pg_temp.arc()).verification ->> 'chain_ok')::boolean AND pg_temp.audits('archive.verify') = 1
                  AND (pg_temp.arc()).verification ->> 'manifest_sha256' = pg_temp.kt('manifest_sha')
                  AND (pg_temp.arc()).verification -> 'addendum_manifest_sha256' = 'null'::jsonb,
                  '⑦ 検証の結果（ツールと版・確かめた数・連鎖）を記録して verified');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ 確定（別の人の電子署名。DB からの削除の承認を兼ねる）と Object Lock の保持期限
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.dm');
INSERT INTO k VALUES ('r6', study_lifecycle_request(24, pg_temp.lcr(6), 'finalize', '架空のアーカイブの確定（検証済み）'));
SELECT pg_temp.ok((pg_temp.req(6)).archive_id = pg_temp.k('arc') AND (pg_temp.req(6)).payload ->> 'manifest_sha256' = pg_temp.kt('manifest_sha'),
                  '⑧ 確定の申請はアーカイブと manifest の SHA-256 を指す');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm');
INSERT INTO k VALUES ('sig6', study_lifecycle_approve(24, pg_temp.k('r6'), pg_temp.reauth('arc.pm'), '架空: 検証の結果を確認した'));
SELECT pg_temp.ok((pg_temp.arc()).status = 'finalized' AND (pg_temp.st()).status = 'archived' AND (pg_temp.st()).archived_at IS NOT NULL
                  AND pg_temp.audits('archive.finalize') = 1
                  AND (SELECT new_value ->> 'manifest_sha256' FROM audit_events WHERE study_id = 24 AND action = 'archive.finalize') = pg_temp.kt('manifest_sha'),
                  '⑧ 確定の承認でアーカイブは finalized、試験は archived');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(7), 'reopen', '架空の再開の申請')$$, '55000', '⑧ 確定の後は再開できない',
                     'LIFECYCLE_STATE%');
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_record_object_lock(pg_temp.k('arc'), (pg_temp.arc()).retain_until - 1, 100, 3)$$, '23514',
                     '⑧ 保持期限は保存期間の満了日以後', 'ARCHIVE_LOCK%');
SELECT pg_temp.fails($$SELECT archive_record_object_lock(pg_temp.k('arc'), (pg_temp.arc()).retain_until, 1, 3)$$, '23514',
                     '⑧ 全ファイルに保持期限をかける', 'ARCHIVE_LOCK%');
SELECT archive_record_object_lock(pg_temp.k('arc'), (pg_temp.arc()).retain_until, jsonb_array_length((pg_temp.arc()).files), 3);
SELECT pg_temp.ok((pg_temp.arc()).object_lock_until = (pg_temp.arc()).retain_until AND pg_temp.audits('archive.object_lock') = 1,
                  '⑧ Object Lock の保持期限を満了日まで延ばした記録');
SELECT pg_temp.fails($$SELECT archive_record_object_lock(pg_temp.k('arc'), (pg_temp.arc()).retain_until, 100, 3)$$, '55000', '⑧ 記録は 1 回',
                     'ARCHIVE_STATE%');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM archive_object_lock_due() WHERE archive_id = pg_temp.k('arc')),
                  '⑧ 保持期限を記録した後は、延ばし直す対象にならない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.mgr', 'web', true);
SELECT pg_temp.ok(archive_download(pg_temp.k('arc'), 'manifest.json') LIKE '%/manifest.json',
                  '⑧ 確定の後もダウンロードできる（このアクセスログと操作した人は追補に入る）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ DB からの削除（9 章）: 管理タスク（edc_owner）が照合し、区画を切り離し、追補を書き、照合して削除する
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_purge_begin(pg_temp.k('arc'))$$, '42501', '⑨ アプリのロールは DB からの削除を実行できない');
SELECT pg_temp.fails($$SELECT * FROM archive_purge_steps(pg_temp.k('arc'))$$, '42501', '⑨ アプリのロールは切り離しの文も得られない');
COMMIT;
RESET ROLE;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_purge_begin(pg_temp.k('arc'))$$, '55000', '⑨ アーカイブの後の監査証跡の連鎖の検証がなければ始められない',
                     'ARCHIVE_PRECONDITION%連鎖の検証%');
INSERT INTO audit_verifications (study_id, from_seq, through_seq, last_hash, ok, request_id)
SELECT 24, 1, verified_through_seq, verified_hash, ok, 'req_7' || lpad('95', 25, '0') FROM audit_verify_chain(24);
SELECT pg_temp.fails($$SELECT archive_purge_begin(pg_temp.k('arc'))$$, '55000', '⑨ アーカイブの後の署名の検証がなければ始められない',
                     'ARCHIVE_PRECONDITION%署名の検証%');
SELECT pg_temp.ok((SELECT kind = 'nightly' AND result = 'match' FROM sig_verification_record(24, 'nightly')),
                  '⑨ 署名の検証は試験の終了の後も記録できる（keep の表。終了の後の書き込みの拒否の対象でない）');
SELECT pg_temp.fails($$SELECT archive_purge_begin(pg_temp.k('arc'))$$, '55000', '⑨ 監査証跡の外部保管がアーカイブの範囲まで済んでいなければ始められない',
                     'ARCHIVE_PRECONDITION%外部保管%');
INSERT INTO audit_exports (study_id, from_seq, to_seq, prev_hash, last_hash, object_key, object_version_id, object_sha256, retain_until, request_id)
SELECT 24, 1, h.last_seq, '\x0000000000000000000000000000000000000000000000000000000000000000'::bytea, h.last_hash,
       'audit/EX-024/000001-' || lpad(h.last_seq::text, 6, '0') || '.tsv', 'v-arc-1', repeat('c', 64), now() + interval '10 years',
       'req_7' || lpad('96', 25, '0')
  FROM audit_heads h WHERE h.study_id = 24;
COMMIT;
-- 管理タスクの文脈（セッション。切り離しの文はトランザクションの外で実行する）
SELECT pg_temp.ctx('system', 'system', false, false);
BEGIN;
SELECT archive_purge_begin(pg_temp.k('arc'))::text AS purge_begin \gset
SELECT pg_temp.ok((:'purge_begin'::jsonb ->> 'compared')::integer
                    = (SELECT count(*) FROM edc_archive_tables WHERE class IN ('data', 'log') AND table_name <> 'role_assignments')
                  AND (:'purge_begin'::jsonb -> 'deleted' ->> 'public.deviations')::integer = 1
                  AND (pg_temp.arc()).status = 'purging' AND pg_temp.audits('archive.purge_begin') = 1,
                  '⑨ 開始: データ（付与は完了で追補と照合）・ログ・非盲検の表をアーカイブと照合し、区画を参照する逸脱を先に消して purging');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.mgr', 'web', true);
SET LOCAL ROLE edc_app;
SELECT pg_temp.fails($$SELECT archive_download(pg_temp.k('arc'), 'db/subjects.jsonl')$$, '55000', '⑨ 削除の途中はダウンロードできない', 'ARCHIVE_STATE%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system', true);
SET LOCAL ROLE edc_app;
SELECT pg_temp.fails($$UPDATE role_assignments SET revoked_by = 1, revoked_at = now(), revoke_reason = '架空の異動'
                        WHERE study_id = 24 AND user_id = pg_temp.uid('arc.crc')$$,
                     '55000', '⑨ DB からの削除の途中は付与を取り消せない', 'STUDY_CLOSED%purging%');
COMMIT;
BEGIN;
SELECT pg_temp.fails($$SELECT archive_purge_detached(pg_temp.k('arc'), 'item_data')$$, '55000', '⑨ 切り離しは参照する側から（順が違えば移せない）',
                     'ARCHIVE_STATE%順%');
SELECT pg_temp.fails($$SELECT archive_purge_detached(pg_temp.k('arc'), 'sdv_records')$$, '55000', '⑨ 切り離していない区画は移せない',
                     'ARCHIVE_STATE%切り離されていません%');
SELECT pg_temp.ok((SELECT count(*) FROM archive_purge_steps(pg_temp.k('arc'))) = 16
                  AND NOT EXISTS (SELECT 1 FROM archive_purge_steps(pg_temp.k('arc')) x WHERE x.sql ~ 'ALTER TABLE public\.(audit_events|access_logs) ')
                  AND (SELECT sql FROM archive_purge_steps(pg_temp.k('arc')) WHERE step = 1) LIKE 'ALTER TABLE public.sdv_records DETACH PARTITION public.sdv_records_s24 CONCURRENTLY',
                  '⑨ 切り離しの文: 区画の表 9 つの移動と、監査証跡・アクセスログを除く 7 つの DETACH … CONCURRENTLY');
COMMIT;
-- 最初の文だけ実行して止まった場合も、残りの文だけを返す
SELECT sql FROM archive_purge_steps(pg_temp.k('arc')) WHERE step = 1 \gexec
SELECT pg_temp.ok((SELECT sql FROM archive_purge_steps(pg_temp.k('arc')) WHERE step = 1) = format('SELECT archive_purge_detached(%s, %L)', pg_temp.k('arc'), 'sdv_records')
                  AND (SELECT count(*) FROM archive_purge_steps(pg_temp.k('arc'))) = 15, '⑨ 途中で止まっても、残りの文から続けられる');
SELECT sql FROM archive_purge_steps(pg_temp.k('arc')) ORDER BY step \gexec
SELECT pg_temp.ok(cardinality((pg_temp.arc()).purge_detached) = 9 AND (SELECT count(*) FROM archive_purge_steps(pg_temp.k('arc'))) = 0
                  AND (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                        WHERE n.nspname = 'archive' AND c.relname LIKE '%\_s24\_a' || pg_temp.k('arc')) = 9
                  AND to_regclass('public.item_data_s24') IS NULL AND to_regclass('public.audit_events_s24') IS NOT NULL
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 24) = 0,
                  '⑨ 区画 9 つを archive スキーマに移し、監査証跡・アクセスログは空の新しい区画で続ける');
-- 追補（区切りの後の監査証跡・アクセスログ）を書く
BEGIN;
\o :work_dir/gen_add.sql
SELECT format(E'\\o %s/addendum/%s\nSELECT line FROM archive_purge_tail_rows(%s, %L) ORDER BY n;', :'archive_dir', f, :arc, x)
  FROM (VALUES ('audit_events', 'audit_events.jsonl'), ('access_logs', 'access_logs.jsonl'), ('audit_chain', 'audit_chain.tsv'),
               ('role_assignments', 'role_assignments.jsonl'), ('users', 'users.jsonl')) v(x, f);
\o :work_dir/psql_sink.txt
\i :work_dir/gen_add.sql
\o :work_dir/psql_sink.txt
INSERT INTO dig
SELECT 'addendum', x, 'addendum/' || f, pg_temp.dg(format('SELECT n, line FROM archive_purge_tail_rows(%s, %L) ORDER BY n', :arc, x))
  FROM (VALUES ('audit_events', 'audit_events.jsonl'), ('access_logs', 'access_logs.jsonl'), ('audit_chain', 'audit_chain.tsv'),
               ('role_assignments', 'role_assignments.jsonl'), ('users', 'users.jsonl')) v(x, f);
INSERT INTO kt SELECT 'add_last', line FROM archive_purge_tail_rows(:arc, 'audit_chain') ORDER BY n DESC LIMIT 1;
SELECT pg_temp.ok((SELECT (d ->> 'rows')::integer FROM dig WHERE part = 'addendum' AND name = 'access_logs') >= 2
                  AND (SELECT (d ->> 'rows')::integer FROM dig WHERE part = 'addendum' AND name = 'audit_chain')
                      = (SELECT (d ->> 'rows')::integer FROM dig WHERE part = 'addendum' AND name = 'audit_events'),
                  '⑨ 追補: 区切りの後の監査証跡と、区切りの後のアクセスログ');
SELECT pg_temp.ok((SELECT line::jsonb ->> 'revoke_reason' FROM archive_purge_tail_rows(:arc, 'role_assignments')
                    WHERE (line::jsonb ->> 'user_id')::bigint = pg_temp.uid('arc.none')) LIKE '架空の異動%'
                  AND (SELECT count(*) FROM archive_purge_tail_rows(:arc, 'role_assignments'))
                      = (SELECT (d ->> 'rows')::bigint FROM dig WHERE part = 'archive' AND name = 'role_assignments'),
                  '⑨ 追補: 付与の最終の状態（作成の後の取り消しを含む）');
SELECT pg_temp.ok((SELECT array_agg(line::jsonb ->> 'login' ORDER BY n) FROM archive_purge_tail_rows(:arc, 'users'))
                    @> ARRAY['arc.dm', 'arc.pm', 'arc.crc', 'arc.none', 'arc.mgr']
                  AND (SELECT count(*) FROM archive_purge_tail_rows(:arc, 'users'))
                      > (SELECT (d ->> 'rows')::bigint FROM dig WHERE part = 'archive' AND name = 'users'),
                  '⑨ 追補: 削除の時点の利用者の一覧（作成の後に操作した人を含む）');
COMMIT;
RESET ROLE;
INSERT INTO fl SELECT 'addendum', file, pg_temp.finfo(:'archive_dir', file, (d ->> 'rows')::bigint) FROM dig WHERE part = 'addendum';
INSERT INTO kt SELECT 'amanifest', jsonb_build_object(
  'format', 'edc-archive-addendum/1', 'archive', pg_temp.arcn(90),
  'tables', (SELECT jsonb_object_agg(name, d || jsonb_build_object('file', file)) FROM dig WHERE part = 'addendum' AND name <> 'audit_chain'),
  'audit_chain', (SELECT d || jsonb_build_object('file', file, 'first_seq', (pg_temp.ktj('markers') ->> 'audit_through_seq')::bigint + 1,
                                                 'last_seq', (split_part(pg_temp.kt('add_last'), chr(9), 2)::jsonb ->> 'seq')::bigint,
                                                 'last_hash', split_part(pg_temp.kt('add_last'), chr(9), 1))
                    FROM dig WHERE part = 'addendum' AND name = 'audit_chain'),
  'files', pg_temp.files('addendum'))::text;
\o :archive_dir/addendum/manifest.json
SELECT pg_temp.kt('amanifest');
\o :work_dir/psql_sink.txt
INSERT INTO fl SELECT 'addendum', 'addendum/manifest.json', pg_temp.finfo(:'archive_dir', 'addendum/manifest.json', 0);
INSERT INTO kt SELECT 'addendum', jsonb_build_object('files', pg_temp.files('addendum'), 'manifest_sha256', e ->> 'sha256',
                                                     'digests', pg_temp.digests('addendum'))::text
  FROM fl WHERE part = 'addendum' AND name = 'addendum/manifest.json';
-- 追補を置いた後の独立した検証（9.4、決定 24）: アーカイブと追補を DB なしで確かめ、結果を archive_purge_finish に渡す
\o :work_dir/gen_verify2.sql
SELECT format('\! %s -I %s/tools/verify_archive.py %s --report %s/verify_report2.json --manifest-sha256 %s --addendum-sha256 %s',
              :'python', :'archive_dir', :'archive_dir', :'work_dir', pg_temp.kt('manifest_sha'), pg_temp.ktj('addendum') ->> 'manifest_sha256');
\o :work_dir/psql_sink.txt
\i :work_dir/gen_verify2.sql
SELECT pg_temp.ok(:SHELL_EXIT_CODE = 0, '⑨ 追補を置いた後、独立した検証ツールがアーカイブと追補を DB なしで確かめて合格');
INSERT INTO kt SELECT 'report2', pg_read_file(:'work_dir' || '/verify_report2.json');
SELECT pg_temp.ok(pg_temp.ktj('report2') ->> 'addendum_manifest_sha256' = pg_temp.ktj('addendum') ->> 'manifest_sha256'
                  AND (pg_temp.ktj('report2') ->> 'files_checked')::integer
                      >= jsonb_array_length((pg_temp.arc()).files) + jsonb_array_length(pg_temp.ktj('addendum') -> 'files'),
                  '⑨ 検証の結果に、確かめた追補の manifest の SHA-256 と、アーカイブと追補のファイルの数が入る');
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), pg_temp.ktj('addendum'), NULL)$$,
                     '23514', '⑨ 追補の後の検証の結果がなければ削除しない', 'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), pg_temp.ktj('addendum'), pg_temp.ktj('report'))$$,
                     '23514', '⑨ 追補を置く前の検証の結果（作成の後の 1 回目）では削除しない', 'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), pg_temp.ktj('addendum'), pg_temp.ktj('report2') || '{"problems": ["架空の問題"]}')$$,
                     '23514', '⑨ 検証で問題があれば削除しない', 'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), pg_temp.ktj('addendum'),
                         pg_temp.ktj('report2') || jsonb_build_object('files_checked', jsonb_array_length((pg_temp.arc()).files)))$$,
                     '23514', '⑨ 追補のファイルまで確かめていない結果では削除しない', 'ARCHIVE_VERIFY%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), p_verification => pg_temp.ktj('report2'), p_addendum => pg_temp.ktj('addendum') || jsonb_build_object('digests',
                         pg_temp.digests_with('addendum', 'access_logs', jsonb_build_object('rows', 1, 'sha256', repeat('0', 64)))))$$,
                     '55000', '⑨ 追補の要約値が切り離した表と違えば削除しない', 'ARCHIVE_DIGEST_MISMATCH%access_logs（追補）%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), p_verification => pg_temp.ktj('report2'), p_addendum => pg_temp.ktj('addendum') || jsonb_build_object('files',
                         (SELECT jsonb_agg(e) FROM fl WHERE part = 'addendum' AND name <> 'addendum/audit_chain.tsv')))$$,
                     '23514', '⑨ 追補のファイルが欠けていれば削除しない', 'ARCHIVE_FILES%audit_chain.tsv%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), p_verification => pg_temp.ktj('report2'), p_addendum => pg_temp.ktj('addendum') || jsonb_build_object('digests',
                         pg_temp.digests_with('addendum', 'role_assignments', (SELECT d FROM dig WHERE part = 'archive' AND name = 'role_assignments'))))$$,
                     '55000', '⑨ 付与は最終の状態（追補）と照合する（作成のときの状態では削除しない）', 'ARCHIVE_DIGEST_MISMATCH%role_assignments（追補）%');
SELECT pg_temp.fails($$SELECT archive_purge_finish(pg_temp.k('arc'), p_verification => pg_temp.ktj('report2'), p_addendum => pg_temp.ktj('addendum') || jsonb_build_object('digests',
                         pg_temp.digests_with('addendum', 'users', (SELECT d FROM dig WHERE part = 'archive' AND name = 'users'))))$$,
                     '55000', '⑨ 利用者の一覧は削除の時点の全員（追補）と照合する', 'ARCHIVE_DIGEST_MISMATCH%users（追補）%');
SELECT archive_purge_finish(pg_temp.k('arc'), pg_temp.ktj('addendum'), pg_temp.ktj('report2'))::text AS purge_finish \gset
SELECT pg_temp.ok((pg_temp.arc()).status = 'purged' AND (pg_temp.arc()).purge_audit_seq = (split_part(pg_temp.kt('add_last'), chr(9), 2)::jsonb ->> 'seq')::bigint
                  AND encode((pg_temp.arc()).purge_audit_hash, 'hex') = split_part(pg_temp.kt('add_last'), chr(9), 1)
                  AND ((pg_temp.arc()).purge_counts ->> 'public.subjects')::integer = 2
                  AND ((pg_temp.arc()).purge_counts ->> 'unblinded.allocation_arms')::integer = 2
                  AND ((pg_temp.arc()).purge_counts ->> 'public.deviations')::integer = 1
                  AND pg_temp.audits('archive.purge_finish') = 1,
                  '⑨ 完了: 照合して削除（件数を記録）。切り離した連鎖の末尾を記録');
SELECT pg_temp.ok((pg_temp.arc()).addendum_verification = pg_temp.ktj('report2') AND (pg_temp.arc()).addendum_verified_at IS NOT NULL
                  AND (SELECT new_value -> 'verification' ->> 'tool_version' FROM audit_events
                        WHERE study_id = 24 AND action = 'archive.purge_finish') = pg_temp.ktj('report2') ->> 'tool_version',
                  '⑨ 追補の後の検証の結果を削除の完了の記録と監査証跡に残す（決定 24）');
COMMIT;
RESET ROLE;
SELECT pg_temp.ctx('system', 'system', false, false);
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.ok((SELECT count(*) FROM subjects WHERE study_id = 24) = 0 AND (SELECT count(*) FROM form_instances WHERE study_id = 24) = 0
                  AND (SELECT count(*) FROM item_data WHERE study_id = 24) = 0 AND (SELECT count(*) FROM queries WHERE study_id = 24) = 0
                  AND (SELECT count(*) FROM study_versions WHERE study_id = 24) = 0 AND (SELECT count(*) FROM roles WHERE study_id = 24) = 0
                  AND (SELECT count(*) FROM role_assignments WHERE study_id = 24) = 0 AND (SELECT count(*) FROM allocations WHERE study_id = 24) = 0,
                  '⑨ 試験のデータ（症例・値・クエリ・版・ロールと付与・割付）は DB から消えている');
SELECT pg_temp.ok((pg_temp.st()).status = 'archived' AND (SELECT count(*) FROM study_lifecycle_requests WHERE study_id = 24) = 6
                  AND (SELECT count(*) FROM study_lifecycle_approvals WHERE study_id = 24) = 4
                  AND (SELECT count(*) FROM audit_events WHERE study_id = 24) >= 1,
                  '⑨ 試験・終了等の申請と承認・監査証跡（削除の後の分）は DB に残る');
SELECT pg_temp.ok((SELECT source_version_id IS NULL AND source_archived LIKE 'EX-024 %' || pg_temp.arcn(90) || '%' FROM library_forms WHERE form_oid = 'ARC24DM'),
                  '⑨ ライブラリの元の版の参照を外し、元（試験・版・アーカイブ）を文字で残す');
SELECT pg_temp.ok((SELECT ok AND checked >= 1 FROM audit_verify_chain(24, (pg_temp.arc()).purge_audit_seq + 1, (pg_temp.arc()).purge_audit_hash)),
                  '⑨ DB に残る監査証跡の連鎖は、切り離した末尾の hash から正しく続く');
COMMIT;
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM unblinded.allocation_arms WHERE study_id = 24) = 0
                  AND (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                        WHERE n.nspname = 'archive' AND c.relname LIKE '%\_s24\_%') = 0,
                  '⑨ 非盲検の表からも消え、切り離した表は残っていない');
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ⑩ 閲覧（10 章）: 全体の archive.manage。ダウンロードはアクセスログに、非盲検のファイルは監査証跡にも残す
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT archive_download(pg_temp.k('arc'), 'db/subjects.jsonl')$$, '42501', '⑩ 全体の読み取りの文脈でなければ読めない',
                     '%全体の読み取り%');
SELECT pg_temp.ctx('arc.dm', 'web', true);
SELECT pg_temp.fails($$SELECT archive_download(pg_temp.k('arc'), 'db/subjects.jsonl')$$, '42501', '⑩ 全体の archive.manage がなければ読めない',
                     'ARCHIVE_PERMISSION%');
SELECT pg_temp.ctx('arc.mgr', 'mcp', true);
SELECT pg_temp.fails($$SELECT archive_download(pg_temp.k('arc'), 'db/subjects.jsonl')$$, '42501', '⑩ MCP からは読めない', 'LIFECYCLE_CHANNEL%');
SELECT pg_temp.ctx('arc.mgr', 'web', true);
SELECT pg_temp.ok(archive_download(pg_temp.k('arc'), 'db/subjects.jsonl') = 'archive/EX-024/' || pg_temp.arcn(90) || '/db/subjects.jsonl',
                  '⑩ ダウンロードのキー（アプリが 5 分の署名付き URL にする）');
SELECT pg_temp.ok(archive_download(pg_temp.k('arc'), 'addendum/audit_chain.tsv') LIKE '%/addendum/audit_chain.tsv', '⑩ 追補もダウンロードできる');
SELECT pg_temp.ok(archive_download(pg_temp.k('arc'), 'db_unblinded/allocation_arms.jsonl') LIKE '%/db_unblinded/allocation_arms.jsonl',
                  '⑩ 非盲検のファイルもダウンロードできる');
SELECT pg_temp.ok(pg_temp.audits('archive.download_unblinded') = 1, '⑩ 非盲検のファイルのダウンロードは監査証跡にも残る');
SELECT pg_temp.fails($$SELECT archive_download(pg_temp.k('arc'), 'db/none.jsonl')$$, '23514', '⑩ ないファイル', 'ARCHIVE_FILES%');
SELECT pg_temp.ok((SELECT count(*) FROM access_logs WHERE study_id = 24 AND event = 'archive_download') = 3, '⑩ ダウンロード 3 件がアクセスログに残る');
COMMIT;
-- 全体の archive.manage・archive.approve を持つ人は、試験スコープの外でもアーカイブの記録を読める（16-5。全体の画面と試験スコープのため）
BEGIN;
SELECT pg_temp.ctx('arc.mgr');
SELECT set_config('app.study_ids', '{}', true);
SELECT pg_temp.ok((SELECT count(*) FROM study_archives WHERE study_id = 24) >= 1, '⑩ archive.manage の人は試験スコープの外のアーカイブを読める');
SELECT pg_temp.ok((SELECT count(*) FROM study_lifecycle_requests WHERE study_id = 24) = 0, '⑩ 申請など、ほかの表は試験スコープの外では読めない');
SELECT pg_temp.ctx('arc.apr');
SELECT set_config('app.study_ids', '{}', true);
SELECT pg_temp.ok((SELECT count(*) FROM study_archives WHERE study_id = 24) >= 1, '⑩ archive.approve だけの人も読める');
SELECT pg_temp.ctx('arc.dm');
SELECT set_config('app.study_ids', '{}', true);
SELECT pg_temp.ok((SELECT count(*) FROM study_archives WHERE study_id = 24) = 0, '⑩ 試験の権限だけの人は試験スコープの外のアーカイブを読めない');
SELECT pg_temp.fails($$UPDATE study_archives SET error = 'x' WHERE study_id = 24$$, '42501', '⑩ 読めても書けない（書くのは関数だけ）');
ROLLBACK;

-- ---------------------------------------------------------------------
-- ⑪ 保存期間の満了前の通知（11.1）: 180 日前と 30 日前
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM archive_due_notices() WHERE archive_id = pg_temp.k('arc'))
                  AND (SELECT notice FROM archive_due_notices((pg_temp.arc()).retain_until - 100) WHERE archive_id = pg_temp.k('arc')) = '180'
                  AND (SELECT notice FROM archive_due_notices((pg_temp.arc()).retain_until - 20) WHERE archive_id = pg_temp.k('arc')) = '30',
                  '⑪ 通知の対象: 満了の 180 日前から 180、30 日前から 30');
SELECT pg_temp.fails($$SELECT archive_record_notice(pg_temp.k('arc'), '180')$$, '55000', '⑪ 対象でなければ通知を記録できない', 'ARCHIVE_NOTICE%');
SELECT pg_temp.fails($$SELECT archive_record_notice(pg_temp.k('arc'), '90')$$, '23514', '⑪ 通知は 180 か 30', 'ARCHIVE_NOTICE%');
COMMIT;
-- 時間の経過の再現（所有者が満了日を 100 日後にする。テストだけの操作。満了日を短くさせない検査をその間だけ止める）
RESET ROLE;
ALTER TABLE studies DISABLE TRIGGER studies_lifecycle_guard;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
UPDATE study_archives SET retain_until = pg_temp.today() + 100, object_lock_until = pg_temp.today() + 100 WHERE id = pg_temp.k('arc');
UPDATE studies SET retain_until = pg_temp.today() + 100 WHERE id = 24;
COMMIT;
RESET ROLE;
ALTER TABLE studies ENABLE TRIGGER studies_lifecycle_guard;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT archive_record_notice(pg_temp.k('arc'), '180');
SELECT pg_temp.ok((pg_temp.arc()).notified_180_at IS NOT NULL AND NOT EXISTS (SELECT 1 FROM archive_due_notices() WHERE archive_id = pg_temp.k('arc')),
                  '⑪ 180 日前の通知を記録（同じ通知は繰り返さない）');
COMMIT;

-- 保存期間の延長（決定 20）: 全体の archive.manage が申請し、別の人が全体の archive.approve で承認（電子署名）。短くはしない
BEGIN;
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(10), 'extend', '架空: 承認の日が決まった', pg_temp.today() + 400)$$, '42501',
                     '⑪ 延長は全体の読み取りの文脈で行う', '%全体の読み取り%');
SELECT pg_temp.ctx('arc.dm', 'web', true);
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(10), 'extend', '架空: 承認の日が決まった', pg_temp.today() + 400)$$, '42501',
                     '⑪ 全体の archive.manage がなければ延長を申請できない', 'LIFECYCLE_PERMISSION%保存期間の延長%');
SELECT pg_temp.ctx('arc.mgr', 'web', true);
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(10), 'extend', '架空: 承認の日が決まった')$$, '23514',
                     '⑪ 延長には新しい満了日が要る', 'RETENTION_EXTEND%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(10), 'dispose', '架空の廃棄の申請です', pg_temp.today() + 400)$$, '23514',
                     '⑪ 新しい満了日は延長の申請だけに付ける', 'RETENTION_EXTEND%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(10), 'extend', '架空: 承認の日が決まった', pg_temp.today() + 50)$$, '23514',
                     '⑪ 満了日は短くできない', 'RETENTION_EXTEND%短くはしない%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(10), 'extend', '架空: 承認の日が決まった',
                                                      (((pg_temp.st()).closed_at AT TIME ZONE 'Asia/Tokyo')::date + interval '25 years 1 day')::date)$$, '23514',
                     '⑪ 終了の承認日から 25 年を超えては延ばせない', 'RETENTION_EXTEND%25 年%');
INSERT INTO k VALUES ('r10', study_lifecycle_request(24, pg_temp.lcr(10), 'extend', '架空: 承認の日が決まり、保存期間の終わりが延びた',
                                                     pg_temp.today() + 400));
SELECT pg_temp.ok((pg_temp.req(10)).archive_id = pg_temp.k('arc') AND ((pg_temp.req(10)).payload ->> 'retain_until')::date = pg_temp.today() + 100
                  AND ((pg_temp.req(10)).payload ->> 'retain_until_new')::date = pg_temp.today() + 400,
                  '⑪ 延長の申請はアーカイブと今の満了日・新しい満了日を指す');
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r10'), pg_temp.reauth('arc.mgr'))$$, '42501', '⑪ 申請した人は延長を承認できない',
                     'SOD_VIOLATION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm', 'web', true);
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r10'), pg_temp.reauth('arc.pm'))$$, '42501',
                     '⑪ 試験の承認の権限では延長を承認できない（全体の archive.approve）', 'LIFECYCLE_PERMISSION%');
SELECT pg_temp.ctx('arc.apr', 'web', true);
INSERT INTO k VALUES ('sig10', study_lifecycle_approve(24, pg_temp.k('r10'), pg_temp.reauth('arc.apr'), '架空: 承認の日を確認した'));
SELECT pg_temp.ok((pg_temp.st()).retain_until = pg_temp.today() + 400 AND (pg_temp.arc()).retain_until = pg_temp.today() + 400
                  AND (pg_temp.arc()).notified_180_at IS NULL AND (pg_temp.st()).retention_years = 10
                  AND (SELECT kind = 'extend' AND signer_login = 'arc.apr' FROM study_lifecycle_approvals WHERE id = pg_temp.k('sig10'))
                  AND pg_temp.audits('archive.retention_extend') = 1
                  AND (SELECT (new_value ->> 'retain_until_new')::date FROM audit_events WHERE study_id = 24 AND action = 'archive.retention_extend')
                      = pg_temp.today() + 400,
                  '⑪ 延長の承認で試験とアーカイブの満了日を延ばし、通知の記録を空にする（署名と監査証跡に前後の満了日が残る）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.ok((SELECT object_lock_until FROM archive_object_lock_due() WHERE archive_id = pg_temp.k('arc')) = pg_temp.today() + 100,
                  '⑪ 延長の後は Object Lock の保持期限を延ばし直す対象になる');
SELECT pg_temp.fails($$SELECT archive_record_object_lock(pg_temp.k('arc'), pg_temp.today() + 399, 100, 3)$$, '23514',
                     '⑪ 延ばし直す保持期限も新しい満了日以後', 'ARCHIVE_LOCK%');
SELECT pg_temp.fails($$SELECT archive_record_object_lock(pg_temp.k('arc'), pg_temp.today() + 400, jsonb_array_length((pg_temp.arc()).files), 3)$$, '23514',
                     '⑪ 追補のファイルにも保持期限をかける', 'ARCHIVE_LOCK%追補%');
SELECT archive_record_object_lock(pg_temp.k('arc'), pg_temp.today() + 400,
                                  jsonb_array_length((pg_temp.arc()).files) + jsonb_array_length((pg_temp.arc()).addendum -> 'files'), 3);
-- 確定の後の 1 回目の記録は追補に入った（DB に残る監査証跡は延ばし直した記録だけ）
SELECT pg_temp.ok((pg_temp.arc()).object_lock_until = pg_temp.today() + 400 AND pg_temp.audits('archive.object_lock') = 1
                  AND (SELECT (old_value ->> 'lock_until')::date = pg_temp.today() + 100 AND (new_value ->> 'lock_until')::date = pg_temp.today() + 400
                         FROM audit_events WHERE study_id = 24 AND action = 'archive.object_lock')
                  AND NOT EXISTS (SELECT 1 FROM archive_object_lock_due() WHERE archive_id = pg_temp.k('arc')),
                  '⑪ 保持期限を延ばし直した記録（アーカイブと追補の全ファイル。前後の保持期限が監査証跡に残る）');
SELECT pg_temp.fails($$SELECT archive_record_object_lock(pg_temp.k('arc'), pg_temp.today() + 500, 100, 3)$$, '55000',
                     '⑪ 保持期限が満了日以後なら記録し直さない', 'ARCHIVE_STATE%');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM archive_due_notices() WHERE archive_id = pg_temp.k('arc'))
                  AND (SELECT notice FROM archive_due_notices(pg_temp.today() + 300) WHERE archive_id = pg_temp.k('arc')) = '180',
                  '⑪ 延長の後は、新しい満了日の 180・30 日前に改めて通知する');
COMMIT;
RESET ROLE;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$UPDATE studies SET retain_until = retain_until - 1 WHERE id = 24$$, '23514',
                     '⑪ 確定の後の満了日は所有者でも短くできない（延ばすことだけ）', 'STUDY_LIFECYCLE%延ばすことだけ%');
COMMIT;
RESET ROLE;
ALTER TABLE studies DISABLE TRIGGER studies_lifecycle_guard;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
UPDATE study_archives SET retain_until = pg_temp.today() + 20, object_lock_until = pg_temp.today() + 20 WHERE id = pg_temp.k('arc');
UPDATE studies SET retain_until = pg_temp.today() + 20 WHERE id = 24;
COMMIT;
RESET ROLE;
ALTER TABLE studies ENABLE TRIGGER studies_lifecycle_guard;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT archive_record_notice(pg_temp.k('arc'), '30');
SELECT pg_temp.ok((pg_temp.arc()).notified_30_at IS NOT NULL AND pg_temp.audits('archive.retention_notice') = 2, '⑪ 30 日前の通知を記録');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ 廃棄（11.2）: 満了の後に全体の archive.manage が申請し、別の人が全体の archive.approve で承認（電子署名）、S3 から消して記録
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('arc.mgr', 'web', true);
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(7), 'dispose', '架空の保存期間の満了による廃棄')$$, '55000',
                     '⑫ 満了日の前は廃棄を申請できない', 'RETENTION_NOT_REACHED%');
COMMIT;
RESET ROLE;
ALTER TABLE studies DISABLE TRIGGER studies_lifecycle_guard;
SET ROLE edc_owner;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
UPDATE study_archives SET retain_until = pg_temp.today() - 1, object_lock_until = pg_temp.today() - 1 WHERE id = pg_temp.k('arc');
UPDATE studies SET retain_until = pg_temp.today() - 1 WHERE id = 24;
COMMIT;
RESET ROLE;
ALTER TABLE studies ENABLE TRIGGER studies_lifecycle_guard;
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('arc.dm', 'web', true);
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(7), 'dispose', '架空の保存期間の満了による廃棄')$$, '42501',
                     '⑫ 全体の archive.manage がなければ廃棄を申請できない', 'LIFECYCLE_PERMISSION%');
SELECT pg_temp.ctx('arc.mgr', 'web', true);
INSERT INTO k VALUES ('r7', study_lifecycle_request(24, pg_temp.lcr(7), 'dispose', '架空の保存期間の満了による廃棄'));
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r7'), pg_temp.reauth('arc.mgr'))$$, '42501', '⑫ 申請した人は廃棄を承認できない',
                     'SOD_VIOLATION%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.pm', 'web', true);
SELECT pg_temp.fails($$SELECT study_lifecycle_approve(24, pg_temp.k('r7'), pg_temp.reauth('arc.pm'))$$, '42501',
                     '⑫ 試験の承認の権限では廃棄を承認できない（全体の archive.approve）', 'LIFECYCLE_PERMISSION%');
SELECT pg_temp.ctx('arc.apr', 'web', true);
SELECT study_lifecycle_approve(24, pg_temp.k('r7'), pg_temp.reauth('arc.apr'), '架空: 保存期間の満了を確認した');
SELECT pg_temp.ok((pg_temp.arc()).status = 'disposing' AND pg_temp.audits('archive.dispose_approve') = 1, '⑫ 廃棄の承認');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('system', 'system');
SELECT pg_temp.fails($$SELECT archive_record_disposal(pg_temp.k('arc'), 0, 3)$$, '23514', '⑫ 消したオブジェクトの数が要る', 'ARCHIVE_DISPOSAL%');
SELECT archive_record_disposal(pg_temp.k('arc'), 120, 3, '架空: S3 から削除済み');
SELECT pg_temp.ok((pg_temp.arc()).status = 'disposed' AND (pg_temp.arc()).disposal ->> 'objects' = '120' AND (pg_temp.st()).status = 'disposed'
                  AND (pg_temp.st()).disposed_at IS NOT NULL AND pg_temp.audits('archive.dispose') = 1,
                  '⑫ 廃棄の記録: アーカイブと試験は disposed（試験の記録・申請・承認・監査証跡は DB に残る）');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('arc.mgr', 'web', true);
SELECT pg_temp.fails($$SELECT archive_download(pg_temp.k('arc'), 'db/subjects.jsonl')$$, '55000', '⑫ 廃棄の後はダウンロードできない', 'ARCHIVE_STATE%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(8), 'dispose', '架空の 2 回目の廃棄の申請')$$, '55000',
                     '⑫ 廃棄の後は申請できない', 'LIFECYCLE_STATE%');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(8), 'extend', '架空の廃棄の後の延長の申請', pg_temp.today() + 400)$$, '55000',
                     '⑫ 廃棄の後は保存期間を延長できない', 'LIFECYCLE_STATE%');
SELECT pg_temp.ctx('arc.dm');
SELECT pg_temp.fails($$SELECT study_lifecycle_request(24, pg_temp.lcr(8), 'reopen', '架空の再開の申請')$$, '42501',
                     '⑫ DB から削除した試験の権限（ロールと付与）は残らない', 'LIFECYCLE_PERMISSION%');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ 全体: 登録の漏れ・要約値の塊・連鎖
-- ---------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM archive_registry_problems()), '⑬ study_id を持つ表はすべてアーカイブの登録にある（漏れ 0）');
SELECT pg_temp.ok(edc_archive_digest('SELECT g::bigint AS n, md5(g::text) AS line FROM generate_series(1, 25000) g')
                    = pg_temp.dg('SELECT g::bigint AS n, md5(g::text) AS line FROM generate_series(1, 25000) g ORDER BY 1')
                  AND (edc_archive_digest('SELECT g::bigint AS n, md5(g::text) AS line FROM generate_series(1, 25000) g') ->> 'rows') = '25000',
                  '⑬ 要約値の塊（10,000 行ずつ、3 塊）がテストの別の計算と一致');
SELECT pg_temp.ok(edc_archive_digest('SELECT 1::bigint AS n, ''x''::text AS line WHERE false')
                    = '{"rows": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}',
                  '⑬ 行がない表の要約値は空のバイト列の SHA-256');
BEGIN;
SELECT set_config('app.study_ids', '{23,24}', true);
SELECT pg_temp.ok((SELECT ok FROM audit_verify_chain(23)) AND (SELECT count(*) FROM study_archives WHERE study_id <> 24) = 0
                  AND to_regclass('public.item_data_s23') IS NOT NULL,
                  '⑬ ほかの試験（23）には影響しない');
COMMIT;

\o
\warn '結果: すべて合格'
