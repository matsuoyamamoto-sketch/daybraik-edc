-- =====================================================================
-- 05_sites_test.sql  施設の DDL のテスト（DS-04 12 章 ①〜⑯）
--
-- 実行: 00〜04 の DDL と 03_identity_test.sql・04_study_build_test.sql を適用したデータベース
--       （run_tests.ps1 の edc_modules）に、スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。
--       試験 1（GCP・準備中）、2（GCP 非適用・準備中）、3（GCP・終了）は 04_study_build_test.sql が作ったものを使う。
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

-- p_like を渡すとエラーの文面も確かめる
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

-- 文脈。MCP なら plan ID も入れる
CREATE FUNCTION pg_temp.ctx(p_login text, p_ids text, p_channel text DEFAULT 'web') RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', coalesce(pg_temp.uid(p_login), 1)::text, true),
         set_config('app.study_ids', p_ids, true),
         set_config('app.channel', p_channel, true),
         set_config('app.origin', CASE p_channel WHEN 'mcp' THEN 'ai_assisted' WHEN 'system' THEN 'system' ELSE 'human' END, true),
         set_config('app.request_id', 'req_' || lpad(coalesce(pg_temp.uid(p_login), 1)::text, 26, '0'), true),
         set_config('app.mcp_plan_id', CASE p_channel WHEN 'mcp' THEN 'pln_' || repeat('5', 26) ELSE '' END, true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true);
$$;

-- 施設の ID（付与が使う site_id）と試験の施設の ID（試験と施設番号から）
CREATE FUNCTION pg_temp.site(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT site_id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;
CREATE FUNCTION pg_temp.ss(p_study bigint, p_code text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT id FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;
CREATE FUNCTION pg_temp.ss_status(p_study bigint, p_code text) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT status FROM study_sites WHERE study_id = p_study AND site_code = p_code $$;

-- 申請を作る（ID を返す）
CREATE FUNCTION pg_temp.request(p_study bigint) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO change_requests (study_id, kind, summary, payload, payload_sha256, change_reason)
  VALUES (p_study, 'site_bulk', '{"add": 1}', '[{"site": "05", "name": {"ja": "架空病院"}}]',
          sha256(convert_to('[{"site":"05"}]', 'UTF8')), '架空の施設を追加するため')
  RETURNING id
$$;

-- ---------------------------------------------------------------------
-- 準備: 利用者（施設管理 site.a（site.manage・user.manage）、知らせ site.b（alert.receive）、責任医師 pi.c）とロール・付与
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{1,2,3}', 'system');
SELECT set_config('app.global_read', 'on', true);          -- 管理者権限の付与を作るため
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['site.a', 'site.b', 'pi.c']) AS l;
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES
  (1,    'SITE_PI',       '架空 責任医師',     '{form.sign,data.entry}'),
  (2,    'SITE_PI_NG',    '架空 責任医師（GCP 非適用）', '{form.sign,data.entry}'),
  (1,    'SITE_APPROVER', '架空 知らせの受け取り', '{alert.receive}'),
  (1,    'SITE_MGR',      '架空 施設の管理',   '{site.manage,user.manage}');
INSERT INTO role_assignments (user_id, study_id, role_id, granted_by)
SELECT pg_temp.uid('site.b'), 1, id, 1 FROM roles WHERE code = 'SITE_APPROVER'
UNION ALL
SELECT pg_temp.uid('site.a'), 1, id, 1 FROM roles WHERE code = 'SITE_MGR';
SELECT pg_temp.ok((SELECT count(*) FROM roles WHERE code LIKE 'SITE_%') = 4, '準備 ロールと付与を作れる');
COMMIT;

-- ---------------------------------------------------------------------
-- ① ② ⑤ 試験の施設の追加（2026-12-16 に施設マスタをなくし、名称・医療機関コードを試験の施設に持たせた）。
--    施設の ID・記録者・医療機関コードのない施設のコード（S＋6 桁）は DB が入れる。施設番号・医療機関コードは試験の中で一意。
--    追加は準備中だけ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{1,2,3}');
INSERT INTO study_sites (study_id, site_id, site_code, institution_code, name_ja, name_en, status_changed_by, created_by) VALUES
  (1, 999, '01', '1310000001', '架空中央病院', 'Fictional Central Hospital', 1, 1),
  (1, NULL, '02', NULL, '架空クリニック', NULL, 1, 1),
  (2, NULL, '01', '1310000001', '架空中央病院（別の試験の名称）', NULL, 1, 1);
SELECT pg_temp.ok((SELECT bool_and(site_id = id AND status = 'pending' AND created_by = pg_temp.uid('site.a')
                                   AND status_changed_by = pg_temp.uid('site.a') AND timezone = 'Asia/Tokyo')
                     FROM study_sites), '① 追加は準備中で、施設の ID（id と同じ）と記録者は DB が入れる（指定しても上書き）');
SELECT pg_temp.ok((SELECT institution_code = 'S' || lpad(id::text, 6, '0') FROM study_sites WHERE id = pg_temp.ss(1, '02')),
                  '① 医療機関コードがなければ DB が S＋6 桁を付ける');
SELECT pg_temp.ok((SELECT count(DISTINCT name_ja) FROM study_sites WHERE institution_code = '1310000001') = 2,
                  '① 同じ医療機関はほかの試験にも登録でき、名称は試験ごとに違ってよい');
INSERT INTO study_sites (id, study_id, site_code, name_ja) VALUES (1234567, 2, '07', '架空七桁病院');
SELECT pg_temp.ok((SELECT institution_code FROM study_sites WHERE id = 1234567) = 'S1234567', '① 7 桁以上の ID は切り詰めない');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, institution_code, name_ja) VALUES (1, '03', '1310000001', '架空重複病院')$$,
                     '23505', '② 医療機関コードは試験の中で一意');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, institution_code, name_ja) VALUES (2, '08', '13 10', '架空病院')$$,
                     '23514', '② 医療機関コードの形式');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, institution_code, name_ja) VALUES (2, '08', 's000777', '架空病院')$$,
                     '23514', '② S で始まる数字の医療機関コードは手で入れられない（DB が付ける）', '%DB が付けます%');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (2, '08', '  ')$$, '23514', '② 空白だけの名称は不可');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, institution_code) VALUES (2, '08', '1310000002')$$,
                     '23502', '② 名称は必須');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (2, '01', '架空病院')$$,
                     '23505', '② 施設番号は試験の中で一意');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (2, 'ab', '架空病院')$$,
                     '23514', '② 施設番号の形式');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, name_ja, status) VALUES (2, '02', '架空病院', 'enrolling')$$,
                     '23514', '⑤ 登録中では追加できない');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (3, '01', '架空病院')$$,
                     '55000', '⑤ 終了した試験には追加できない');
COMMIT;

-- ---------------------------------------------------------------------
-- ③ 名称・英語名・医療機関コードは試験の中で変えられる（S で始まる数字のコードと空にはできない）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.b', '{1}');
UPDATE study_sites SET name_en = 'Fictional Central Hospital (renamed)', institution_code = '1310000009' WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.ok((SELECT updated_by = pg_temp.uid('site.b') AND created_by = pg_temp.uid('site.a') AND institution_code = '1310000009'
                     FROM study_sites WHERE id = pg_temp.ss(1, '01')), '③ 名称・医療機関コードを変えられ、更新者が記録される');
UPDATE study_sites SET name_ja = '架空クリニック（改称）' WHERE id = pg_temp.ss(1, '02');
SELECT pg_temp.ok((SELECT institution_code = 'S' || lpad(id::text, 6, '0') FROM study_sites WHERE id = pg_temp.ss(1, '02')),
                  '③ DB が付けたコードはほかの列を変えてもそのまま');
SELECT pg_temp.fails($$UPDATE study_sites SET institution_code = 'S900001' WHERE id = pg_temp.ss(1, '01')$$, '23514',
                     '③ S で始まる数字のコードには変えられない', '%DB が付けます%');
SELECT pg_temp.fails($$UPDATE study_sites SET institution_code = NULL WHERE id = pg_temp.ss(1, '01')$$, '23502',
                     '③ 医療機関コードは空にできない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ 確認の印の null・不正な時刻帯。⑥ 準備中から登録終了へは行けない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{1}');
SELECT pg_temp.fails($$UPDATE study_sites SET head_approved = NULL WHERE id = pg_temp.ss(1, '01')$$, '23502',
                     '⑨ 確認の印（審査委員会の承認・長の許可・契約）は null にできない');
SELECT pg_temp.fails($$UPDATE study_sites SET timezone = 'Mars/Olympus' WHERE id = pg_temp.ss(1, '01')$$, '23514',
                     '⑨ 時刻帯は IANA の名前');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑥ 準備中から登録終了へは行けない');
-- ⑩ 準備中なら施設番号を変えられる
UPDATE study_sites SET site_code = '03' WHERE id = pg_temp.ss(1, '02');
SELECT pg_temp.ok(pg_temp.ss(1, '03') IS NOT NULL, '⑩ 準備中なら施設番号を変えられる');
SELECT pg_temp.fails($$UPDATE study_sites SET site_id = pg_temp.site(1, '03') WHERE id = pg_temp.ss(1, '01')$$, '42501',
                     '⑩ 施設の ID は変えられない');
SELECT pg_temp.fails($$UPDATE study_sites SET study_id = 2 WHERE id = pg_temp.ss(1, '01')$$, '42501', '⑩ 試験は変えられない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ GCP の登録開始: 審査委員会の承認・実施医療機関の長の許可・契約の確認と、責任医師（その施設に限った form.sign）が要る
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{1}');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑦ 承認・許可・契約の確認と責任医師がなければ登録中にできない',
                     '%irb_approved, head_approved, contract_signed, principal_investigator%');
UPDATE study_sites SET irb_approved = true, contract_signed = true WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑦ 実施医療機関の長の許可の確認がなければ登録中にできない', '%: head_approved, principal_investigator');
UPDATE study_sites SET head_approved = true WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑦ 責任医師がいなければ登録中にできない', '%principal_investigator%');
-- 全施設の付与（site_id が null）は数えない
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('pi.c'), 1, NULL, id, pg_temp.uid('site.a') FROM roles WHERE code = 'SITE_PI';
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑦ 全施設の付与の form.sign は責任医師に数えない', '%principal_investigator%');
-- ⑪ 参加していない施設には施設単位の付与ができない
SELECT pg_temp.fails($$INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
                       SELECT pg_temp.uid('pi.c'), 1, 1234567, id, 1 FROM roles WHERE code = 'SITE_PI'$$,
                     '23503', '⑪ 施設単位の付与は試験の参加施設だけ');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('pi.c'), 1, pg_temp.site(1, '01'), id, pg_temp.uid('site.a') FROM roles WHERE code = 'SITE_PI';
SELECT pg_temp.ok(study_site_has_pi(1, pg_temp.site(1, '01')), '⑦ 施設に限った付与で責任医師になる');
UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.ok(pg_temp.ss_status(1, '01') = 'enrolling', '⑦ 4 つそろえば登録中にできる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ ⑩ ⑮ 状態の遷移と、登録中・終了・中止の制限、判定関数
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.b', '{1}');
SELECT pg_temp.ok(study_site_allows(pg_temp.ss(1, '01'), 'enroll') AND study_site_allows(pg_temp.ss(1, '01'), 'entry'),
                  '⑮ 登録中は症例登録・入力ができる');
SELECT pg_temp.ok(NOT study_site_allows(pg_temp.ss(1, '03'), 'entry'), '⑮ 準備中は入力できない');
SELECT pg_temp.ok(NOT study_site_allows(pg_temp.ss(1, '01'), 'unknown'), '⑮ 知らない操作は不可');
SELECT pg_temp.fails($$UPDATE study_sites SET site_code = '09' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑩ 登録中は施設番号を変えられない');
SELECT pg_temp.fails($$UPDATE study_sites SET contract_signed = false WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑩ 登録中は契約の確認を外せない', '%contract_signed%');
SELECT pg_temp.fails($$UPDATE study_sites SET head_approved = false WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑩ 登録中は実施医療機関の長の許可の確認を外せない', '%head_approved%');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑥ 登録中から終了へは直接行けない');
UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.ok((SELECT status_changed_by = pg_temp.uid('site.b') AND created_by = pg_temp.uid('site.a')
                     FROM study_sites WHERE id = pg_temp.ss(1, '01')), '⑥ 状態を変えた人は DB が入れる');
SELECT pg_temp.ok(NOT study_site_allows(pg_temp.ss(1, '01'), 'enroll') AND study_site_allows(pg_temp.ss(1, '01'), 'entry'),
                  '⑮ 登録終了は症例登録できず、入力はできる');
SELECT pg_temp.fails($$UPDATE study_sites SET irb_approved = false WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑩ 登録終了も審査委員会の承認の確認を外せない', '%: irb_approved');
UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.ok(pg_temp.ss_status(1, '01') = 'enrolling', '⑥ 登録終了から登録中に戻せる');
UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(1, '01');
UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(1, '01');
SELECT pg_temp.ok(NOT study_site_allows(pg_temp.ss(1, '01'), 'entry'), '⑮ 終了は入力できない');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrollment_closed' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑥ 終了は戻せない');
SELECT pg_temp.fails($$UPDATE study_sites SET timezone = 'UTC' WHERE id = pg_temp.ss(1, '01')$$, '55000',
                     '⑩ 終了した施設は変えられない');
-- 中止は別の状態で、準備中に戻せる（2026-12-16 のユーザーの決定。それまでは準備中 → 終了で戻せなかった）
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(1, '03')$$, '55000',
                     '⑥ 準備中から終了へは行けない（中止にする）');
UPDATE study_sites SET status = 'cancelled' WHERE id = pg_temp.ss(1, '03');
SELECT pg_temp.ok(pg_temp.ss_status(1, '03') = 'cancelled', '⑥ 準備中から中止にできる');
SELECT pg_temp.ok(NOT study_site_allows(pg_temp.ss(1, '03'), 'enroll') AND NOT study_site_allows(pg_temp.ss(1, '03'), 'entry'),
                  '⑮ 中止は症例登録・入力ができない');
SELECT pg_temp.fails($$UPDATE study_sites SET name_ja = '架空の別名' WHERE id = pg_temp.ss(1, '03')$$, '55000',
                     '⑩ 中止した施設は名称を変えられない', '%準備中に戻してから%');
SELECT pg_temp.fails($$UPDATE study_sites SET irb_approved = NOT irb_approved WHERE id = pg_temp.ss(1, '03')$$, '55000',
                     '⑩ 中止した施設は確認の印を変えられない', '%準備中に戻してから%');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'pending', timezone = 'UTC' WHERE id = pg_temp.ss(1, '03')$$, '55000',
                     '⑩ 準備中に戻すときもほかの列は変えられない', '%準備中に戻してから%');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(1, '03')$$, '55000',
                     '⑥ 中止から登録中へは行けない');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'closed' WHERE id = pg_temp.ss(1, '03')$$, '55000',
                     '⑥ 中止から終了へは行けない');
UPDATE study_sites SET status = 'pending' WHERE id = pg_temp.ss(1, '03');
SELECT pg_temp.ok((SELECT status = 'pending' AND status_changed_by = pg_temp.uid('site.b') FROM study_sites WHERE id = pg_temp.ss(1, '03')),
                  '⑥ 中止から準備中に戻せる（戻した人は DB が入れる）');
UPDATE study_sites SET timezone = 'UTC' WHERE id = pg_temp.ss(1, '03');
SELECT pg_temp.ok((SELECT timezone FROM study_sites WHERE id = pg_temp.ss(1, '03')) = 'UTC', '⑩ 戻した後は属性を変えられる');
UPDATE study_sites SET status = 'cancelled' WHERE id = pg_temp.ss(1, '03');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ GCP 非適用は倫理審査委員会の承認・研究機関の長の許可の確認と責任医師で登録中（契約は要らない。
--    長の許可と責任医師は 2026-12-16 のユーザーの決定で足した）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{2}');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(2, '01')$$, '55000',
                     '⑧ 承認・許可の確認と責任医師がなければ登録中にできない（契約は求めない）',
                     '%: irb_approved, head_approved, principal_investigator');
UPDATE study_sites SET irb_approved = true, head_approved = true WHERE id = pg_temp.ss(2, '01');
SELECT pg_temp.fails($$UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(2, '01')$$, '55000',
                     '⑧ GCP 非適用でも責任医師がいなければ登録中にできない', '%: principal_investigator');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('pi.c'), 2, pg_temp.site(2, '01'), id, pg_temp.uid('site.a') FROM roles WHERE code = 'SITE_PI_NG';
UPDATE study_sites SET status = 'enrolling' WHERE id = pg_temp.ss(2, '01');
SELECT pg_temp.ok((SELECT status = 'enrolling' AND NOT contract_signed FROM study_sites WHERE id = pg_temp.ss(2, '01')),
                  '⑧ 承認・許可の確認と責任医師がそろえば、契約なしで登録中にできる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ 申請
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{1}', 'mcp');
SELECT pg_temp.request(1);
SELECT pg_temp.ok((SELECT requested_by = pg_temp.uid('site.a') AND channel = 'mcp' AND origin = 'ai_assisted'
                          AND mcp_plan_id = 'pln_' || repeat('5', 26) AND status = 'pending'
                     FROM change_requests WHERE study_id = 1),
                  '⑫ 申請者・経路・plan ID はセッションの文脈から入る');
SELECT pg_temp.fails($$INSERT INTO change_requests (study_id, kind, status, payload, payload_sha256, change_reason)
                       VALUES (1, 'site_bulk', 'approved', '[]', sha256('x'), '最初から承認済み')$$, '23514',
                     '⑫ 申請は承認待ちで作る');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('site.a', '{3}');
SELECT pg_temp.fails($$SELECT pg_temp.request(3)$$, '55000', '⑫ 終了した試験には申請できない');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('site.a', '{1}', 'mcp');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'approved' WHERE study_id = 1$$, '42501',
                     '⑫ MCP からは反映できない（画面だけ）');
SELECT pg_temp.ctx('site.b', '{1}');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'approved' WHERE study_id = 1$$, '42501',
                     '⑫ 施設の一括は site.manage がなければ反映できない（alert.receive では決められない）', '%site.manage%');
SELECT pg_temp.ctx('site.a', '{1}');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'rejected' WHERE study_id = 1$$, '23514',
                     '⑫ 却下にはコメントが要る');
SELECT pg_temp.ctx('pi.c', '{1}');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'withdrawn', decision_comment = '取り下げます' WHERE study_id = 1$$,
                     '42501', '⑫ 取り下げは申請者だけ');
SELECT pg_temp.ctx('site.a', '{1}');
SELECT pg_temp.fails($$UPDATE change_requests SET payload = '[]' WHERE study_id = 1$$, '42501', '⑫ 申請の内容は変えられない');
UPDATE change_requests SET status = 'approved' WHERE study_id = 1;
SELECT pg_temp.ok((SELECT decided_by = pg_temp.uid('site.a') AND requested_by = pg_temp.uid('site.a') AND decided_at IS NOT NULL
                     FROM change_requests WHERE study_id = 1),
                  '⑫ 施設の一括は、申請した本人（site.manage）が画面で確かめて反映でき、決定者は DB が入れる（2026-12-12 の決定）');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'rejected', decision_comment = 'やはり却下します' WHERE study_id = 1$$,
                     '55000', '⑫ 決定後は変えられない');
COMMIT;

-- ユーザーの一括（user_bulk）は、試験の user.manage を持つ人が確かめて反映する（申請した本人も可。2026-12-16 のユーザーの決定。
-- 前は申請者以外の change.approve。change.approve は同じ日に alert.receive に名前を変えた）
BEGIN;
SELECT pg_temp.ctx('site.a', '{1}', 'mcp');
INSERT INTO change_requests (study_id, kind, summary, payload, payload_sha256, change_reason)
VALUES (1, 'user_bulk', '{"invite": 1}', '[]', sha256(convert_to('[]', 'UTF8')), '架空の担当者を招待するため');
SELECT pg_temp.ctx('site.b', '{1}');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'approved' WHERE study_id = 1 AND kind = 'user_bulk'$$, '42501',
                     '⑫ ユーザーの一括は user.manage がなければ決められない（alert.receive では決められない）', '%user.manage%');
SELECT pg_temp.ctx('pi.c', '{1}');
SELECT pg_temp.fails($$UPDATE change_requests SET status = 'rejected', decision_comment = '却下します' WHERE study_id = 1 AND kind = 'user_bulk'$$,
                     '42501', '⑫ ユーザーの一括は user.manage がなければ却下もできない', '%user.manage%');
SELECT pg_temp.ctx('site.a', '{1}');
UPDATE change_requests SET status = 'approved' WHERE study_id = 1 AND kind = 'user_bulk';
SELECT pg_temp.ok((SELECT decided_by = pg_temp.uid('site.a') AND requested_by = pg_temp.uid('site.a')
                     FROM change_requests WHERE study_id = 1 AND kind = 'user_bulk'),
                  '⑫ ユーザーの一括は、申請した本人（user.manage）が画面で確かめて反映できる（2026-12-16 の決定）');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('site.a', '{1}', 'mcp');
SELECT pg_temp.request(1);
SELECT pg_temp.ctx('site.a', '{1}');
UPDATE change_requests SET status = 'withdrawn', decision_comment = '内容を直して出し直すため'
 WHERE study_id = 1 AND status = 'pending';
SELECT pg_temp.ok((SELECT count(*) FROM change_requests WHERE study_id = 1 AND status = 'withdrawn'
                     AND decided_by = pg_temp.uid('site.a')) = 1, '⑫ 申請者は画面で取り下げられる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ 申請は削除できない（試験の施設の削除は ⑰。2026-12-18 までは施設も削除できなかった）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{1,2}');
SELECT pg_temp.fails($$DELETE FROM change_requests$$, '42501', '⑬ 申請は削除できない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑭ 他の試験の施設・申請は見えない。非盲検の接続は施設だけ読める
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('site.a', '{2}');
SELECT pg_temp.ok((SELECT count(*) FROM study_sites WHERE study_id = 1) = 0
                  AND (SELECT count(*) FROM change_requests WHERE study_id = 1) = 0,
                  '⑭ スコープ外の試験の施設・申請は見えない');
SELECT pg_temp.fails($$INSERT INTO study_sites (study_id, site_code, name_ja) VALUES (1, '08', '架空病院')$$,
                     '42501', '⑭ スコープ外の試験に施設を追加できない');
COMMIT;
RESET ROLE;

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('site.b', '{1}');
SELECT pg_temp.ok((SELECT count(*) FROM study_sites WHERE study_id = 1) = 2, '⑭ 非盲検の接続は施設を読める');
SELECT pg_temp.fails('SELECT count(*) FROM change_requests', '42501', '⑭ 非盲検の接続は申請を読めない');
SELECT pg_temp.fails($$UPDATE study_sites SET timezone = 'UTC'$$, '42501', '⑭ 非盲検の接続は施設を変えられない');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑯ 医療機関の辞書（2026-12-18）: 取り込みは institution.manage を持つ人が画面で、入れ替え待ち → 入れ替え（前の辞書は
--    入れ替わり済み）か取り消し。行は自分の取り込み中の辞書にだけ足し、件数がそろわなければ入れ替えられない。
--    消せるのは前の辞書と取り消した辞書の行だけ。取り込みの記録は消せない。データはすべて架空（コードの形だけ本物と同じ）
-- ---------------------------------------------------------------------
CREATE FUNCTION pg_temp.inst_import(p_rows integer, p_hospitals integer, p_name_en integer) RETURNS bigint
LANGUAGE sql AS $$
  INSERT INTO institution_imports (file_name, file_sha256, row_count, hospital_count, name_en_count, code_as_of, name_en_as_of,
                                   staged_by)
  VALUES ('institutions.csv', sha256(convert_to('架空の辞書 ' || p_rows, 'UTF8')), p_rows, p_hospitals, p_name_en,
          DATE '2026-12-01', DATE '2026-06-01', 1)
  RETURNING id
$$;
CREATE FUNCTION pg_temp.inst_row(p_import bigint, p_code text, p_kind text, p_name_en text DEFAULT NULL) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO institutions (import_id, code, name_ja, name_en, kind, prefecture_code, postal_code, address, search_text)
  VALUES (p_import, p_code, '架空病院 ' || p_code, p_name_en, p_kind, substr(p_code, 1, 2)::smallint, '1000001', '架空区架空町1-1',
          '架空病院' || p_code)
$$;
CREATE FUNCTION pg_temp.inst_id(p_status text) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT max(id) FROM institution_imports WHERE status = p_status $$;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{}', 'system');
SELECT set_config('app.global_read', 'on', true);
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['inst.a', 'inst.b']) AS l;
INSERT INTO roles (study_id, code, name_ja, permissions) VALUES (NULL, 'X_INST', '架空 医療機関の辞書の管理', '{institution.manage}');
INSERT INTO role_assignments (user_id, study_id, role_id, granted_by)
SELECT pg_temp.uid(l), NULL, (SELECT id FROM roles WHERE code = 'X_INST'), 1 FROM unnest(ARRAY['inst.a', 'inst.b']) AS l;
COMMIT;

BEGIN;
SELECT pg_temp.ctx('site.a', '{}');
SELECT pg_temp.fails($$SELECT pg_temp.inst_import(3, 2, 1)$$, '42501', '⑯ institution.manage がなければ辞書を取り込めない',
                     '%institution.manage%');
SELECT pg_temp.ctx('inst.a', '{}', 'mcp');
SELECT pg_temp.fails($$SELECT pg_temp.inst_import(3, 2, 1)$$, '42501', '⑯ 辞書は画面で人が取り込む（MCP からは取り込めない）',
                     '%画面で人が%');
SELECT pg_temp.ctx('inst.a', '{}');
SELECT pg_temp.fails($$INSERT INTO institution_imports (status, file_name, file_sha256, row_count, hospital_count, name_en_count,
                                                        code_as_of, staged_by)
                       VALUES ('applied', 'x.csv', sha256('x'), 1, 0, 0, DATE '2026-12-01', 1)$$,
                     '23514', '⑯ 取り込みは入れ替え待ちで作る', '%staged%');
SELECT pg_temp.inst_import(3, 2, 1);
SELECT pg_temp.ok((SELECT staged_by = pg_temp.uid('inst.a') AND decided_by IS NULL FROM institution_imports
                    WHERE id = pg_temp.inst_id('staged')), '⑯ 取り込んだ人は文脈から入る（指定しても上書き）');
SELECT pg_temp.fails($$SELECT pg_temp.inst_import(1, 0, 0)$$, '23505', '⑯ 入れ替え待ちの辞書は 1 つだけ');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('inst.b', '{}');
SELECT pg_temp.fails($$SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '1311234567', 'hospital')$$, '55000',
                     '⑯ 行はほかの人が取り込み中の辞書には足せない', '%自分が取り込み中%');
SELECT pg_temp.ctx('inst.a', '{}');
SELECT pg_temp.fails($$SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '1321234567', 'clinic')$$, '23514',
                     '⑯ 医療機関コードは医科の 10 桁（3 桁目が 1）', '%inst_code%');
SELECT pg_temp.fails($$INSERT INTO institutions (import_id, code, name_ja, kind, prefecture_code, address, search_text)
                       VALUES (pg_temp.inst_id('staged'), '1311234567', '架空病院', 'clinic', 14, '架空', '架空')$$, '23514',
                     '⑯ 医療機関コードの先頭 2 桁は都道府県コード', '%inst_code%');
SELECT pg_temp.fails($$SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '1311234567', 'pharmacy')$$, '23514',
                     '⑯ 種類は病院か診療所', '%inst_kind%');
SELECT pg_temp.fails($$SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '1311234567', 'clinic', ' ')$$, '23514',
                     '⑯ 英語名は空の文字にしない（ないときは null）', '%inst_name%');
SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '1311234567', 'hospital', 'Fictional Hospital');
SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '2711234560', 'hospital');
SELECT pg_temp.fails($$UPDATE institution_imports SET status = 'applied' WHERE status = 'staged'$$, '55000',
                     '⑯ 行が取り込みの件数とそろわなければ入れ替えられない', '%合いません%');
SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '0111234567', 'clinic');
SELECT pg_temp.ctx('site.a', '{}');
SELECT pg_temp.fails($$UPDATE institution_imports SET status = 'applied' WHERE status = 'staged'$$, '42501',
                     '⑯ institution.manage がなければ入れ替えられない', '%institution.manage%');
SELECT pg_temp.ctx('inst.a', '{}');
UPDATE institution_imports SET status = 'applied', decided_by = 1 WHERE status = 'staged';
SELECT pg_temp.ok((SELECT decided_by = pg_temp.uid('inst.a') AND decided_at IS NOT NULL FROM institution_imports
                    WHERE id = pg_temp.inst_id('applied')), '⑯ 入れ替えると、入れ替えた人・日時が文脈から入る');
SELECT pg_temp.fails($$SELECT pg_temp.inst_row(pg_temp.inst_id('applied'), '4011234567', 'clinic')$$, '55000',
                     '⑯ 入れ替えた辞書には行を足せない', '%取り込み中%');
SELECT pg_temp.fails($$DELETE FROM institutions WHERE import_id = pg_temp.inst_id('applied')$$, '55000',
                     '⑯ 今の辞書の行は消せない', '%前の辞書と取り消した辞書%');
SELECT pg_temp.fails($$UPDATE institutions SET name_ja = '架空' WHERE import_id = pg_temp.inst_id('applied')$$, '42501',
                     '⑯ 辞書の行は変えられない');
COMMIT;

-- 次の辞書（ほかの人が取り込む）: 前の辞書を入れ替わり済みにしてから入れ替え、前の辞書の行を消す
BEGIN;
SELECT pg_temp.ctx('inst.b', '{}');
SELECT pg_temp.inst_import(1, 1, 0);
SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '1311234567', 'hospital');
SELECT pg_temp.fails($$UPDATE institution_imports SET status = 'applied' WHERE status = 'staged'$$, '23505',
                     '⑯ 今の辞書は 1 つだけ（前の辞書を入れ替わり済みにしてから入れ替える）');
SELECT pg_temp.fails($$UPDATE institution_imports SET status = 'discarded' WHERE status = 'applied'$$, '55000',
                     '⑯ 今の辞書は取り消せない（入れ替わり済みにだけできる）', '%applied から discarded%');
UPDATE institution_imports SET status = 'superseded' WHERE status = 'applied';
UPDATE institution_imports SET status = 'applied' WHERE status = 'staged';
SELECT pg_temp.ok((SELECT superseded_at IS NOT NULL FROM institution_imports WHERE id = pg_temp.inst_id('superseded'))
                  AND (SELECT staged_by = pg_temp.uid('inst.b') FROM institution_imports WHERE id = pg_temp.inst_id('applied')),
                  '⑯ 前の辞書は入れ替わり済み（日時が入る）、次の辞書が今の辞書');
DELETE FROM institutions WHERE import_id = pg_temp.inst_id('superseded');
SELECT pg_temp.ok((SELECT count(*) FROM institutions WHERE import_id = pg_temp.inst_id('superseded')) = 0
                  AND (SELECT count(*) FROM institutions WHERE import_id = pg_temp.inst_id('applied')) = 1,
                  '⑯ 前の辞書の行は消せる');
SELECT pg_temp.fails($$UPDATE institution_imports SET status = 'applied' WHERE status = 'superseded'$$, '55000',
                     '⑯ 入れ替わり済みの辞書は今の辞書に戻せない', '%superseded から applied%');
COMMIT;

-- 取り消し: 取り消した辞書は入れ替えられず、行は消せる（institution.manage がなければ消せない）
BEGIN;
SELECT pg_temp.ctx('inst.a', '{}');
SELECT pg_temp.inst_import(1, 0, 0);
SELECT pg_temp.inst_row(pg_temp.inst_id('staged'), '4711234567', 'clinic');
UPDATE institution_imports SET status = 'discarded' WHERE status = 'staged';
SELECT pg_temp.ok((SELECT decided_by = pg_temp.uid('inst.a') FROM institution_imports WHERE id = pg_temp.inst_id('discarded')),
                  '⑯ 取り消すと、取り消した人が入る');
SELECT pg_temp.fails($$UPDATE institution_imports SET status = 'applied' WHERE status = 'discarded'$$, '55000',
                     '⑯ 取り消した辞書は入れ替えられない', '%discarded から applied%');
SELECT pg_temp.ctx('site.a', '{}');
SELECT pg_temp.fails($$DELETE FROM institutions WHERE import_id = pg_temp.inst_id('discarded')$$, '42501',
                     '⑯ institution.manage がなければ辞書の行を消せない', '%institution.manage%');
SELECT pg_temp.ctx('inst.a', '{}');
DELETE FROM institutions WHERE import_id = pg_temp.inst_id('discarded');
SELECT pg_temp.ok((SELECT count(*) FROM institutions WHERE import_id = pg_temp.inst_id('discarded')) = 0, '⑯ 取り消した辞書の行は消せる');
SELECT pg_temp.fails($$DELETE FROM institution_imports$$, '42501', '⑯ 取り込みの記録は消せない');
SELECT pg_temp.ok((SELECT count(*) FROM institution_imports) = 3, '⑯ 取り込みの記録は 3 つとも残る');
COMMIT;
RESET ROLE;
-- 記録と行の守りはトリガにもある（所有者の権限でも、取り込みの記録は消せず、辞書の行は変えられず、辞書を空にできない）
SELECT pg_temp.fails($$DELETE FROM institution_imports$$, '42501', '⑯ 所有者でも取り込みの記録は消せない（トリガ）', '%追記のみ%');
SELECT pg_temp.fails($$UPDATE institutions SET name_ja = '架空'$$, '42501', '⑯ 所有者でも辞書の行は変えられない（トリガ）', '%追記のみ%');
SELECT pg_temp.fails($$TRUNCATE institutions$$, '42501', '⑯ 所有者でも辞書を空にできない（トリガ）', '%追記のみ%');

SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ctx('inst.a', '{}');
SELECT pg_temp.fails('SELECT count(*) FROM institutions', '42501', '⑯ 非盲検の接続は医療機関の辞書を読めない');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑰ 施設の削除（2026-12-18）: 準備中で、担当者の付与（取り消した付与・テスト用の役も）が一度もない施設だけ、試験の site.manage を
--    持つ人が画面で消せる。終了した試験では消せない。消した施設の施設番号と医療機関コードは次の施設に使える
-- ---------------------------------------------------------------------
-- 準備: 終了した試験 3 の準備中の施設（ふつうは追加できないため、トリガを止めて入れる）
SET session_replication_role = replica;
INSERT INTO study_sites (id, study_id, site_id, site_code, institution_code, name_ja, status_changed_by, created_by, updated_by)
VALUES (7777001, 3, 7777001, '91', 'S7777001', '架空終了試験病院', 1, 1, 1);
SET session_replication_role = origin;

SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{1}', 'system');
INSERT INTO roles (study_id, code, name_ja, permissions, site_scoped) VALUES (1, 'SITE_CRC_T', '架空 CRC（施設単位）', '{data.entry}', true);
COMMIT;
BEGIN;
SELECT pg_temp.ctx('site.a', '{1}');
INSERT INTO study_sites (study_id, site_code, institution_code, name_ja) VALUES
  (1, '91', '1319100001', '架空誤登録病院'), (1, '92', NULL, '架空取り消し付与病院'), (1, '93', NULL, '架空中止病院');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by)
SELECT pg_temp.uid('pi.c'), 1, pg_temp.site(1, '92'), id, pg_temp.uid('site.a') FROM roles WHERE code = 'SITE_PI';
UPDATE role_assignments SET revoked_at = now(), revoked_by = pg_temp.uid('site.a'), revoke_reason = '架空の取り消し'
 WHERE study_id = 1 AND site_id = pg_temp.site(1, '92');
UPDATE study_sites SET status = 'cancelled' WHERE id = pg_temp.ss(1, '93');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('site.a', '{1}', 'mcp');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '91')$$, '42501', '⑰ MCP からは施設を削除できない', '%画面で人が%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('site.b', '{1}');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '91')$$, '42501', '⑰ site.manage がなければ削除できない',
                     '%site.manage%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('site.a', '{3}');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = 7777001$$, '55000', '⑰ 終了した試験の施設は削除できない', '%closed%');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('site.a', '{1}');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '01')$$, '55000', '⑰ 登録中の施設は削除できない', '%準備中%');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '93')$$, '55000', '⑰ 中止した施設は削除できない（準備中に戻してから）',
                     '%準備中%');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '92')$$, '55000', '⑰ 取り消した付与があっても削除できない',
                     '%付与%');
DELETE FROM study_sites WHERE id = pg_temp.ss(1, '91');
SELECT pg_temp.ok(pg_temp.ss(1, '91') IS NULL, '⑰ 準備中で付与が一度もない施設は、site.manage を持つ人が画面で削除できる');
INSERT INTO study_sites (study_id, site_code, institution_code, name_ja) VALUES (1, '91', '1319100001', '架空正しい病院');
SELECT pg_temp.ok((SELECT name_ja FROM study_sites WHERE study_id = 1 AND site_code = '91' AND institution_code = '1319100001')
                  = '架空正しい病院', '⑰ 消した施設の施設番号と医療機関コードは次の施設に使える');
COMMIT;
RESET ROLE;
-- テスト用の役は UAT・開発でだけ作れる（環境の行は 06_subjects_test.sql が入れるため、ここでは取り消す）
BEGIN;
INSERT INTO edc_environment (env) VALUES ('uat');
SET LOCAL ROLE edc_app;
SELECT pg_temp.ctx('site.a', '{1}');
INSERT INTO role_assignments (user_id, study_id, site_id, role_id, granted_by, test)
SELECT pg_temp.uid('pi.c'), 1, pg_temp.site(1, '91'), id, pg_temp.uid('site.a'), true FROM roles WHERE code = 'SITE_CRC_T';
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '91')$$, '55000', '⑰ テスト用の役の付与があっても削除できない',
                     '%付与%');
ROLLBACK;
-- 守りはトリガにある（所有者の権限（edc_owner）でも、画面の site.manage を持つ人でも、準備中でない施設は消せない）
BEGIN;
SET LOCAL ROLE edc_owner;
SELECT pg_temp.ctx('site.a', '{1}');
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '01')$$, '55000', '⑰ 所有者でも登録中の施設は消せない（トリガ）',
                     '%準備中%');
-- DB からの削除の処理（13_archive.sql）の印は、その試験の施設だけを消せる（ほかの試験の印では消せない）
SELECT set_config('edc.purge_study', '3', true);
SELECT pg_temp.fails($$DELETE FROM study_sites WHERE id = pg_temp.ss(1, '01')$$, '55000', '⑰ ほかの試験の削除の処理の印では施設を消せない',
                     '%準備中%');
COMMIT;

\warn '結果: すべて合格'
