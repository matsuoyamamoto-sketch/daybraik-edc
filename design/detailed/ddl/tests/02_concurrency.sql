-- =====================================================================
-- 02_concurrency.sql  監査証跡の並行書き込みのテスト（DS-01 7.4、11 章「並行性」）
--
-- run_tests.ps1 が -v part=<部分> を変えて複数の psql から呼ぶ。01_foundation_test.sql の後に実行する。
--   writer    : 試験 1 に 5 件を追記する（20 本を同時に走らせる）
--   check     : 試験 1 の連番に欠番・重複がなく、連鎖が正常であること
--   holder    : 試験 1 に追記してロックを 6 秒持ち続ける
--   lockcheck : holder の実行中に、試験 2 は待たずに書け、試験 1 は待たされることを確かめる
-- =====================================================================
\set ON_ERROR_STOP on
SELECT :'part' = 'writer' AS is_writer, :'part' = 'check' AS is_check,
       :'part' = 'holder' AS is_holder, :'part' = 'lockcheck' AS is_lockcheck \gset

SET ROLE edc_app;

\if :is_writer
BEGIN;
SELECT set_config('app.user_id', '2', true), set_config('app.study_ids', '{1}', true),
       set_config('app.channel', 'web', true), set_config('app.origin', 'human', true),
       set_config('app.request_id', 'req_' || lpad(:'w', 26, '0'), true), set_config('app.tz', 'Asia/Tokyo', true);
SELECT pg_sleep(random() * 0.05);
SELECT count(*) FROM audit_append(1, (
  SELECT jsonb_agg(jsonb_build_object('action', 'item_data.update', 'target_ref', 'writer ' || :'w' || ' #' || g,
                                      'new_value', jsonb_build_object('value', g)))
    FROM generate_series(1, 5) g));
COMMIT;
\endif

\if :is_check
BEGIN;
SELECT set_config('app.user_id', '2', true), set_config('app.study_ids', '{1}', true);
DO $$
DECLARE v_n bigint; v_max bigint; v_ok boolean;
BEGIN
  SELECT count(*), max(seq) INTO v_n, v_max FROM audit_events WHERE study_id = 1;
  SELECT ok INTO v_ok FROM audit_verify_chain(1);
  IF v_n <> v_max OR NOT v_ok THEN
    RAISE EXCEPTION 'NG  並行書き込み: 件数 %、最大の連番 %、連鎖 %', v_n, v_max, v_ok;
  END IF;
  IF (SELECT count(*) FROM audit_events WHERE study_id = 1 AND action = 'item_data.update') <> 100 THEN
    RAISE EXCEPTION 'NG  並行書き込み: 20 本 × 5 件 = 100 件にならない';
  END IF;
  RAISE NOTICE 'OK  20 本の同時書き込み（100 件）で、連番 1〜% に欠番・重複がなく連鎖も正常', v_max;
END $$;
COMMIT;
\endif

\if :is_holder
BEGIN;
SELECT set_config('app.user_id', '2', true), set_config('app.study_ids', '{1}', true),
       set_config('app.channel', 'web', true), set_config('app.origin', 'human', true),
       set_config('app.request_id', 'req_' || lpad('77', 26, '0'), true);
SELECT count(*) FROM audit_append(1, '[{"action":"item_data.update","target_ref":"holder"}]');
SELECT pg_sleep(6);
COMMIT;
\endif

\if :is_lockcheck
SET lock_timeout = '1s';
BEGIN;
SELECT set_config('app.user_id', '4', true), set_config('app.study_ids', '{2}', true),
       set_config('app.channel', 'web', true), set_config('app.origin', 'human', true),
       set_config('app.request_id', 'req_' || lpad('88', 26, '0'), true);
DO $$
DECLARE t0 timestamptz := clock_timestamp();
BEGIN
  PERFORM audit_append(2, '[{"action":"item_data.update","target_ref":"other study"}]');
  RAISE NOTICE 'OK  試験 1 の書き込み中でも、試験 2 は待たずに書ける（% ms）',
    round(extract(epoch FROM clock_timestamp() - t0) * 1000);
END $$;
COMMIT;
BEGIN;
SELECT set_config('app.user_id', '2', true), set_config('app.study_ids', '{1}', true),
       set_config('app.channel', 'web', true), set_config('app.origin', 'human', true),
       set_config('app.request_id', 'req_' || lpad('99', 26, '0'), true);
DO $$
BEGIN
  PERFORM audit_append(1, '[{"action":"item_data.update","target_ref":"same study"}]');
  RAISE EXCEPTION 'NG  同じ試験の書き込みが待たされなかった';
EXCEPTION WHEN lock_not_available THEN
  RAISE NOTICE 'OK  同じ試験の書き込みは、先の書き込みのコミットまで待たされる（1 秒で打ち切り）';
END $$;
ROLLBACK;
\endif
