-- =====================================================================
-- 04_study_build_test.sql  試験定義の構築の DDL のテスト（DS-03 16 章 ①〜⑮）
--
-- 実行: 00〜03 の DDL と 03_identity_test.sql を適用したデータベース（run_tests.ps1 の edc_modules）に、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。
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

CREATE FUNCTION pg_temp.fails(p_sql text, p_state text, p_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = p_state THEN
      RAISE NOTICE 'OK  % （% %）', p_name, SQLSTATE, SQLERRM;
      RETURN;
    END IF;
    RAISE EXCEPTION 'NG  % : 期待 % だが % %', p_name, p_state, SQLSTATE, SQLERRM;
  END;
  RAISE EXCEPTION 'NG  % : エラーにならなかった', p_name;
END $$;

-- 利用者のログイン ID から ID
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
         set_config('app.mcp_plan_id', CASE p_channel WHEN 'mcp' THEN 'pln_' || repeat('7', 26) ELSE '' END, true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true);
$$;

-- 下書きなどの版を作り、ID を返す
CREATE FUNCTION pg_temp.ver(p_study bigint, p_seq integer, p_based_on bigint, p_kind text DEFAULT 'draft',
                            p_oid text DEFAULT NULL, p_label text DEFAULT NULL) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  v_id bigint;
BEGIN
  INSERT INTO study_versions (study_id, kind, seq, version_label, based_on_id, spec_version, spec_yaml, spec_json,
                              yaml_sha256, json_sha256, change_reason)
  VALUES (p_study, p_kind, p_seq, p_label, p_based_on, '0.1', 'study: {oid: ' || coalesce(p_oid, 'EX-00' || p_study) || '}',
          jsonb_build_object('study', jsonb_build_object('oid', coalesce(p_oid, 'EX-00' || p_study))),
          sha256(convert_to('y' || p_kind || p_seq, 'UTF8')), sha256(convert_to('j' || p_kind || p_seq, 'UTF8')),
          '架空の変更理由 ' || p_seq)
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- 要素を作る（内容の文字列のハッシュ。削除の印は p_removed）
CREATE FUNCTION pg_temp.el(p_study bigint, p_ver bigint, p_key text, p_content text, p_origin text DEFAULT NULL,
                           p_removed boolean DEFAULT false) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO spec_elements (study_id, version_id, element_key, element_kind, content_sha256, removed, declared_origin)
  VALUES (p_study, p_ver, p_key, split_part(p_key, ':', 1),
          CASE WHEN p_removed THEN sha256(convert_to('removed:' || p_key, 'UTF8')) ELSE sha256(convert_to(p_content, 'UTF8')) END,
          p_removed, p_origin);
$$;

-- 承認のレビューを作る（改訂の未レビューの要素すべて）。レビュー ID を返す
CREATE FUNCTION pg_temp.approve(p_study bigint, p_ver bigint) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  rid bigint;
BEGIN
  INSERT INTO spec_reviews (study_id, version_id, result) VALUES (p_study, p_ver, 'approved') RETURNING id INTO rid;
  INSERT INTO spec_review_items (study_id, review_id, element_key, content_sha256)
  SELECT s.study_id, rid, s.element_key, e.content_sha256
    FROM spec_element_review_status s
    JOIN spec_elements e USING (study_id, version_id, element_key)
   WHERE s.study_id = p_study AND s.version_id = p_ver AND s.needs_review;
  RETURN rid;
END $$;

-- 差し戻しのレビューを作る（指定した要素）。レビュー ID を返す。次の改訂は呼んだ側が同じトランザクションで作る
CREATE FUNCTION pg_temp.reject(p_study bigint, p_ver bigint, p_keys text[], p_comment text DEFAULT '不要なので差し戻します')
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  rid bigint;
BEGIN
  INSERT INTO spec_reviews (study_id, version_id, result, comment) VALUES (p_study, p_ver, 'rejected', p_comment) RETURNING id INTO rid;
  INSERT INTO spec_review_items (study_id, review_id, element_key, content_sha256)
  SELECT e.study_id, rid, e.element_key, e.content_sha256
    FROM spec_elements e WHERE e.study_id = p_study AND e.version_id = p_ver AND e.element_key = ANY (p_keys);
  RETURN rid;
END $$;

-- 改訂の要素の状態
CREATE FUNCTION pg_temp.st(p_ver bigint, p_key text) RETURNS spec_element_review_status
LANGUAGE sql STABLE AS $$ SELECT * FROM spec_element_review_status WHERE version_id = p_ver AND element_key = p_key $$;
CREATE FUNCTION pg_temp.pending(p_ver bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$ SELECT count(*) FROM spec_element_review_status WHERE version_id = p_ver AND needs_review $$;

-- 版の ID を覚える表（テストの中だけ）
CREATE TEMP TABLE v (name text PRIMARY KEY, id bigint);
GRANT SELECT, INSERT ON v TO edc_app;

-- ---------------------------------------------------------------------
-- 準備: 利用者 A（構築）、B（レビュー）、C（構築）。試験 1・2（準備中）、3（終了）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx('system', '{1,2,3}', 'system');
INSERT INTO users (login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
SELECT l, l || '@example.invalid', '架空 ' || l, 'active', '$2a$12$fictional', now(), now(), now(), 1, 'staff_directory'
  FROM unnest(ARRAY['build.a', 'review.b', 'build.c']) AS l;
INSERT INTO studies (id, oid, name_ja, regulatory_category, blinding, retention_years, status) VALUES
  (1, 'EX-001', '架空試験 1', 'gcp', 'double', 15, 'setup'),
  (2, 'EX-002', '架空試験 2', 'non_gcp', 'open', 10, 'setup'),
  (3, 'EX-003', '架空試験 3', 'gcp', 'open', 10, 'closed');
SELECT pg_temp.ok(edc_create_study_partitions(1) + edc_create_study_partitions(2) + edc_create_study_partitions(3) >= 3,
                  '準備 試験の区画（spec_elements を含む）を作れる');
SELECT pg_temp.ok(to_regclass('spec_elements_s1') IS NOT NULL, '準備 spec_elements に試験 1 の区画がある');
COMMIT;

-- ---------------------------------------------------------------------
-- ① ③ ⑥ 改訂 1（A が MCP で）。記録者・経路は DB が入れる。MCP の要素は AI 支援
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'mcp');
INSERT INTO v VALUES ('r1', pg_temp.ver(1, 1, NULL));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r1'), 'study', 's1');
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r1'), 'codelist:CL.NY', 'cl1');
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r1'), 'form:AE', 'f1', 'ai');
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r1'), 'item:AE.AETERM', 'i1', 'ai');
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r1'), 'check:EC.AE.001', 'c1', 'human');
SELECT pg_temp.ok((SELECT created_by = pg_temp.uid('build.a') AND channel = 'mcp' AND origin = 'ai_assisted'
                          AND mcp_plan_id = 'pln_' || repeat('7', 26)
                     FROM study_versions WHERE id = (SELECT id FROM v WHERE name = 'r1')),
                  '③ 記録者・経路・plan ID はセッションの文脈から入る');
SELECT pg_temp.ok(pg_temp.pending((SELECT id FROM v WHERE name = 'r1')) = 5,
                  '⑥ MCP の改訂では origin: human の要素も含めて 5 要素すべてが未レビュー');
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r1'), 'check:EC.AE.001')).unreviewed_authors
                  = ARRAY[pg_temp.uid('build.a')], '⑥ 未レビューの変更者は A');
COMMIT;

-- ③ 記録者・経路を指定しても、文脈の値で上書きされる（確かめたら取り消す）
BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
INSERT INTO study_versions (study_id, kind, seq, based_on_id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256,
                            change_reason, created_by, channel, origin, request_id)
VALUES (1, 'draft', 2, (SELECT id FROM v WHERE name = 'r1'), '0.1', 'x', '{"study":{"oid":"EX-001"}}', sha256('a'), sha256('b'),
        '変更理由です', 1, 'mcp', 'ai_assisted', 'req_' || repeat('9', 26));
SELECT pg_temp.ok((SELECT created_by = pg_temp.uid('build.c') AND channel = 'web' AND origin = 'human' AND mcp_plan_id IS NULL
                     FROM study_versions WHERE study_id = 1 AND kind = 'draft' AND seq = 2),
                  '③ 記録者・経路を指定しても文脈の値で上書きされる');
ROLLBACK;

BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
SELECT pg_temp.fails($$SELECT pg_temp.ver(1, 1, NULL)$$, '23505', '② 同じ改訂番号は作れない（楽観ロック）');
SELECT pg_temp.fails(format($$SELECT pg_temp.ver(1, 3, %s)$$, (SELECT id FROM v WHERE name = 'r1')), '23514',
                     '② 改訂番号を飛ばせない');
SELECT pg_temp.fails($$SELECT pg_temp.ver(1, 2, NULL)$$, '23514', '② 改訂 2 以降はもとの改訂が必要');
SELECT pg_temp.fails(format($$SELECT pg_temp.ver(1, 2, %s, 'draft', 'EX-999')$$, (SELECT id FROM v WHERE name = 'r1')), '23514',
                     '④ spec の study.oid が試験と違えば作れない');
SELECT pg_temp.fails(format($$SELECT pg_temp.ver(1, 1, %s, 'published', NULL, 'v1.0')$$, (SELECT id FROM v WHERE name = 'r1')),
                     '23514', '版のつながり 公開版は下書きから直接は作れない');
SELECT pg_temp.fails($$SELECT pg_temp.ver(1, 1, NULL, 'published')$$, '23514', '版のつながり 公開版には版名が必要');
SELECT pg_temp.fails($$UPDATE study_versions SET change_reason = '書き換えます' WHERE study_id = 1$$, '42501', '① 版は変更できない');
SELECT pg_temp.fails($$DELETE FROM study_versions WHERE study_id = 1$$, '42501', '① 版は削除できない');
SELECT pg_temp.fails($$DELETE FROM spec_elements WHERE study_id = 1$$, '42501', '① 要素は削除できない');
SELECT pg_temp.fails($$UPDATE spec_elements SET ai_assisted = false WHERE study_id = 1$$, '42501', '① 要素の AI 支援の印は変えられない');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('build.c', '{3}', 'web');
SELECT pg_temp.fails($$SELECT pg_temp.ver(3, 1, NULL)$$, '55000', '④ 終了した試験には下書きを作れない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ ⑩ ⑪ レビュー
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'mcp');
SELECT pg_temp.fails(format($$INSERT INTO spec_reviews (study_id, version_id, result) VALUES (1, %s, 'approved')$$,
                            (SELECT id FROM v WHERE name = 'r1')), '23514', '⑨ MCP（AI）ではレビューを記録できない');
COMMIT;

-- 変更した人もレビューできる（2026-12-12 のユーザーの決定。DS-03 8.3）。ここでは確かめた後に取り消し、以降は別の人が承認する
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'web');
SELECT pg_temp.approve(1, (SELECT id FROM v WHERE name = 'r1'));
SET CONSTRAINTS spec_reviews_check IMMEDIATE;
SELECT pg_temp.ok((SELECT reviewer_id = pg_temp.uid('build.a') FROM spec_reviews
                    WHERE study_id = 1 AND version_id = (SELECT id FROM v WHERE name = 'r1') AND result = 'approved'),
                  '⑩ 自分が変更した要素もレビューできる（変更した人は unreviewed_authors に残る）');
ROLLBACK;

BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails(format($$INSERT INTO spec_reviews (study_id, version_id, result) VALUES (1, %s, 'rejected')$$,
                            (SELECT id FROM v WHERE name = 'r1')), '23514', '⑨ 差し戻しには理由（5 文字以上）が必要');
SELECT pg_temp.fails(format($$INSERT INTO spec_reviews (study_id, version_id, result, comment) VALUES (1, %s, 'changes_requested', '直してください')$$,
                            (SELECT id FROM v WHERE name = 'r1')), '23514', '⑨ 結果は承認か差し戻しだけ（直してほしいの差し戻しはやめた）');
COMMIT;

-- 承認は要素ごと（2026-12-12 に DS-03 決定 1 を変えた）。一部の要素だけを承認でき、要素のない承認はコミットの時点で拒否される
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
DO $d$
DECLARE rid bigint;
BEGIN
  INSERT INTO spec_reviews (study_id, version_id, result) VALUES (1, (SELECT id FROM v WHERE name = 'r1'), 'approved') RETURNING id INTO rid;
  INSERT INTO spec_review_items (study_id, review_id, element_key, content_sha256)
  SELECT 1, rid, element_key, content_sha256 FROM spec_elements WHERE version_id = (SELECT id FROM v WHERE name = 'r1') AND element_key = 'study';
  SET CONSTRAINTS spec_reviews_check IMMEDIATE;
END $d$;
SELECT pg_temp.ok(pg_temp.pending((SELECT id FROM v WHERE name = 'r1')) = 4, '⑪ 一部の要素だけを承認できる（改訂 1 の未レビューは 4 に）');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails(format($q$DO $d$
  BEGIN
    INSERT INTO spec_reviews (study_id, version_id, result) VALUES (1, %1$s, 'approved');
    SET CONSTRAINTS spec_reviews_check IMMEDIATE;
  END $d$ $q$, (SELECT id FROM v WHERE name = 'r1')), '23514', '⑪ 要素のない承認は記録できない');
ROLLBACK;

BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.approve(1, (SELECT id FROM v WHERE name = 'r1'));
COMMIT;
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.ok(pg_temp.pending((SELECT id FROM v WHERE name = 'r1')) = 0, '⑪ B が承認すると改訂 1 の未レビューは 0');
SELECT pg_temp.ok((SELECT reviewer_id = pg_temp.uid('review.b') AND channel = 'web' FROM spec_reviews
                    WHERE version_id = (SELECT id FROM v WHERE name = 'r1')), '⑨ レビュー者は文脈から入る');
SELECT pg_temp.fails($$DELETE FROM spec_reviews$$, '42501', '⑨ レビューは削除できない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ ⑦ ⑧ 改訂 2〜6
-- ---------------------------------------------------------------------
-- 改訂 2（C が画面で）: 内容が同じ要素は引き継ぎ、レビュー済みの要素を人が直したら AI 支援でない
BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
INSERT INTO v VALUES ('r2', pg_temp.ver(1, 2, (SELECT id FROM v WHERE name = 'r1')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r2'), 'study', 's1');
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r2'), 'codelist:CL.NY', NULL, NULL, true);      -- 削除
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r2'), 'codelist:CL.SEX', 'cl2');                -- 追加
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r2'), 'form:AE', 'f1', 'ai');
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r2'), 'item:AE.AETERM', 'i2', 'ai');           -- 変更（ai）
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r2'), 'check:EC.AE.001', 'c2', 'human');       -- 変更（人）
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'form:AE')).ai_assisted
                  AND (pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'form:AE')).changed_by = pg_temp.uid('build.a')
                  AND NOT (pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'form:AE')).needs_review,
                  '⑤ 内容が同じ要素は AI 支援・変更者を引き継ぎ、レビュー済みも引き継ぐ');
SELECT pg_temp.ok(NOT (pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'check:EC.AE.001')).ai_assisted,
                  '⑤ レビュー済みの要素を人が画面で直したら AI 支援でない');
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'item:AE.AETERM')).needs_review
                  AND (pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'item:AE.AETERM')).unreviewed_authors = ARRAY[pg_temp.uid('build.c')],
                  '⑤ origin: ai の要素を変えたら、画面でも未レビュー（変更者は C）');
SELECT pg_temp.ok(NOT (pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'codelist:CL.NY')).ai_assisted
                  AND (pg_temp.st((SELECT id FROM v WHERE name = 'r2'), 'codelist:CL.NY')).removed,
                  '⑤ 人が画面で削除した要素は削除の印として残る');
SELECT pg_temp.fails(format($$SELECT pg_temp.el(1, %s, 'event:SCR', 'x', 'ai')$$, (SELECT id FROM v WHERE name = 'r2')),
                     '23514', '⑤ origin を申告できるのはフォーム・項目・チェックだけ');
SELECT pg_temp.fails(format($$INSERT INTO spec_elements (study_id, version_id, element_key, element_kind, content_sha256, removed)
                              VALUES (1, %s, 'event:V1', 'event', sha256('x'), true)$$, (SELECT id FROM v WHERE name = 'r2')),
                     '23514', '⑤ 削除の印のハッシュは決まった値');
SELECT pg_temp.ok(pg_temp.pending((SELECT id FROM v WHERE name = 'r2')) = 1, '⑤ 改訂 2 の未レビューは 1（AE.AETERM）');
COMMIT;

-- 改訂 3（A が MCP で）: study を変更
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'mcp');
INSERT INTO v VALUES ('r3', pg_temp.ver(1, 3, (SELECT id FROM v WHERE name = 'r2')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r3'), k, c, o, rm)
  FROM (VALUES ('study', 's2', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl2', NULL, false),
               ('form:AE', 'f1', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false))
       AS t(k, c, o, rm);
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r3'), 'study')).needs_review, '⑥ MCP で変えた study は未レビュー');
COMMIT;

-- 改訂 4（C が画面で）: 未レビューの AI 支援の study を人が直しても AI 支援のまま（変更者は A と C）
BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
INSERT INTO v VALUES ('r4', pg_temp.ver(1, 4, (SELECT id FROM v WHERE name = 'r3')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r4'), k, c, o, rm)
  FROM (VALUES ('study', 's3', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl2', NULL, false),
               ('form:AE', 'f1', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false))
       AS t(k, c, o, rm);
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r4'), 'study')).needs_review
                  AND (pg_temp.st((SELECT id FROM v WHERE name = 'r4'), 'study')).unreviewed_authors
                      = (SELECT array_agg(x ORDER BY x) FROM unnest(ARRAY[pg_temp.uid('build.a'), pg_temp.uid('build.c')]) x),
                  '⑦ 未レビューの AI 支援は画面で直しても引き継ぎ、変更者は A と C');
COMMIT;

-- ⑧ origin: ai を外せない
BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
INSERT INTO v VALUES ('r5', pg_temp.ver(1, 5, (SELECT id FROM v WHERE name = 'r4')));
SELECT pg_temp.fails(format($$SELECT pg_temp.el(1, %s, 'item:AE.AETERM', 'i3', 'human')$$, (SELECT id FROM v WHERE name = 'r5')),
                     '23514', '⑧ origin: ai を human に戻せない');
SELECT pg_temp.fails(format($$SELECT pg_temp.el(1, %s, 'item:AE.AETERM', 'i3', NULL)$$, (SELECT id FROM v WHERE name = 'r5')),
                     '23514', '⑧ origin: ai を省略しても外せない');
ROLLBACK;

-- ⑩ 改訂 4 は変更した A も C もレビューできる（2026-12-12 のユーザーの決定）。確かめた後に取り消し、B が承認する
BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
SELECT pg_temp.approve(1, (SELECT id FROM v WHERE name = 'r4'));
SET CONSTRAINTS spec_reviews_check IMMEDIATE;
SELECT pg_temp.ok(true, '⑩ C は自分が直した要素もレビューできる');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'web');
SELECT pg_temp.approve(1, (SELECT id FROM v WHERE name = 'r4'));
SET CONSTRAINTS spec_reviews_check IMMEDIATE;
SELECT pg_temp.ok(true, '⑩ A は MCP で変えた要素もレビューできる（その後 C が直していても）');
ROLLBACK;
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.approve(1, (SELECT id FROM v WHERE name = 'r4'));
COMMIT;

-- ⑪ 改訂 5（A が MCP で）: study を改訂 1 のレビュー済みの内容に戻すと、レビュー済み
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'mcp');
INSERT INTO v VALUES ('r5', pg_temp.ver(1, 5, (SELECT id FROM v WHERE name = 'r4')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r5'), k, c, o, rm)
  FROM (VALUES ('study', 's1', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl2', NULL, false),
               ('form:AE', 'f1', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false))
       AS t(k, c, o, rm);
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r5'), 'study')).ai_assisted
                  AND pg_temp.pending((SELECT id FROM v WHERE name = 'r5')) = 0,
                  '⑪ レビュー済みの内容に戻した要素はレビュー済み（改訂 5 の未レビューは 0）');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑮ 差し戻し（DS-03 決定 13）と、人が前の内容に戻した要素（8.1）
-- ---------------------------------------------------------------------
-- 改訂 6（A が MCP で）: チェックの追加、人が作ったコードリストの変更、フォームの変更。3 つとも未レビュー
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'mcp');
INSERT INTO v VALUES ('r6', pg_temp.ver(1, 6, (SELECT id FROM v WHERE name = 'r5')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r6'), k, c, o, rm)
  FROM (VALUES ('study', 's1', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl3', NULL, false),
               ('form:AE', 'f2', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false),
               ('check:EC.AE.002', 'c3', NULL, false))
       AS t(k, c, o, rm);
SELECT pg_temp.ok(pg_temp.pending((SELECT id FROM v WHERE name = 'r6')) = 3, '⑮ 準備 改訂 6 の未レビューは 3');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails(format($$SELECT pg_temp.reject(1, %s, ARRAY['item:AE.AETERM'])$$, (SELECT id FROM v WHERE name = 'r6')),
                     '23514', '⑮ 承認済みの内容は差し戻せない');
ROLLBACK;

BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails(format($q$DO $d$
  BEGIN
    PERFORM pg_temp.reject(1, %1$s, ARRAY['check:EC.AE.002']);
    SET CONSTRAINTS spec_reviews_check IMMEDIATE;
  END $d$ $q$, (SELECT id FROM v WHERE name = 'r6')), '23514', '⑮ 差し戻しは次の改訂といっしょでないと記録できない');
ROLLBACK;

BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails(format($q$DO $d$
  DECLARE nv bigint;
  BEGIN
    PERFORM pg_temp.reject(1, %1$s, ARRAY['check:EC.AE.002']);
    nv := pg_temp.ver(1, 7, %1$s);
    PERFORM pg_temp.el(1, nv, k, c, o, rm)
       FROM (VALUES ('study', 's1', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl3', NULL, false),
                    ('form:AE', 'f2', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false),
                    ('check:EC.AE.002', 'c3', NULL, false)) AS t(k, c, o, rm);
    SET CONSTRAINTS spec_reviews_check IMMEDIATE;
  END $d$ $q$, (SELECT id FROM v WHERE name = 'r6')), '23514', '⑮ 差し戻した内容が次の改訂に残っていれば記録できない');
ROLLBACK;

-- B がチェックとコードリストを差し戻し、同じトランザクションで「前」に戻した改訂 7 を作る（チェックは消し、コードリストは人の内容に）
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.reject(1, (SELECT id FROM v WHERE name = 'r6'), ARRAY['check:EC.AE.002', 'codelist:CL.SEX']);
INSERT INTO v VALUES ('r7', pg_temp.ver(1, 7, (SELECT id FROM v WHERE name = 'r6')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r7'), k, c, o, rm)
  FROM (VALUES ('study', 's1', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl2', NULL, false),
               ('form:AE', 'f2', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false),
               ('check:EC.AE.002', NULL, NULL, true))
       AS t(k, c, o, rm);
SET CONSTRAINTS spec_reviews_check IMMEDIATE;
SELECT pg_temp.ok(NOT (pg_temp.st((SELECT id FROM v WHERE name = 'r7'), 'check:EC.AE.002')).ai_assisted
                  AND (pg_temp.st((SELECT id FROM v WHERE name = 'r7'), 'check:EC.AE.002')).removed,
                  '⑮ 差し戻して消した要素（削除の印）は AI 支援でない');
SELECT pg_temp.ok(NOT (pg_temp.st((SELECT id FROM v WHERE name = 'r7'), 'codelist:CL.SEX')).ai_assisted,
                  '⑮ 差し戻して前の内容に戻した要素は AI 支援でない');
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r7'), 'form:AE')).needs_review
                  AND pg_temp.pending((SELECT id FROM v WHERE name = 'r7')) = 1,
                  '⑮ 差し戻さなかった要素は未レビューのまま（改訂 7 の未レビューは 1）');
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r6'), 'check:EC.AE.002')).needs_review,
                  '⑮ 差し戻した改訂 6 では、差し戻した内容は承認されていない（needs_review のまま）');
COMMIT;

-- 改訂 6 は改訂 7 ができて最新でない。改訂 6 で未レビューのフォームも、差し戻しの行を入れる時点で断る
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails(format($$SELECT pg_temp.reject(1, %s, ARRAY['form:AE'])$$, (SELECT id FROM v WHERE name = 'r6')),
                     '23514', '⑮ 差し戻せるのは最新の下書きの改訂だけ');
ROLLBACK;

-- 改訂 8（A が MCP で）: コードリストをまた変える。改訂 9（C が画面で）: 前に人が作った内容（cl2）に戻すと AI 支援でない
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'mcp');
INSERT INTO v VALUES ('r8', pg_temp.ver(1, 8, (SELECT id FROM v WHERE name = 'r7')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r8'), k, c, o, rm)
  FROM (VALUES ('study', 's1', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl4', NULL, false),
               ('form:AE', 'f2', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false),
               ('check:EC.AE.002', 'c3', NULL, false))
       AS t(k, c, o, rm);
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r8'), 'check:EC.AE.002')).needs_review,
                  '⑮ 差し戻した内容を AI がまた入れると未レビュー');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('build.c', '{1}', 'web');
INSERT INTO v VALUES ('r9', pg_temp.ver(1, 9, (SELECT id FROM v WHERE name = 'r8')));
SELECT pg_temp.el(1, (SELECT id FROM v WHERE name = 'r9'), k, c, o, rm)
  FROM (VALUES ('study', 's1', NULL, false), ('codelist:CL.NY', NULL, NULL, true), ('codelist:CL.SEX', 'cl2', NULL, false),
               ('form:AE', 'f2', 'ai', false), ('item:AE.AETERM', 'i2', 'ai', false), ('check:EC.AE.001', 'c2', 'human', false),
               ('check:EC.AE.002', 'c3x', NULL, false))
       AS t(k, c, o, rm);
SELECT pg_temp.ok(NOT (pg_temp.st((SELECT id FROM v WHERE name = 'r9'), 'codelist:CL.SEX')).ai_assisted,
                  '8.1 未レビューの AI の変更を、人が前に作った内容に戻すと AI 支援でない');
SELECT pg_temp.ok((pg_temp.st((SELECT id FROM v WHERE name = 'r9'), 'check:EC.AE.002')).needs_review,
                  '⑮ 差し戻しは差し戻した改訂の次だけに効く（AI が入れ直した内容を人が直しても未レビュー）');
COMMIT;

-- 版のつながり: UAT 版は下書きから、公開版は UAT 版から
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'web');
INSERT INTO v VALUES ('u1', pg_temp.ver(1, 1, (SELECT id FROM v WHERE name = 'r5'), 'uat'));
INSERT INTO v VALUES ('p1', pg_temp.ver(1, 1, (SELECT id FROM v WHERE name = 'u1'), 'published', NULL, 'v1.0'));
SELECT pg_temp.ok(true, '版のつながり 下書き → UAT 版 → 公開版を作れる');
SELECT pg_temp.fails(format($$INSERT INTO spec_reviews (study_id, version_id, result) VALUES (1, %s, 'approved')$$,
                            (SELECT id FROM v WHERE name = 'u1')), '23514', '⑨ レビューできるのは下書きだけ');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑫ プロトコル原本
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'web');
INSERT INTO protocol_documents (study_id, doc_kind, protocol_version, file_name, content_type, byte_size, sha256, storage_key)
VALUES (1, 'protocol', '1.0', 'protocol_EX-001_v1.0_fictional.pdf', 'application/pdf', 12345, sha256('p1'), 'protocols/1/a');
SELECT pg_temp.ok((SELECT uploaded_by = pg_temp.uid('build.a') AND scan_status = 'pending' FROM protocol_documents
                    WHERE storage_key = 'protocols/1/a'), '⑫ 登録者は文脈から入り、検査待ちで始まる');
SELECT pg_temp.fails($$INSERT INTO protocol_documents (study_id, doc_kind, protocol_version, file_name, content_type, byte_size, sha256, storage_key)
                       VALUES (1, 'protocol', '1.0', 'dup.pdf', 'application/pdf', 1, sha256('p2'), 'protocols/1/b')$$, '23505',
                     '⑫ 同じ版・種類・形式の有効な原本は 1 つ');
SELECT pg_temp.fails($$INSERT INTO protocol_documents (study_id, doc_kind, protocol_version, file_name, content_type, byte_size, sha256, storage_key)
                       VALUES (1, 'protocol', '2.0', 'x.exe', 'application/octet-stream', 1, sha256('p3'), 'protocols/1/c')$$, '23514',
                     '⑫ Word・PDF 以外は登録できない');
SELECT pg_temp.fails($$UPDATE protocol_documents SET file_name = 'renamed.pdf'$$, '42501', '⑫ 取り下げ・検査結果以外の列は変えられない');
UPDATE protocol_documents SET scan_status = 'clean' WHERE storage_key = 'protocols/1/a';
SELECT pg_temp.fails($$UPDATE protocol_documents SET scan_status = 'infected' WHERE storage_key = 'protocols/1/a'$$, '55000',
                     '⑫ 検査結果は 1 回だけ');
SELECT pg_temp.fails($$UPDATE protocol_documents SET withdrawn_at = now() WHERE storage_key = 'protocols/1/a'$$, '23514',
                     '⑫ 取り下げには理由が必要');
UPDATE protocol_documents SET withdraw_reason = '誤った版を登録したため' WHERE storage_key = 'protocols/1/a';
SELECT pg_temp.ok((SELECT withdrawn_by = pg_temp.uid('build.a') FROM protocol_documents WHERE storage_key = 'protocols/1/a'),
                  '⑫ 取り下げた人は文脈から入る');
SELECT pg_temp.fails($$UPDATE protocol_documents SET withdrawn_at = NULL, withdraw_reason = NULL, withdrawn_by = NULL
                       WHERE storage_key = 'protocols/1/a'$$, '55000', '⑫ 取り下げは取り消せない');
INSERT INTO protocol_documents (study_id, doc_kind, protocol_version, file_name, content_type, byte_size, sha256, storage_key)
VALUES (1, 'protocol', '1.0', 'protocol_EX-001_v1.0_fictional_r.pdf', 'application/pdf', 12346, sha256('p4'), 'protocols/1/d');
SELECT pg_temp.ok(true, '⑫ 取り下げた後は同じ版を登録し直せる');
SELECT pg_temp.fails($$DELETE FROM protocol_documents$$, '42501', '⑫ 原本の記録は削除できない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑬ CRF ライブラリ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'web');
INSERT INTO library_forms (form_oid, version, name_ja, content_json, content_sha256, source_version_id)
VALUES ('AE', 1, '有害事象', '{"form": {"oid": "AE"}, "codelists": [], "edit_checks": []}', sha256('lib-ae-1'),
        (SELECT id FROM v WHERE name = 'p1'));
SELECT pg_temp.fails($$INSERT INTO library_forms (form_oid, version, name_ja, content_json, content_sha256)
                       VALUES ('CM', 1, '併用薬', '{"form": {"oid": "AE"}}', sha256('x'))$$, '23514', '⑬ 内容のフォーム OID が一致すること');
SELECT pg_temp.fails($$INSERT INTO library_forms (form_oid, version, name_ja, content_json, content_sha256)
                       VALUES ('CM', 1, '併用薬', '{"form": {"oid": "CM", "origin": "ai"}}', sha256('x'))$$, '23514',
                     '⑬ origin は外して登録する');
SELECT pg_temp.fails($$UPDATE library_forms SET status = 'approved' WHERE form_oid = 'AE'$$, '42501', '⑬ 登録した人は承認できない');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
SELECT pg_temp.fails($$UPDATE library_forms SET status = 'rejected' WHERE form_oid = 'AE'$$, '23514', '⑬ 却下には理由が必要');
COMMIT;
BEGIN;
SELECT pg_temp.ctx('build.a', '{1}', 'web');
SELECT pg_temp.fails($$UPDATE library_forms SET content_json = '{"form": {"oid": "AE", "x": 1}}' WHERE form_oid = 'AE'$$, '42501',
                     '⑬ 内容は変えられない');
COMMIT;

BEGIN;
SELECT pg_temp.ctx('review.b', '{1}', 'web');
UPDATE library_forms SET status = 'approved' WHERE form_oid = 'AE' AND version = 1;
SELECT pg_temp.ok((SELECT decided_by = pg_temp.uid('review.b') AND decided_at IS NOT NULL FROM library_forms WHERE form_oid = 'AE'),
                  '⑬ 別の人が承認できる（承認者は文脈から入る）');
SELECT pg_temp.fails($$UPDATE library_forms SET status = 'draft' WHERE form_oid = 'AE'$$, '55000', '⑬ 承認済みを下書きに戻せない');
SELECT pg_temp.fails($$UPDATE library_forms SET status = 'retired' WHERE form_oid = 'AE'$$, '23514', '⑬ 使用終了には理由が必要');
UPDATE library_forms SET status = 'retired', retire_reason = '新しい版に置き換えたため' WHERE form_oid = 'AE';
SELECT pg_temp.ok((SELECT retired_by = pg_temp.uid('review.b') FROM library_forms WHERE form_oid = 'AE'), '⑬ 承認済みを使用終了にできる');
SELECT pg_temp.fails($$DELETE FROM library_forms$$, '42501', '⑬ ライブラリは削除できない');
COMMIT;

-- ---------------------------------------------------------------------
-- 要素のキーの形（フォーム OID に _ を含められる。2026-12-05、Rails の実装で見つけた誤りを直した）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('build.c', '{2}', 'web');
INSERT INTO v VALUES ('k1', pg_temp.ver(2, 1, NULL));
SELECT pg_temp.el(2, (SELECT id FROM v WHERE name = 'k1'), 'form:AE_X', 'fx', 'human');
SELECT pg_temp.el(2, (SELECT id FROM v WHERE name = 'k1'), 'item:AE_X.AE_TERM', 'ix', 'human');
SELECT pg_temp.ok((SELECT count(*) FROM spec_elements WHERE study_id = 2) = 2,
                  'キー フォーム OID・項目 OID に _ を含むキーを記録できる');
SELECT pg_temp.fails(format($$SELECT pg_temp.el(2, %s, 'item:ae.AETERM', 'iy')$$, (SELECT id FROM v WHERE name = 'k1')),
                     '23514', 'キー 小文字の OID は記録できない');
SELECT pg_temp.fails(format($$SELECT pg_temp.el(2, %s, 'check:%s', 'cy')$$, (SELECT id FROM v WHERE name = 'k1'), repeat('A', 41)),
                     '23514', 'キー 41 文字の OID は記録できない');
DO $$
BEGIN
  INSERT INTO library_forms (form_oid, version, name_ja, content_json, content_sha256)
  VALUES ('AE_X', 1, '架空', '{"form": {"oid": "AE_X"}, "codelists": [], "edit_checks": []}', sha256('lib-aex'));
  RAISE EXCEPTION 'ok' USING ERRCODE = 'P0001';   -- 記録できたことを確かめて取り消す（⑭ の件数を変えない）
EXCEPTION WHEN raise_exception THEN
  RAISE NOTICE 'OK  キー ライブラリのフォーム OID に _ を含められる';
END $$;
COMMIT;

-- ---------------------------------------------------------------------
-- ⑭ 他の試験の版・要素は見えない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx('build.c', '{2}', 'web');
SELECT pg_temp.ok((SELECT count(*) FROM study_versions WHERE study_id = 1) = 0
                  AND (SELECT count(*) FROM spec_elements WHERE study_id = 1) = 0
                  AND (SELECT count(*) FROM spec_reviews WHERE study_id = 1) = 0
                  AND (SELECT count(*) FROM protocol_documents WHERE study_id = 1) = 0,
                  '⑭ スコープ外の試験の版・要素・レビュー・原本は見えない');
SELECT pg_temp.fails($$SELECT pg_temp.ver(1, 6, NULL)$$, '42501', '⑭ スコープ外の試験に版を作れない');
SELECT pg_temp.ok((SELECT count(*) FROM library_forms) = 1, '⑭ ライブラリは試験に属さず見える');
COMMIT;
RESET ROLE;

SET ROLE edc_unblinded;
SELECT pg_temp.fails('SELECT count(*) FROM study_versions', '42501', '⑭ 非盲検の接続は試験定義の表を読めない');
RESET ROLE;

\warn '結果: すべて合格'
