-- =====================================================================
-- 16_job_queue_test.sql  ジョブのキューの DDL のテスト（DS-01 10.6）
-- 実行: 14_job_queue.sql を当てた後、スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する（run_tests.ps1）
-- =====================================================================
\set ON_ERROR_STOP on
SET client_min_messages = notice;
CREATE FUNCTION pg_temp.ok(p boolean, name text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p IS TRUE THEN RAISE NOTICE 'OK  %', name; ELSE RAISE EXCEPTION 'NG  %', name; END IF;
END $$;
CREATE FUNCTION pg_temp.denied(cmd text, name text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE cmd;
  RAISE EXCEPTION 'NG  %（通ってしまった）', name USING ERRCODE = 'P0004';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'OK  % （%）', name, SQLERRM;
END $$;
\o /dev/null

SELECT pg_temp.ok((SELECT rolcanlogin AND NOT rolsuper AND NOT rolbypassrls AND NOT rolcreaterole AND NOT rolcreatedb FROM pg_roles WHERE rolname = 'edc_queue'),
                  '① edc_queue はログインだけ（スーパーユーザー・RLS の無視・ロールと DB の作成はない）');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid = m.member OR r.oid = m.roleid WHERE r.rolname = 'edc_queue'),
                  '① edc_queue は、どのロールのメンバーでもなく、メンバーもいない');
SELECT pg_temp.ok((SELECT count(*) FROM pg_tables WHERE schemaname = 'queue') = 13
                  AND (SELECT bool_and(tableowner = 'edc_owner') FROM pg_tables WHERE schemaname = 'queue'), '① queue の表は 13、所有者は edc_owner');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                               WHERE n.nspname IN ('public', 'unblinded', 'archive') AND c.relkind IN ('r', 'p', 'v', 'm')
                                 AND has_table_privilege('edc_queue', c.oid, 'SELECT, INSERT, UPDATE, DELETE')),
                  '② edc_queue は業務の表・ビューを 1 つも読み書きできない');
SELECT pg_temp.ok(NOT has_schema_privilege('edc_app', 'queue', 'USAGE') AND NOT has_schema_privilege('edc_unblinded', 'queue', 'USAGE')
                  AND NOT has_schema_privilege('edc_queue', 'unblinded', 'USAGE') AND NOT has_schema_privilege('edc_queue', 'archive', 'USAGE')
                  AND NOT has_schema_privilege('edc_queue', 'queue', 'CREATE'),
                  '② アプリの通常のロールと非盲検のロールはキューを使えず、edc_queue は非盲検・アーカイブを使えない');

BEGIN;
SET LOCAL ROLE edc_app;
SELECT pg_temp.denied('SELECT count(*) FROM queue.solid_queue_jobs', '② edc_app はキューを読めない');
COMMIT;
BEGIN;
SET LOCAL ROLE edc_queue;
SELECT pg_temp.denied('SELECT count(*) FROM public.studies', '② edc_queue は試験を読めない');
SELECT pg_temp.denied('SELECT count(*) FROM public.item_data', '② edc_queue は症例の値を読めない');
INSERT INTO queue.solid_queue_jobs (queue_name, class_name, created_at, updated_at) VALUES ('default', 'X', now(), now());
INSERT INTO queue.solid_queue_ready_executions (job_id, queue_name, created_at) SELECT id, queue_name, now() FROM queue.solid_queue_jobs;
DELETE FROM queue.solid_queue_jobs;
SELECT pg_temp.ok((SELECT count(*) FROM queue.solid_queue_ready_executions) = 0, '③ edc_queue は積んで消せる。ジョブを消すと待ちの行も消える');
ROLLBACK;
\o
\warn '結果: すべて合格'
