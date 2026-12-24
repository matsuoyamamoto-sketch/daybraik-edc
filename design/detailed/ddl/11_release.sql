-- =====================================================================
-- 11_release.sql  UAT 展開・公開・移行（DS-11）
--
-- 実行: 10_signatures.sql の後に、edc_migrator で接続し SET ROLE edc_owner の下で。
-- 対象: PostgreSQL 17
-- UAT 版・公開版・パッケージ・取り込み・承認・移行の記録は関数（SECURITY DEFINER）だけが書く。アプリには読み取りと関数の実行を与える。
-- 環境: UAT 展開・パッケージの作成・送付・結果の記録は本番以外（UAT・開発）、取り込み・承認・却下・移行は本番だけ。
--   本番の結果は、本番が署名した「結果の知らせ」を UAT のシステムが確かめて自動で記録する（2026-12-13 のユーザーの選択。決定 10 を変更）。
--   届かないときだけ、UAT の画面で人が記録する。本番は結果の知らせの送付を記録する（release_result_sent）。
--   開発環境は UAT と同じく最新の UAT 版で入力するため、本番の側の処理（公開版への付け替え）は行わない。
-- 順序付け: UAT 展開と承認は試験のアドバイザリロック 'edc.lock.<試験>' を排他で取る（DS-10 6.2 と同じ。データの書き込みは共有）。
-- エラーの SQLSTATE: 23514 = 規則違反（入力の形・内容）、42501 = 権限・経路・環境・職務分離・再認証、55000 = 状態が合わない
--   メッセージの先頭が DS-11 15 章のコード（RELEASE_PRECONDITION など）。画面・MCP はこれで文言とエラーコードを選ぶ。
-- =====================================================================
\set ON_ERROR_STOP on
SET ROLE edc_owner;
SET client_min_messages = warning;
BEGIN;

-- ---------------------------------------------------------------------
-- 1. 入力に使う版（決定 9）: 本番は最新の公開版、それ以外は最新の UAT 版。UAT 側の公開版は差分の基準と履歴のためだけ
--    （DS-05 の edc_study_spec・edc_study_review・edc_study_version_id を置き換える。DS-05〜DS-10 の関数・トリガはこれを通して版を見る）
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION edc_study_spec(p_study_id bigint) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT v.spec_json FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind = CASE WHEN edc_env() = 'production' THEN 'published' ELSE 'uat' END
   ORDER BY v.seq DESC LIMIT 1
$$;
CREATE OR REPLACE FUNCTION edc_study_review(p_study_id bigint) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT v.review_json FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind = CASE WHEN edc_env() = 'production' THEN 'published' ELSE 'uat' END
   ORDER BY v.seq DESC LIMIT 1
$$;
CREATE OR REPLACE FUNCTION edc_study_version_id(p_study_id bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT v.id FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind = CASE WHEN edc_env() = 'production' THEN 'published' ELSE 'uat' END
   ORDER BY v.seq DESC LIMIT 1
$$;

-- 種類ごとの最新の版（なければ全列 null の行）
CREATE FUNCTION edc_release_latest(p_study_id bigint, p_kind text) RETURNS study_versions
LANGUAGE sql STABLE AS $$
  SELECT v.* FROM study_versions v WHERE v.study_id = p_study_id AND v.kind = p_kind ORDER BY v.seq DESC LIMIT 1
$$;

-- ---------------------------------------------------------------------
-- 2. 版を作る経路（決定 8）。UAT 版・公開版は本書の関数（所有者の権限）だけが作る。本番に下書き・UAT 版を作らない
--    名前の順で study_versions_before_insert・study_versions_mcp_plan_guard の後に動く。
--    トリガ関数は SECURITY DEFINER ではないため、所有者の関数から呼ばれたときだけ current_user が edc_owner になる
-- ---------------------------------------------------------------------
CREATE FUNCTION study_versions_release_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF edc_env() = 'production' AND NEW.kind IN ('draft', 'uat') THEN
    RAISE EXCEPTION 'study_versions: 本番には下書き・UAT 版を作れません（公開は UAT のパッケージを取り込んで承認します）'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.kind IN ('uat', 'published') AND current_user IS DISTINCT FROM 'edc_owner' THEN
    RAISE EXCEPTION 'study_versions: UAT 版・公開版は UAT 展開・公開の関数だけが作ります（DS-11 決定 8）'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER study_versions_release_guard BEFORE INSERT ON study_versions
  FOR EACH ROW EXECUTE FUNCTION study_versions_release_guard();

-- 公開の申請（kind = publish）は取り込み（release_import）だけが作り、決定は release_approve・release_reject だけが行う
CREATE FUNCTION change_requests_release_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF ((TG_OP = 'INSERT' AND NEW.kind = 'publish') OR (TG_OP = 'UPDATE' AND OLD.kind = 'publish'))
     AND current_user IS DISTINCT FROM 'edc_owner' THEN
    RAISE EXCEPTION 'change_requests: 公開の申請は取り込みが作り、承認・却下は release_approve・release_reject だけが行います'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER change_requests_release_guard BEFORE INSERT OR UPDATE ON change_requests
  FOR EACH ROW EXECUTE FUNCTION change_requests_release_guard();

-- ---------------------------------------------------------------------
-- 3. フォームの版の付け替え（8.1）。DS-05 の form_instances_before_write を置き換える。
--    所有者の関数（UAT 展開・移行）から、版と lock_version だけを変える更新を通す。値・入力状態・入力者・更新日時は変えない。
--    付け替えは経路 system（本番の移行）でも行うため、入力の確認（edc_entry_context）より前で分ける
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION form_instances_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c      record;
  d      jsonb;
  v_ref  jsonb;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.study_version_id IS DISTINCT FROM OLD.study_version_id THEN
    IF current_user IS DISTINCT FROM 'edc_owner' THEN
      RAISE EXCEPTION 'form_instances: 版の付け替えは UAT 展開・移行の関数だけが行います（DS-11 8.1）' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF (to_jsonb(NEW) - ARRAY['study_version_id', 'lock_version']) IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['study_version_id', 'lock_version'])
       OR NEW.lock_version IS DISTINCT FROM OLD.lock_version + 1 THEN
      RAISE EXCEPTION 'form_instances: 版の付け替えでは版と lock_version（1 増やす）のほかは変えられません' USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;

  SELECT * INTO c FROM edc_entry_context(NEW.study_id, NEW.event_instance_id);
  IF TG_OP = 'INSERT' THEN
    NEW.created_by := edc_current_user_id();
    NEW.created_at := now();
    IF NEW.study_version_id IS DISTINCT FROM edc_study_version_id(NEW.study_id) THEN
      RAISE EXCEPTION 'form_instances: フォームは今の版（本番は最新の公開版、UAT は最新の UAT 版）で作ります' USING ERRCODE = 'check_violation';
    END IF;
    d := edc_event_def(NEW.study_id, c.event_oid);
    -- forms[] の要素はフォーム OID か、この Visit だけで使用終了にしたフォーム {form, retired}（DS-03 6.2）
    SELECT x INTO v_ref FROM jsonb_array_elements(coalesce(d -> 'forms', '[]')) x
     WHERE coalesce(x ->> 'form', x #>> '{}') = NEW.form_oid;
    IF v_ref IS NULL THEN
      RAISE EXCEPTION 'form_instances: イベント % ではフォーム % を使いません', c.event_oid, NEW.form_oid USING ERRCODE = 'check_violation';
    END IF;
    IF jsonb_typeof(v_ref) = 'object' AND v_ref ? 'retired' THEN
      RAISE EXCEPTION 'form_instances: イベント % のフォーム % は使用終了です', c.event_oid, NEW.form_oid USING ERRCODE = 'check_violation';
    END IF;
    IF edc_form_def(NEW.study_id, NEW.form_oid) ? 'retired' THEN
      RAISE EXCEPTION 'form_instances: フォーム % は使用終了です', NEW.form_oid USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.entry_status <> 'in_progress' THEN
      RAISE EXCEPTION 'form_instances: フォームは入力中で作ります' USING ERRCODE = 'check_violation';
    END IF;
    NEW.completed_by := NULL;
    NEW.completed_at := NULL;
    NEW.first_completed_at := NULL;
  ELSE
    NEW.created_by := OLD.created_by;
    NEW.created_at := OLD.created_at;
    NEW.first_completed_at := OLD.first_completed_at;            -- 初めて入力完了にした日時は変えない（DS-05 決定 13）
    IF NEW.entry_status IS DISTINCT FROM OLD.entry_status THEN
      -- 行ごとに入力完了にするフォームは、行から決めた状態にだけ変えられる（DS-05 の 05_subjects.sql と同じ。決定 12）
      IF edc_form_row_level(NEW.study_id, c.event_oid, NEW.form_oid)
         AND NEW.entry_status IS DISTINCT FROM edc_form_rows_status(NEW.study_id, NEW.id) THEN
        RAISE EXCEPTION 'form_instances: このフォームの入力完了は行ごとです（すべての行が入力完了のときだけ入力完了）' USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.entry_status = 'complete' THEN
        NEW.completed_by := edc_current_user_id();
        NEW.completed_at := now();
        NEW.first_completed_at := coalesce(OLD.first_completed_at, NEW.completed_at);
      ELSE
        NEW.completed_by := NULL;
        NEW.completed_at := NULL;
      END IF;
    ELSE
      NEW.completed_by := OLD.completed_by;
      NEW.completed_at := OLD.completed_at;
    END IF;
  END IF;
  NEW.updated_by := edc_current_user_id();
  NEW.updated_at := now();
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------------
-- 4. 移行中の入力の停止（8.2）。DS-10 の edc_lock_guard を置き換える。
--    値の書き込み（data）の対象フォームが今の版でなければ拒否する（承認の後、まだ付け替えていないフォームだけが止まる）。
--    承認は試験のロックを排他で取るため、承認の前に始まった書き込みは承認の前に終わり、後の書き込みは新しい版を見て判定する
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION edc_lock_guard(p_study_id bigint, p_subject_id bigint, p_form_instance_id bigint, p_op text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  v     text;
  v_ver bigint;
BEGIN
  PERFORM pg_advisory_xact_lock_shared(hashtextextended('edc.lock.' || p_study_id, 0));
  v := edc_lock_level(p_study_id, p_subject_id, p_form_instance_id);
  IF v = 'lock' THEN
    RAISE EXCEPTION 'FORM_LOCKED: ロックされているため%できません',
      CASE p_op WHEN 'data' THEN '値を変更' WHEN 'query' THEN 'クエリを操作' ELSE 'SDV・署名' END
      USING ERRCODE = 'object_not_in_prerequisite_state';
  ELSIF v = 'freeze' AND p_op = 'data' THEN
    RAISE EXCEPTION 'FORM_FROZEN: フリーズされているため値を変更できません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF p_op = 'data' AND p_form_instance_id IS NOT NULL THEN
    SELECT fi.study_version_id INTO v_ver FROM form_instances fi WHERE fi.study_id = p_study_id AND fi.id = p_form_instance_id;
    IF FOUND AND v_ver IS DISTINCT FROM edc_study_version_id(p_study_id) THEN
      RAISE EXCEPTION 'RELEASE_MIGRATING: 新しい版への切り替え中のため、このフォームには入力できません（値・入力完了）'
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
  END IF;
END $$;

-- ---------------------------------------------------------------------
-- 5. 版の番号（決定 4、10 章）。前の公開版がなければ v1.0、protocol.version が変われば主番号、それ以外は副番号を上げる
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_release_next_label(p_prev_label text, p_prev_protocol text, p_protocol text) RETURNS text
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  m integer;
  n integer;
BEGIN
  IF p_prev_label IS NULL THEN
    RETURN 'v1.0';
  END IF;
  IF p_prev_label !~ '^v[0-9]{1,3}\.[0-9]{1,3}$' THEN
    RAISE EXCEPTION 'edc_release_next_label: 版の番号 % の形が不正です', p_prev_label USING ERRCODE = 'check_violation';
  END IF;
  m := split_part(substr(p_prev_label, 2), '.', 1)::integer;
  n := split_part(substr(p_prev_label, 2), '.', 2)::integer;
  IF p_protocol IS DISTINCT FROM p_prev_protocol THEN
    m := m + 1;
    n := 0;
  ELSE
    n := n + 1;
  END IF;
  IF m > 999 OR n > 999 THEN
    RAISE EXCEPTION 'edc_release_next_label: 版の番号は主・副とも 999 までです（% の次）', p_prev_label USING ERRCODE = 'program_limit_exceeded';
  END IF;
  RETURN 'v' || m || '.' || n;
END $$;

-- ---------------------------------------------------------------------
-- 6. 変更の一覧（manifest の changes。DS-03 6.2 の分類）と、変更があるフォーム（OID）
--    要素: {key, op, migration, summary}。key は要素のキー（spec_elements.element_key と同じ形）
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_release_changes_check(p_changes jsonb, p_need_migration boolean) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  c jsonb;
  n integer := 0;
BEGIN
  IF jsonb_typeof(p_changes) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'RELEASE_CHANGES_INVALID: 変更の一覧は配列で渡します' USING ERRCODE = 'check_violation';
  END IF;
  IF jsonb_array_length(p_changes) > 10000 THEN
    RAISE EXCEPTION 'RELEASE_CHANGES_INVALID: 変更は 10000 件までです' USING ERRCODE = 'check_violation';
  END IF;
  FOR c IN SELECT x.value FROM jsonb_array_elements(p_changes) x LOOP
    n := n + 1;
    IF jsonb_typeof(c) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'RELEASE_CHANGES_INVALID: % 番目の変更がオブジェクトではありません', n USING ERRCODE = 'check_violation';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_object_keys(c) k WHERE k NOT IN ('key', 'op', 'migration', 'summary'))
       OR coalesce(c ->> 'key', '') !~ '^(study|randomization|(codelist|event|form|check|role):[A-Za-z0-9_.-]{1,40}|item:[A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})$'
       OR coalesce(c ->> 'op', '') NOT IN ('add', 'change', 'remove')
       OR jsonb_typeof(c -> 'summary') IS DISTINCT FROM 'string'
       OR char_length(btrim(c ->> 'summary')) NOT BETWEEN 1 AND 1000
       OR (c ->> 'migration' IS NOT NULL AND c ->> 'migration' NOT IN ('relabel', 'constraint', 'recheck', 'add', 'retire', 'not_allowed'))
       OR (p_need_migration AND c ->> 'migration' IS NULL) THEN
      RAISE EXCEPTION 'RELEASE_CHANGES_INVALID: % 番目の変更が不正です（key・op・summary が要り、公開版がある試験では migration も要ります）', n
        USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
END $$;

-- 分類の強さ（DS-03 6.2: 不可 > recheck > constraint > add / retire > relabel）
CREATE FUNCTION edc_release_rank(p_migration text) RETURNS integer
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_migration WHEN 'relabel' THEN 1 WHEN 'retire' THEN 2 WHEN 'add' THEN 3 WHEN 'constraint' THEN 4
                          WHEN 'recheck' THEN 5 WHEN 'not_allowed' THEN 6 ELSE 0 END
$$;

-- 変更の要素が関わるフォーム（OID）。新しい spec と前の spec の両方で引く。study・randomization・role はフォームに属さない
--   form:F → F、item:F.I → F、check:C → チェックの対象（target）のフォーム、event:E → E で使うフォーム、
--   codelist:CL → CL を使う項目のフォーム
CREATE FUNCTION edc_release_change_forms(p_key text, p_new jsonb, p_old jsonb) RETURNS SETOF text
LANGUAGE sql IMMUTABLE AS $$
  WITH s(spec) AS (SELECT p_new UNION ALL SELECT p_old),
       k(kind, ref) AS (SELECT split_part(p_key, ':', 1), substr(p_key, strpos(p_key, ':') + 1))
  SELECT DISTINCT x.f FROM (
    SELECT k.ref FROM k WHERE k.kind = 'form'
    UNION ALL
    SELECT split_part(k.ref, '.', 1) FROM k WHERE k.kind = 'item'
    UNION ALL
    SELECT split_part(c ->> 'target', '.', 1)
      FROM k, s, jsonb_array_elements(coalesce(s.spec -> 'edit_checks', '[]')) c
     WHERE k.kind = 'check' AND c ->> 'oid' = k.ref
    UNION ALL
    SELECT coalesce(ef ->> 'form', ef #>> '{}')                       -- 要素は OID か {form, retired}（DS-03 6.2）
      FROM k, s, jsonb_array_elements(coalesce(s.spec -> 'events', '[]')) e, jsonb_array_elements(coalesce(e -> 'forms', '[]')) ef
     WHERE k.kind = 'event' AND e ->> 'oid' = k.ref
    UNION ALL
    SELECT fo ->> 'oid'
      FROM k, s, jsonb_array_elements(coalesce(s.spec -> 'forms', '[]')) fo,
           jsonb_array_elements(coalesce(fo -> 'item_groups', '[]')) g, jsonb_array_elements(coalesce(g -> 'items', '[]')) i
     WHERE k.kind = 'codelist' AND i ->> 'codelist' = k.ref
  ) x(f)
   WHERE coalesce(x.f, '') <> ''
$$;

-- フォーム（OID）ごとの分類（強い方。分類のない変更だけなら null）
CREATE FUNCTION edc_release_form_classes(p_changes jsonb, p_new jsonb, p_old jsonb) RETURNS TABLE (form_oid text, migration text)
LANGUAGE sql IMMUTABLE AS $$
  SELECT f, (array_agg(c ->> 'migration' ORDER BY edc_release_rank(c ->> 'migration') DESC))[1]
    FROM jsonb_array_elements(coalesce(p_changes, '[]')) c
   CROSS JOIN LATERAL edc_release_change_forms(c ->> 'key', p_new, p_old) f
   GROUP BY f
$$;

-- 影響の集計（6 章の 7）。変更があるフォーム（OID）ごとの分類・既存のフォーム数・症例数・フリーズ中・ロック中と、試験全体の数
CREATE FUNCTION release_impact(p_study_id bigint, p_changes jsonb, p_new jsonb, p_old jsonb) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  WITH cls AS (SELECT * FROM edc_release_form_classes(p_changes, p_new, p_old)),
       f AS (SELECT fi.form_oid, fi.id, ei.subject_id, edc_lock_level(fi.study_id, ei.subject_id, fi.id) AS lv
               FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
              WHERE fi.study_id = p_study_id),
       per AS (SELECT c.form_oid, c.migration, count(f.id)::integer AS forms, count(DISTINCT f.subject_id)::integer AS subjects,
                      count(f.id) FILTER (WHERE f.lv = 'freeze')::integer AS frozen,
                      count(f.id) FILTER (WHERE f.lv = 'lock')::integer AS locked
                 FROM cls c LEFT JOIN f ON f.form_oid = c.form_oid
                GROUP BY c.form_oid, c.migration)
  SELECT jsonb_build_object(
           'forms', coalesce((SELECT jsonb_agg(jsonb_build_object('form_oid', p.form_oid, 'migration', p.migration, 'forms', p.forms,
                                                                  'subjects', p.subjects, 'frozen', p.frozen, 'locked', p.locked)
                                               ORDER BY p.form_oid) FROM per p), '[]'::jsonb),
           'total', jsonb_build_object(
             'changed_forms',    (SELECT count(*) FROM f JOIN cls USING (form_oid)),
             'changed_subjects', (SELECT count(DISTINCT f.subject_id) FROM f JOIN cls USING (form_oid)),
             'frozen',           (SELECT count(*) FROM f JOIN cls USING (form_oid) WHERE f.lv = 'freeze'),
             'locked',           (SELECT count(*) FROM f JOIN cls USING (form_oid) WHERE f.lv = 'lock'),
             'study_forms',      (SELECT count(*) FROM f),
             'study_subjects',   (SELECT count(*) FROM subjects s WHERE s.study_id = p_study_id),
             'recheck',          EXISTS (SELECT 1 FROM cls WHERE cls.migration = 'recheck')))
$$;

-- ---------------------------------------------------------------------
-- 7. 表（14 章）
-- ---------------------------------------------------------------------
-- UAT で作ったパッケージ（5 章、9 章）。結果を記録していないものは試験に 1 件まで（決定 10、5.3）
CREATE TABLE release_packages (
  id                   bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id             bigint NOT NULL REFERENCES studies (id),
  package_no           text NOT NULL,                     -- pkg_ + ULID（アプリが付ける）
  uat_version_id       bigint NOT NULL,
  base_version_id      bigint,                            -- UAT 側の最新の公開版（なければ null）
  expected_label       text NOT NULL,
  manifest             jsonb NOT NULL,                    -- 5.2。アプリが JCS にして署名する
  created_by           bigint NOT NULL REFERENCES users (id),
  created_at           timestamptz NOT NULL DEFAULT clock_timestamp(),
  channel              text NOT NULL,
  request_id           text NOT NULL,
  mcp_plan_id          text,
  -- 送付（1 回だけ）
  manifest_sha256      bytea,                             -- manifest.json（JCS）のバイト列の SHA-256（アプリが計算）
  key_id               text,                              -- 署名した KMS 鍵の ID
  storage_key          text,                              -- 本番の release-inbox に置いたキー
  sent_by              bigint REFERENCES users (id),
  sent_at              timestamptz,
  sent_request_id      text,
  -- 本番の結果（1 回だけ）。本番の結果の知らせをシステムが記録する（receipt）か、届かないときに UAT の画面で人が記録する（manual）
  result               text,
  result_label         text,
  result_comment       text,
  published_version_id bigint,                            -- UAT 側の公開版
  result_by            bigint REFERENCES users (id),      -- 記録した利用者（receipt はシステム利用者）
  result_at            timestamptz,
  result_request_id    text,
  result_source        text,                              -- receipt（結果の知らせ）・manual（画面で人が）
  result_receipt_sha256 bytea,                            -- 結果の知らせの本文（JCS）のバイト列の SHA-256（アプリが計算）
  result_key_id        text,                              -- 結果の知らせの署名を検証した本番の公開鍵の ID
  result_decided_by    text,                              -- 本番で決めた人のログイン ID（本番で取り込めなかったときは null）
  result_decided_at    timestamptz,                       -- 本番で決めた（取り込めなかった）日時
  CONSTRAINT rpk_no_unique UNIQUE (package_no),
  CONSTRAINT rpk_id_study UNIQUE (study_id, id),
  CONSTRAINT rpk_uat_fk FOREIGN KEY (study_id, uat_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rpk_base_fk FOREIGN KEY (study_id, base_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rpk_published_fk FOREIGN KEY (study_id, published_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rpk_no CHECK (package_no ~ '^pkg_[0-9A-Z]{26}$'),
  CONSTRAINT rpk_label CHECK (expected_label ~ '^v[0-9]{1,3}\.[0-9]{1,3}$'),
  CONSTRAINT rpk_manifest CHECK (jsonb_typeof(manifest) = 'object' AND octet_length(manifest::text) <= 4194304),
  CONSTRAINT rpk_channel CHECK (channel IN ('web', 'mcp') AND (channel = 'mcp') = (mcp_plan_id IS NOT NULL)),
  CONSTRAINT rpk_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$'
                                   AND coalesce(sent_request_id ~ '^req_[0-9A-Z]{26}$', true)
                                   AND coalesce(result_request_id ~ '^req_[0-9A-Z]{26}$', true)),
  CONSTRAINT rpk_sent CHECK ((sent_at IS NULL) = (sent_by IS NULL) AND (sent_at IS NULL) = (manifest_sha256 IS NULL)
                             AND (sent_at IS NULL) = (key_id IS NULL) AND (sent_at IS NULL) = (storage_key IS NULL)
                             AND (sent_at IS NULL) = (sent_request_id IS NULL)
                             AND coalesce(octet_length(manifest_sha256) = 32, true)
                             AND coalesce(char_length(key_id) BETWEEN 1 AND 2048, true)
                             AND coalesce(char_length(storage_key) BETWEEN 1 AND 1024, true)),
  CONSTRAINT rpk_result CHECK ((result IS NULL) = (result_at IS NULL) AND (result_at IS NULL) = (result_by IS NULL)
                               AND (result_at IS NULL) = (result_request_id IS NULL)
                               AND (result IS NULL OR result IN ('published', 'rejected'))
                               AND (result IS NOT DISTINCT FROM 'published') = (published_version_id IS NOT NULL)
                               AND (result IS NOT DISTINCT FROM 'published') = (result_label IS NOT NULL)
                               AND (result IS DISTINCT FROM 'published' OR (result_label = expected_label AND sent_at IS NOT NULL))
                               AND (result IS DISTINCT FROM 'rejected' OR coalesce(char_length(btrim(result_comment)), 0) >= 5)
                               AND coalesce(char_length(result_comment) <= 1000, true)),
  CONSTRAINT rpk_result_source CHECK ((result IS NULL) = (result_source IS NULL)
                                      AND (result_source IS NULL OR result_source IN ('receipt', 'manual'))
                                      AND (result_source IS NOT DISTINCT FROM 'receipt') = (result_receipt_sha256 IS NOT NULL)
                                      AND (result_source IS NOT DISTINCT FROM 'receipt') = (result_key_id IS NOT NULL)
                                      AND (result_source IS NOT DISTINCT FROM 'receipt') = (result_decided_at IS NOT NULL)
                                      AND (result_source IS NOT DISTINCT FROM 'receipt' OR result_decided_by IS NULL)
                                      AND coalesce(octet_length(result_receipt_sha256) = 32, true)
                                      AND coalesce(char_length(result_key_id) BETWEEN 1 AND 2048, true)
                                      AND coalesce(result_decided_by ~ '^[A-Za-z0-9][A-Za-z0-9._@-]{2,63}$', true))
);
CREATE UNIQUE INDEX release_packages_one_open ON release_packages (study_id) WHERE result IS NULL;
COMMENT ON TABLE release_packages IS '公開のパッケージ（UAT）。作成は release_build_package、送付・結果の記録はそれぞれ 1 回だけ';

-- 送付の列・結果の列をそれぞれ 1 回だけ書ける。ほかの列は変えられない
CREATE FUNCTION release_packages_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c_send   CONSTANT text[] := ARRAY['manifest_sha256', 'key_id', 'storage_key', 'sent_by', 'sent_at', 'sent_request_id'];
  c_result CONSTANT text[] := ARRAY['result', 'result_label', 'result_comment', 'published_version_id', 'result_by', 'result_at',
                                    'result_request_id', 'result_source', 'result_receipt_sha256', 'result_key_id',
                                    'result_decided_by', 'result_decided_at'];
BEGIN
  IF (to_jsonb(NEW) - c_send - c_result) IS DISTINCT FROM (to_jsonb(OLD) - c_send - c_result) THEN
    RAISE EXCEPTION 'release_packages: 送付と結果の記録のほかは変えられません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF (to_jsonb(NEW) - c_result) IS DISTINCT FROM (to_jsonb(OLD) - c_result) AND OLD.sent_at IS NOT NULL THEN
    RAISE EXCEPTION 'release_packages: 送付は記録済みです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF (to_jsonb(NEW) - c_send) IS DISTINCT FROM (to_jsonb(OLD) - c_send) AND OLD.result_at IS NOT NULL THEN
    RAISE EXCEPTION 'release_packages: 結果は記録済みです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER release_packages_before_update BEFORE UPDATE ON release_packages
  FOR EACH ROW EXECUTE FUNCTION release_packages_before_update();
CREATE TRIGGER release_packages_no_delete BEFORE DELETE ON release_packages
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER release_packages_no_truncate BEFORE TRUNCATE ON release_packages
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- 本番で取り込んだパッケージ（6 章）。公開版の ID だけを 1 回書ける
CREATE TABLE release_imports (
  id                   bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id             bigint NOT NULL REFERENCES studies (id),
  package_no           text NOT NULL,
  change_request_id    bigint NOT NULL REFERENCES change_requests (id),
  manifest_text        text NOT NULL,                     -- 受け取った manifest.json の原文
  manifest             jsonb NOT NULL,
  manifest_sha256      bytea NOT NULL,                    -- 原文の SHA-256（DB が計算）
  spec_version         text NOT NULL,
  spec_yaml            text NOT NULL,
  spec_json            jsonb NOT NULL,
  yaml_sha256          bytea NOT NULL,                    -- 受け取ったバイト列の SHA-256（DB が計算。manifest の files と一致）
  json_sha256          bytea NOT NULL,
  key_id               text NOT NULL,                     -- アプリが署名を検証した公開鍵の ID
  storage_key          text NOT NULL,
  version_label        text NOT NULL,                     -- 取り込み時に本番で決めた番号（= manifest の expected_label）
  base_version_id      bigint,                            -- 取り込み時の本番の最新の公開版
  impact               jsonb NOT NULL,
  published_version_id bigint,                            -- 承認で作った公開版
  imported_by          bigint NOT NULL REFERENCES users (id),
  imported_at          timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_id           text NOT NULL,
  -- UAT への結果の知らせ（承認・却下の後。1 回だけ。2026-12-13）
  result_sha256        bytea,                             -- 結果の知らせの本文（JCS）のバイト列の SHA-256（アプリが計算）
  result_key_id        text,                              -- 署名した本番の鍵の ID
  result_storage_key   text,                              -- UAT の結果の受け取り箱に置いたキー
  result_sent_by       bigint REFERENCES users (id),
  result_sent_at       timestamptz,
  result_request_id    text,
  CONSTRAINT rim_no_unique UNIQUE (package_no),
  CONSTRAINT rim_request_unique UNIQUE (change_request_id),
  CONSTRAINT rim_id_study UNIQUE (study_id, id),
  CONSTRAINT rim_base_fk FOREIGN KEY (study_id, base_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rim_published_fk FOREIGN KEY (study_id, published_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rim_no CHECK (package_no ~ '^pkg_[0-9A-Z]{26}$'),
  CONSTRAINT rim_label CHECK (version_label ~ '^v[0-9]{1,3}\.[0-9]{1,3}$'),
  CONSTRAINT rim_sha CHECK (octet_length(manifest_sha256) = 32 AND octet_length(yaml_sha256) = 32 AND octet_length(json_sha256) = 32),
  CONSTRAINT rim_json CHECK (jsonb_typeof(manifest) = 'object' AND jsonb_typeof(spec_json) = 'object' AND jsonb_typeof(impact) = 'object'),
  CONSTRAINT rim_size CHECK (octet_length(spec_yaml) <= 2097152 AND octet_length(manifest_text) <= 4194304),
  CONSTRAINT rim_key CHECK (char_length(key_id) BETWEEN 1 AND 2048 AND char_length(storage_key) BETWEEN 1 AND 1024),
  CONSTRAINT rim_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$' AND coalesce(result_request_id ~ '^req_[0-9A-Z]{26}$', true)),
  CONSTRAINT rim_result_sent CHECK ((result_sent_at IS NULL) = (result_sha256 IS NULL) AND (result_sent_at IS NULL) = (result_key_id IS NULL)
                                    AND (result_sent_at IS NULL) = (result_storage_key IS NULL)
                                    AND (result_sent_at IS NULL) = (result_sent_by IS NULL)
                                    AND (result_sent_at IS NULL) = (result_request_id IS NULL)
                                    AND coalesce(octet_length(result_sha256) = 32, true)
                                    AND coalesce(char_length(result_key_id) BETWEEN 1 AND 2048, true)
                                    AND coalesce(char_length(result_storage_key) BETWEEN 1 AND 1024, true))
);
COMMENT ON TABLE release_imports IS '本番で取り込んだ公開パッケージ。作成は release_import、公開版の ID は承認で、結果の知らせの送付は 1 回だけ';
-- 公開版の ID と、結果の知らせの送付の列をそれぞれ 1 回だけ書ける。ほかの列は変えられない
CREATE FUNCTION release_imports_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c_pub  CONSTANT text[] := ARRAY['published_version_id'];
  c_sent CONSTANT text[] := ARRAY['result_sha256', 'result_key_id', 'result_storage_key', 'result_sent_by', 'result_sent_at',
                                  'result_request_id'];
BEGIN
  IF (to_jsonb(NEW) - c_pub - c_sent) IS DISTINCT FROM (to_jsonb(OLD) - c_pub - c_sent) THEN
    RAISE EXCEPTION 'release_imports: 公開版の ID と結果の知らせの送付のほかは変えられません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.published_version_id IS DISTINCT FROM OLD.published_version_id AND OLD.published_version_id IS NOT NULL THEN
    RAISE EXCEPTION 'release_imports: published_version_id は記録済みです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF (to_jsonb(NEW) - c_pub) IS DISTINCT FROM (to_jsonb(OLD) - c_pub) AND OLD.result_sent_at IS NOT NULL THEN
    RAISE EXCEPTION 'release_imports: 結果の知らせの送付は記録済みです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER release_imports_update BEFORE UPDATE ON release_imports
  FOR EACH ROW EXECUTE FUNCTION release_imports_before_update();
CREATE TRIGGER release_imports_no_delete BEFORE DELETE ON release_imports
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER release_imports_no_truncate BEFORE TRUNCATE ON release_imports
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- 公開の承認の電子署名（決定 11、7.1）。追記のみ
CREATE TABLE release_approvals (
  id                bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id          bigint NOT NULL REFERENCES studies (id),
  import_id         bigint NOT NULL,
  change_request_id bigint NOT NULL REFERENCES change_requests (id),
  version_id        bigint NOT NULL,
  version_label     text NOT NULL,
  meaning           text NOT NULL,
  signer_id         bigint NOT NULL REFERENCES users (id),
  signer_login      text NOT NULL,
  signer_name       text NOT NULL,                        -- 署名時の氏名（§11.50）
  signed_at         timestamptz NOT NULL DEFAULT clock_timestamp(),
  content_sha256    bytea NOT NULL,                       -- {package, manifest_sha256, version_label, impact} の SHA-256
  reauth_id         bigint NOT NULL REFERENCES signature_reauths (id),
  reauth_kind       text NOT NULL,
  comment           text,
  request_id        text NOT NULL,
  CONSTRAINT rap_import_unique UNIQUE (import_id),
  CONSTRAINT rap_reauth_unique UNIQUE (reauth_id),
  CONSTRAINT rap_import_fk FOREIGN KEY (study_id, import_id) REFERENCES release_imports (study_id, id),
  CONSTRAINT rap_version_fk FOREIGN KEY (study_id, version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rap_meaning CHECK (meaning = 'approval'),
  CONSTRAINT rap_label CHECK (version_label ~ '^v[0-9]{1,3}\.[0-9]{1,3}$'),
  CONSTRAINT rap_hash CHECK (octet_length(content_sha256) = 32),
  CONSTRAINT rap_reauth_kind CHECK (reauth_kind IN ('id_password', 'password')),
  CONSTRAINT rap_comment CHECK (comment IS NULL OR char_length(btrim(comment)) BETWEEN 1 AND 1000),
  CONSTRAINT rap_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE TRIGGER release_approvals_append_only BEFORE UPDATE OR DELETE ON release_approvals
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER release_approvals_no_truncate BEFORE TRUNCATE ON release_approvals
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- 版・フォーム（OID）ごとの移行（8 章）。本番は承認で pending を作り、移行で done にする（1 回だけ）。UAT は展開の中で done で作る
CREATE TABLE release_migrations (
  id              bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id        bigint NOT NULL REFERENCES studies (id),
  version_id      bigint NOT NULL,                        -- 移行先の版
  form_oid        text NOT NULL,
  changed         boolean NOT NULL,                       -- その OID に変更があるか
  migration       text,                                   -- 変更の分類（強い方。分類のない変更・変更なしは null）
  status          text NOT NULL DEFAULT 'pending',
  created_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_id      text NOT NULL,
  done_at         timestamptz,
  forms_migrated  integer,
  held_form_ids   bigint[],                               -- 付け替えたフリーズ・ロック中のフォーム（自動計算をやり直さない。決定 3）
  done_request_id text,
  CONSTRAINT rmg_unique UNIQUE (study_id, version_id, form_oid),
  CONSTRAINT rmg_version_fk FOREIGN KEY (study_id, version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT rmg_oid CHECK (form_oid ~ '^[A-Z][A-Z0-9_]{1,7}$'),
  CONSTRAINT rmg_migration CHECK (migration IS NULL
                                  OR (changed AND migration IN ('relabel', 'constraint', 'recheck', 'add', 'retire', 'not_allowed'))),
  CONSTRAINT rmg_status CHECK (status IN ('pending', 'done') AND (status = 'done') = (done_at IS NOT NULL)
                               AND (done_at IS NULL) = (forms_migrated IS NULL) AND (done_at IS NULL) = (held_form_ids IS NULL)
                               AND (done_at IS NULL) = (done_request_id IS NULL) AND coalesce(forms_migrated >= 0, true)),
  CONSTRAINT rmg_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$' AND coalesce(done_request_id ~ '^req_[0-9A-Z]{26}$', true))
);
CREATE INDEX release_migrations_pending ON release_migrations (study_id) WHERE status = 'pending';
CREATE TRIGGER release_migrations_update BEFORE UPDATE ON release_migrations
  FOR EACH ROW EXECUTE FUNCTION edc_allow_once_update('done_at', 'status', 'forms_migrated', 'held_form_ids', 'done_request_id');
CREATE TRIGGER release_migrations_no_delete BEFORE DELETE ON release_migrations
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER release_migrations_no_truncate BEFORE TRUNCATE ON release_migrations
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 8. 共通の部品（アプリには与えない）
-- ---------------------------------------------------------------------
-- 文脈・環境・経路・権限の確認。p_side: uat = 本番以外、production = 本番だけ。経路 mcp は release_plan の apply の中だけ。
-- 経路 system（ワーカー）には権限を問わない（システム利用者はロールを持たない）
CREATE FUNCTION edc_release_check(p_study_id bigint, p_fn text, p_side text, p_channels text[], p_permission text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  v_ch text := edc_ctx('channel');
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL
     OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION '%: 試験 % は現在の試験スコープにありません', p_fn, p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_side = 'uat' AND edc_env() = 'production' THEN
    RAISE EXCEPTION '%: 本番では行えません（UAT で行います）', p_fn USING ERRCODE = 'insufficient_privilege';
  ELSIF p_side = 'production' AND edc_env() <> 'production' THEN
    RAISE EXCEPTION '%: 本番でだけ行えます', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_ch IS NULL OR NOT (v_ch = ANY (p_channels)) THEN
    RAISE EXCEPTION '%: 経路 % では行えません（%）', p_fn, coalesce(v_ch, '-'), array_to_string(p_channels, '・')
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_ch = 'web' AND edc_ctx('origin') IS DISTINCT FROM 'human' THEN
    RAISE EXCEPTION '%: 画面の操作は人が行います', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_ch = 'mcp' AND NOT edc_mcp_plan_in_apply(p_study_id, edc_ctx('mcp_plan_id'), edc_current_user_id(), ARRAY['release_plan']) THEN
    RAISE EXCEPTION '%: MCP からは release_plan を apply する中でだけ行えます（URS-MCP-005）', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_permission IS NOT NULL AND v_ch <> 'system' AND NOT edc_has_study_permission(p_study_id, p_permission) THEN
    RAISE EXCEPTION '%: 試験全体の % の権限がありません', p_fn, p_permission USING ERRCODE = 'insufficient_privilege';
  END IF;
END $$;

-- 1 つの OID のフォームを移行先の版へ付け替える（8.1）。付け替えた数と、フリーズ・ロック中のフォームの ID を返す
CREATE FUNCTION edc_release_retarget(p_study_id bigint, p_version_id bigint, p_form_oid text, OUT n integer, OUT held bigint[])
LANGUAGE plpgsql AS $$
BEGIN
  WITH u AS (
    UPDATE form_instances fi SET study_version_id = p_version_id, lock_version = fi.lock_version + 1
     WHERE fi.study_id = p_study_id AND fi.form_oid = p_form_oid AND fi.study_version_id <> p_version_id
    RETURNING fi.id, fi.event_instance_id)
  SELECT count(*)::integer,
         coalesce(array_agg(u.id ORDER BY u.id) FILTER (WHERE edc_lock_level(p_study_id, ei.subject_id, u.id) IS NOT NULL), '{}')
    INTO n, held
    FROM u JOIN event_instances ei ON ei.study_id = p_study_id AND ei.id = u.event_instance_id;
END $$;

-- manifest の形（5.2）。問題のあるキーの一覧（なければ空）
CREATE FUNCTION edc_release_manifest_problems(m jsonb) RETURNS text[]
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN jsonb_typeof(m) IS DISTINCT FROM 'object' THEN ARRAY['manifest'] ELSE array_remove(ARRAY[
    CASE WHEN m ->> 'format' IS DISTINCT FROM 'edcpkg/1' THEN 'format' END,
    CASE WHEN coalesce(m ->> 'package', '') !~ '^pkg_[0-9A-Z]{26}$' THEN 'package' END,
    CASE WHEN jsonb_typeof(m #> '{study,oid}') IS DISTINCT FROM 'string' THEN 'study.oid' END,
    CASE WHEN coalesce(m #>> '{version,expected_label}', '') !~ '^v[0-9]{1,3}\.[0-9]{1,3}$' THEN 'version.expected_label' END,
    CASE WHEN jsonb_typeof(m #> '{version,base_label}') IS DISTINCT FROM 'null'
              AND coalesce(m #>> '{version,base_label}', '') !~ '^v[0-9]{1,3}\.[0-9]{1,3}$' THEN 'version.base_label' END,
    CASE WHEN jsonb_typeof(m #> '{version,protocol_version}') IS DISTINCT FROM 'string' THEN 'version.protocol_version' END,
    CASE WHEN coalesce(m #>> '{files,spec.yaml}', '') !~ '^[0-9a-f]{64}$' THEN 'files.spec.yaml' END,
    CASE WHEN coalesce(m #>> '{files,spec.json}', '') !~ '^[0-9a-f]{64}$' THEN 'files.spec.json' END,
    CASE WHEN coalesce(m ->> 'requested_by', '') !~ '^[A-Za-z0-9][A-Za-z0-9._@-]{2,63}$' THEN 'requested_by' END,
    CASE WHEN jsonb_typeof(m -> 'requested_at') IS DISTINCT FROM 'string' THEN 'requested_at' END,
    CASE WHEN jsonb_typeof(m -> 'authors') IS DISTINCT FROM 'array'
              OR jsonb_path_exists(m, '$.authors[*] ? (@.type() != "string")') THEN 'authors' END,
    CASE WHEN jsonb_typeof(m -> 'note') IS DISTINCT FROM 'string' OR char_length(btrim(m ->> 'note')) NOT BETWEEN 5 AND 1000 THEN 'note' END,
    CASE WHEN jsonb_typeof(m -> 'uat_trial') IS DISTINCT FROM 'object' THEN 'uat_trial' END,
    CASE WHEN jsonb_typeof(m -> 'reviews') IS DISTINCT FROM 'object' THEN 'reviews' END,
    CASE WHEN jsonb_typeof(m -> 'protocol_document') IS DISTINCT FROM 'object' THEN 'protocol_document' END,
    CASE WHEN jsonb_typeof(m -> 'changes') IS DISTINCT FROM 'array' THEN 'changes' END,
    CASE WHEN jsonb_typeof(m -> 'recheck') IS DISTINCT FROM 'boolean' THEN 'recheck' END], NULL) END
$$;

-- 試験のロールを spec から写す（4 章・6 章・7.1、DS-01 5.2、design/open_items.md OI-A11。教育訓練は EDC の外。2026-12-19）
--   roles があれば、試験のロールを spec に合わせる（ない → 作る、違う → 直す、retired → 無効、retired を外す → 有効）。
--     試験にあって spec にないロールはエラー（ロールは消さず retired にする）。
--     施設単位にするロールに全施設の有効な付与があればエラー（取り消すか施設を指定し直してから公開する）。
--   roles がなければ何もせず null を返す（試験の作成時に入れた標準のロールのまま）。
--   p_apply = false なら書かずに変更の一覧だけを返す（本番の取り込みで、承認の前にエラーと影響を示す）。
--   返す値: {"roles": [{code, op, changed, grants}]}
--     op: create・update・deactivate・reactivate。grants はそのロールの有効な付与の数
--   権限が一覧にあるか・範囲・職務分離は、spec の検査（spec_lint と同じ規則。DS-03 7.1）で済んでいる。ここでは形と DB の整合だけを確かめる
CREATE FUNCTION edc_release_sync_access(p_study_id bigint, p_spec jsonb, p_apply boolean, p_reason text) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
  sr       jsonb;
  r        roles;
  v_code   text;
  v_codes  text[] := '{}';
  v_missing text;
  v_new    jsonb;
  v_old    jsonb;
  v_keys   text[];
  v_n      integer;
  v_id     bigint;
  v_op     text;
  v_out_r  jsonb := '[]';
  v_ev     jsonb := '[]';
BEGIN
  IF jsonb_typeof(p_spec) IS DISTINCT FROM 'object' OR NOT p_spec ? 'roles' THEN
    RETURN NULL;
  END IF;

  -- ロール: 形を確かめ、試験にあって spec にないロールを拒む
  IF p_spec ? 'roles' THEN
    IF jsonb_typeof(p_spec -> 'roles') IS DISTINCT FROM 'array' OR jsonb_array_length(p_spec -> 'roles') = 0 THEN
      RAISE EXCEPTION 'RELEASE_ACCESS_INVALID: spec の roles は 1 つ以上のロールの配列です' USING ERRCODE = 'check_violation';
    END IF;
    FOR sr IN SELECT x.value FROM jsonb_array_elements(p_spec -> 'roles') x LOOP
      v_code := sr ->> 'code';
      IF jsonb_typeof(sr) IS DISTINCT FROM 'object' OR coalesce(v_code, '') !~ '^[A-Z][A-Z0-9_]{1,29}$'
         OR jsonb_typeof(sr -> 'permissions') IS DISTINCT FROM 'array' OR jsonb_array_length(sr -> 'permissions') = 0
         OR jsonb_path_exists(sr, '$.permissions[*] ? (@.type() != "string")')
         OR coalesce(CASE jsonb_typeof(sr -> 'name') WHEN 'string' THEN sr #>> '{name}' WHEN 'object' THEN sr #>> '{name,ja}' END, '') = ''
         OR coalesce(jsonb_typeof(sr -> 'blinded'), 'boolean') <> 'boolean'
         OR coalesce(jsonb_typeof(sr -> 'site_scoped'), 'boolean') <> 'boolean' THEN
        RAISE EXCEPTION 'RELEASE_ACCESS_INVALID: spec の roles の % 番目が不正です', cardinality(v_codes) + 1 USING ERRCODE = 'check_violation';
      END IF;
      IF v_code = ANY (v_codes) THEN
        RAISE EXCEPTION 'RELEASE_ACCESS_INVALID: spec の roles にロール % が 2 回あります', v_code USING ERRCODE = 'check_violation';
      END IF;
      v_codes := v_codes || v_code;
    END LOOP;
    SELECT string_agg(x.code, '・' ORDER BY x.code) INTO v_missing
      FROM roles x WHERE x.study_id = p_study_id AND x.code <> ALL (v_codes);
    IF v_missing IS NOT NULL THEN
      RAISE EXCEPTION 'RELEASE_ACCESS_INVALID: 試験のロール % が spec の roles にありません（ロールは消さず retired にします）', v_missing
        USING ERRCODE = 'check_violation';
    END IF;

    FOR sr IN SELECT x.value FROM jsonb_array_elements(p_spec -> 'roles') x LOOP
      v_code := sr ->> 'code';
      v_new := jsonb_build_object(
        'name_ja', CASE jsonb_typeof(sr -> 'name') WHEN 'string' THEN sr #>> '{name}' ELSE sr #>> '{name,ja}' END,
        'name_en', CASE jsonb_typeof(sr -> 'name') WHEN 'object' THEN sr #>> '{name,en}' END,
        'permissions', (SELECT jsonb_agg(DISTINCT p ORDER BY p) FROM jsonb_array_elements_text(sr -> 'permissions') p),
        'blinded', coalesce((sr ->> 'blinded')::boolean, true),
        'site_scoped', coalesce((sr ->> 'site_scoped')::boolean, false),
        'active', NOT (sr ? 'retired'));
      SELECT * INTO r FROM roles x WHERE x.study_id = p_study_id AND x.code = v_code FOR UPDATE;
      IF NOT FOUND THEN
        v_out_r := v_out_r || jsonb_build_object('code', v_code, 'op', 'create', 'grants', 0);
        IF p_apply THEN
          INSERT INTO roles (study_id, code, name_ja, name_en, permissions, blinded, site_scoped, active)
          VALUES (p_study_id, v_code, v_new ->> 'name_ja', v_new ->> 'name_en',
                  ARRAY(SELECT jsonb_array_elements_text(v_new -> 'permissions')),
                  (v_new ->> 'blinded')::boolean, (v_new ->> 'site_scoped')::boolean, (v_new ->> 'active')::boolean)
          RETURNING id INTO v_id;
          v_ev := v_ev || jsonb_build_object('action', 'role.create', 'target_type', 'role', 'target_id', v_id, 'target_ref', v_code,
                                             'new_value', v_new, 'reason', p_reason);
        END IF;
        CONTINUE;
      END IF;
      v_old := jsonb_build_object('name_ja', r.name_ja, 'name_en', r.name_en,
                                  'permissions', (SELECT coalesce(jsonb_agg(DISTINCT p ORDER BY p), '[]') FROM unnest(r.permissions) p),
                                  'blinded', r.blinded, 'site_scoped', r.site_scoped, 'active', r.active);
      SELECT array_agg(k ORDER BY k) INTO v_keys FROM jsonb_object_keys(v_new) k WHERE v_new -> k IS DISTINCT FROM v_old -> k;
      CONTINUE WHEN v_keys IS NULL;
      IF (v_new ->> 'site_scoped')::boolean AND NOT r.site_scoped
         AND EXISTS (SELECT 1 FROM role_assignments a WHERE a.role_id = r.id AND a.revoked_at IS NULL AND a.site_id IS NULL) THEN
        RAISE EXCEPTION 'RELEASE_ACCESS_CONFLICT: ロール % を施設単位にできません。全施設の付与があります（取り消すか施設を指定し直してから公開します）',
          v_code USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      SELECT count(*) INTO v_n FROM role_assignments a WHERE a.role_id = r.id AND a.revoked_at IS NULL;
      v_op := CASE WHEN r.active AND NOT (v_new ->> 'active')::boolean THEN 'deactivate'
                   WHEN NOT r.active AND (v_new ->> 'active')::boolean THEN 'reactivate' ELSE 'update' END;
      v_out_r := v_out_r || jsonb_build_object('code', v_code, 'op', v_op, 'changed', to_jsonb(v_keys), 'grants', v_n);
      IF p_apply THEN
        UPDATE roles SET name_ja = v_new ->> 'name_ja', name_en = v_new ->> 'name_en',
                         permissions = ARRAY(SELECT jsonb_array_elements_text(v_new -> 'permissions')),
                         blinded = (v_new ->> 'blinded')::boolean, site_scoped = (v_new ->> 'site_scoped')::boolean,
                         active = (v_new ->> 'active')::boolean, updated_at = now(), lock_version = lock_version + 1
         WHERE id = r.id;
        v_ev := v_ev || jsonb_build_object('action', CASE v_op WHEN 'deactivate' THEN 'role.deactivate' ELSE 'role.update' END,
                                           'target_type', 'role', 'target_id', r.id, 'target_ref', v_code,
                                           'old_value', (SELECT jsonb_object_agg(k, v_old -> k) FROM unnest(v_keys) k),
                                           'new_value', (SELECT jsonb_object_agg(k, v_new -> k) FROM unnest(v_keys) k),
                                           'reason', p_reason);
      END IF;
    END LOOP;
  END IF;

  IF p_apply AND jsonb_array_length(v_ev) > 0 THEN
    PERFORM audit_append(p_study_id, v_ev);
  END IF;
  RETURN jsonb_build_object('roles', v_out_r);
END $$;

-- ---------------------------------------------------------------------
-- 9. 公開の申請の前提条件（決定 6、5.1）。release_plan(target: production) がそのまま返す
-- ---------------------------------------------------------------------
CREATE FUNCTION release_preconditions(p_study_id bigint, p_uat_version_id bigint)
RETURNS TABLE (name text, ok boolean, detail jsonb)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  u       study_versions;
  l       study_versions;
  b       study_versions;
  t       record;
  v_found boolean;
  v_pv    text;
  v_sha   text;
  v_reg   boolean;
  v_n     integer;
  v_pkg   text;
  v_st    text;
BEGIN
  SELECT * INTO u FROM study_versions v WHERE v.study_id = p_study_id AND v.id = p_uat_version_id AND v.kind = 'uat';
  l := edc_release_latest(p_study_id, 'uat');
  v_pv := u.spec_json #>> '{study,protocol,version}';
  v_sha := u.spec_json #>> '{study,protocol,sha256}';

  name := 'latest_uat';
  ok := u.id IS NOT NULL AND u.id = l.id;
  detail := jsonb_build_object('uat_seq', u.seq, 'latest_uat_seq', l.seq);
  RETURN NEXT;

  -- 公開版と同じ中身（変更 0 件）の申請は作らない（2026-12-13 のユーザーの選択）。最初の公開は対象外
  b := edc_release_latest(p_study_id, 'published');
  name := 'has_changes';
  ok := u.id IS NOT NULL AND (b.id IS NULL OR u.json_sha256 IS DISTINCT FROM b.json_sha256);
  detail := jsonb_build_object('base_label', b.version_label);
  RETURN NEXT;

  SELECT count(*) INTO v_n FROM spec_element_review_status s
   WHERE s.study_id = p_study_id AND s.version_id = u.based_on_id AND s.needs_review;
  name := 'ai_reviewed';
  ok := u.id IS NOT NULL AND v_n = 0;
  detail := jsonb_build_object('unreviewed', v_n);
  RETURN NEXT;

  SELECT cr.id, cr.mismatches, cr.evaluated INTO t FROM check_runs cr
   WHERE cr.study_id = p_study_id AND cr.kind = 'uat_trial' AND cr.status = 'done' AND cr.study_version_id = u.id
   ORDER BY cr.finished_at DESC, cr.id DESC LIMIT 1;
  v_found := FOUND;
  name := 'uat_trial';
  ok := v_found AND t.mismatches = 0;
  detail := CASE WHEN v_found THEN jsonb_build_object('check_run_id', t.id, 'evaluated', t.evaluated, 'mismatches', t.mismatches)
                 ELSE '{}'::jsonb END;
  RETURN NEXT;

  -- spec に原本の SHA-256（study.protocol.sha256）があれば、その版の使用可の本文のどれかと同じであること（DS-03 9 章。2026-12-14）
  name := 'protocol_document';
  v_reg := v_pv IS NOT NULL AND EXISTS (SELECT 1 FROM protocol_documents pd
                                         WHERE pd.study_id = p_study_id AND pd.doc_kind = 'protocol' AND pd.protocol_version = v_pv
                                           AND pd.scan_status = 'clean' AND pd.withdrawn_at IS NULL);
  ok := v_reg AND (v_sha IS NULL OR EXISTS (SELECT 1 FROM protocol_documents pd
                                             WHERE pd.study_id = p_study_id AND pd.doc_kind = 'protocol' AND pd.protocol_version = v_pv
                                               AND pd.scan_status = 'clean' AND pd.withdrawn_at IS NULL
                                               AND encode(pd.sha256, 'hex') = v_sha));
  detail := jsonb_build_object('protocol_version', v_pv, 'registered', v_reg, 'sha256', v_sha);
  RETURN NEXT;

  SELECT p.package_no INTO v_pkg FROM release_packages p WHERE p.study_id = p_study_id AND p.result IS NULL;
  name := 'no_pending_package';
  ok := v_pkg IS NULL;
  detail := jsonb_build_object('package', v_pkg);
  RETURN NEXT;

  SELECT st.status INTO v_st FROM studies st WHERE st.id = p_study_id;
  name := 'study_open';
  ok := v_st IS NOT NULL AND v_st NOT IN ('closed', 'archived');
  detail := jsonb_build_object('status', v_st);
  RETURN NEXT;
END $$;

-- ---------------------------------------------------------------------
-- 10. UAT 展開（4 章）。下書きの改訂（省略時は最新）から UAT 版を作り、UAT のすべてのフォームをその場で付け替える。UAT 版の ID を返す
--     p_changes: 前の UAT 版からの変更の一覧（公開版がある試験では分類つき）。フォームごとの分類を移行の記録に残す
-- ---------------------------------------------------------------------
CREATE FUNCTION release_deploy_uat(p_study_id bigint, p_draft_id bigint, p_note text, p_changes jsonb DEFAULT '[]') RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  d      study_versions;
  prev   study_versions;
  b      study_versions;
  v_st   text;
  v_seq  integer;
  v_id   bigint;
  o      record;
  r      record;
  v_n    integer := 0;
  v_unreviewed integer;
  v_oids text[] := '{}';
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_deploy_uat', 'uat', ARRAY['web', 'mcp'], 'release.request');
  SELECT st.status INTO v_st FROM studies st WHERE st.id = p_study_id;
  IF v_st IN ('closed', 'archived') THEN
    RAISE EXCEPTION 'release_deploy_uat: 試験の状態が % のため展開できません', v_st USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF char_length(btrim(coalesce(p_note, ''))) NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'release_deploy_uat: リリースの説明（5〜1000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO d FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind = 'draft' AND (p_draft_id IS NULL OR v.id = p_draft_id)
   ORDER BY v.seq DESC LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'release_deploy_uat: 展開する下書きの改訂がありません' USING ERRCODE = 'check_violation';
  END IF;
  b := edc_release_latest(p_study_id, 'published');
  PERFORM edc_release_changes_check(coalesce(p_changes, '[]'::jsonb), b.id IS NOT NULL);
  -- AI 支援要素のレビューが済んでいない下書きは UAT に展開しない（2026-12-12 のユーザーの決定。DS-03 決定 14。公開の前提条件
  -- ai_reviewed（5.1）より前で止める）
  SELECT count(*) INTO v_unreviewed FROM spec_element_review_status s
   WHERE s.study_id = p_study_id AND s.version_id = d.id AND s.needs_review;
  IF v_unreviewed > 0 THEN
    RAISE EXCEPTION 'release_deploy_uat: 未レビューの AI 支援要素が % 件あります。版の詳細の「AI の変更とレビュー」でレビューしてから展開します', v_unreviewed
      USING ERRCODE = 'check_violation';
  END IF;

  -- 試験の排他: 書き込み中（共有で持つ）が終わるのを待ち、付け替えが終わるまで次の書き込みを待たせる
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.lock.' || p_study_id, 0));
  prev := edc_release_latest(p_study_id, 'uat');
  v_seq := coalesce(prev.seq, 0) + 1;
  INSERT INTO study_versions (study_id, kind, seq, based_on_id, spec_version, spec_yaml, spec_json, yaml_sha256, json_sha256,
                              change_reason, source_documents, warnings)
  VALUES (p_study_id, 'uat', v_seq, d.id, d.spec_version, d.spec_yaml, d.spec_json, d.yaml_sha256, d.json_sha256,
          btrim(p_note), d.source_documents, d.warnings)
  RETURNING id INTO v_id;

  FOR o IN SELECT DISTINCT fi.form_oid FROM form_instances fi
            WHERE fi.study_id = p_study_id AND fi.study_version_id <> v_id ORDER BY fi.form_oid LOOP
    SELECT * INTO r FROM edc_release_retarget(p_study_id, v_id, o.form_oid);
    INSERT INTO release_migrations (study_id, version_id, form_oid, changed, migration, status, request_id,
                                    done_at, forms_migrated, held_form_ids, done_request_id)
    SELECT p_study_id, v_id, o.form_oid, c.form_oid IS NOT NULL, c.migration, 'done', edc_ctx('request_id'),
           clock_timestamp(), r.n, r.held, edc_ctx('request_id')
      FROM (SELECT 1) one
      LEFT JOIN edc_release_form_classes(p_changes, d.spec_json, prev.spec_json) c ON c.form_oid = o.form_oid;
    PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
      'action', 'release.migrate_form', 'target_type', 'study_version', 'target_id', v_id, 'target_ref', 'UAT#' || v_seq,
      'form_oid', o.form_oid,
      'new_value', jsonb_build_object('version_id', v_id, 'migration',
                                      (SELECT m.migration FROM release_migrations m
                                        WHERE m.study_id = p_study_id AND m.version_id = v_id AND m.form_oid = o.form_oid),
                                      'forms', r.n, 'held', cardinality(r.held)))));
    v_n := v_n + r.n;
    v_oids := v_oids || o.form_oid;
  END LOOP;

  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.deploy_uat', 'target_type', 'study_version', 'target_id', v_id, 'target_ref', 'UAT#' || v_seq,
    'new_value', jsonb_build_object('draft_id', d.id, 'draft_seq', d.seq, 'uat_seq', v_seq, 'forms', v_n, 'form_oids', to_jsonb(v_oids),
                                    'changes', jsonb_array_length(coalesce(p_changes, '[]'::jsonb))),
    'reason', btrim(p_note))));
  -- ロールを spec から写す（OI-A11。spec に roles がなければ何もしない）。展開の書き込みの最後に行う
  PERFORM edc_release_sync_access(p_study_id, d.spec_json, true, 'UAT#' || v_seq || ' の展開');
  RETURN v_id;
END $$;

-- ---------------------------------------------------------------------
-- 11. 公開の申請（5 章）。前提条件を確かめ、manifest を作ってパッケージを記録し、manifest を返す（アプリが JCS にして署名する）
-- ---------------------------------------------------------------------
CREATE FUNCTION release_build_package(p_study_id bigint, p_package_no text, p_uat_version_id bigint, p_note text,
                                      p_changes jsonb DEFAULT '[]') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  u        study_versions;
  dr       study_versions;
  b        study_versions;
  v_bad    text;
  v_from   integer := 0;
  v_label  text;
  v_pv     text;
  v_oid    text;
  v_login  text;
  v_auth   jsonb;
  v_trial  jsonb;
  v_rev    jsonb;
  v_doc    jsonb;
  m        jsonb;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_build_package', 'uat', ARRAY['web', 'mcp'], 'release.request');
  IF p_package_no IS NULL OR p_package_no !~ '^pkg_[0-9A-Z]{26}$' THEN
    RAISE EXCEPTION 'release_build_package: パッケージ ID % の形が不正です（pkg_ ＋ ULID）', p_package_no USING ERRCODE = 'check_violation';
  END IF;
  IF char_length(btrim(coalesce(p_note, ''))) NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'release_build_package: リリースの説明（5〜1000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO u FROM study_versions v WHERE v.study_id = p_study_id AND v.id = p_uat_version_id AND v.kind = 'uat';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'release_build_package: UAT 版 % がありません', p_uat_version_id USING ERRCODE = 'check_violation';
  END IF;
  SELECT string_agg(p.name, ', ' ORDER BY p.name) INTO v_bad FROM release_preconditions(p_study_id, u.id) p WHERE NOT p.ok;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'RELEASE_PRECONDITION: 公開の申請の前提条件を満たしません: %', v_bad USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  b := edc_release_latest(p_study_id, 'published');
  PERFORM edc_release_changes_check(coalesce(p_changes, '[]'::jsonb), b.id IS NOT NULL);

  -- 作成者の範囲（決定 2）: 前の公開版のもとの下書きより後の、この UAT 版の下書きまでの改訂
  SELECT * INTO dr FROM study_versions v WHERE v.study_id = p_study_id AND v.id = u.based_on_id;
  IF b.id IS NOT NULL THEN
    SELECT d.seq INTO v_from FROM study_versions bu JOIN study_versions d ON d.study_id = bu.study_id AND d.id = bu.based_on_id
     WHERE bu.study_id = p_study_id AND bu.id = b.based_on_id;
    v_from := coalesce(v_from, 0);
  END IF;
  SELECT coalesce(jsonb_agg(x.login ORDER BY x.login), '[]'::jsonb) INTO v_auth
    FROM (SELECT DISTINCT us.login FROM study_versions d JOIN users us ON us.id = d.created_by
           WHERE d.study_id = p_study_id AND d.kind = 'draft' AND d.seq > v_from AND d.seq <= dr.seq) x;
  SELECT jsonb_build_object('count', count(*), 'reviewers', coalesce(jsonb_agg(DISTINCT us.login ORDER BY us.login), '[]'::jsonb))
    INTO v_rev
    FROM spec_reviews r JOIN study_versions d ON d.study_id = r.study_id AND d.id = r.version_id JOIN users us ON us.id = r.reviewer_id
   WHERE r.study_id = p_study_id AND r.result = 'approved' AND d.kind = 'draft' AND d.seq > v_from AND d.seq <= dr.seq;
  SELECT jsonb_build_object('check_run_id', cr.id,
                            'finished_at', to_char(cr.finished_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
                            'evaluated', cr.evaluated, 'mismatches', cr.mismatches)
    INTO v_trial FROM check_runs cr
   WHERE cr.study_id = p_study_id AND cr.kind = 'uat_trial' AND cr.status = 'done' AND cr.study_version_id = u.id
   ORDER BY cr.finished_at DESC, cr.id DESC LIMIT 1;
  v_pv := u.spec_json #>> '{study,protocol,version}';
  -- 原本のファイルもパッケージに入れて本番で登録する（protocol/<SHA-256>。DS-03 9 章。2026-12-14 に日付を足した）
  SELECT jsonb_build_object('version', v_pv,
                            'documents', jsonb_agg(jsonb_build_object('file_name', pd.file_name, 'content_type', pd.content_type,
                                                                      'sha256', encode(pd.sha256, 'hex'),
                                                                      'document_date', pd.document_date) ORDER BY pd.content_type))
    INTO v_doc FROM protocol_documents pd
   WHERE pd.study_id = p_study_id AND pd.doc_kind = 'protocol' AND pd.protocol_version = v_pv
     AND pd.scan_status = 'clean' AND pd.withdrawn_at IS NULL;
  v_label := edc_release_next_label(b.version_label, b.spec_json #>> '{study,protocol,version}', v_pv);
  SELECT st.oid INTO v_oid FROM studies st WHERE st.id = p_study_id;
  SELECT us.login INTO v_login FROM users us WHERE us.id = edc_current_user_id();

  m := jsonb_build_object(
    'format', 'edcpkg/1',
    'package', p_package_no,
    'study', jsonb_build_object('oid', v_oid),
    'version', jsonb_build_object('expected_label', v_label, 'base_label', b.version_label, 'uat_seq', u.seq, 'draft_seq', dr.seq,
                                  'protocol_version', v_pv),
    'files', jsonb_build_object('spec.yaml', encode(u.yaml_sha256, 'hex'), 'spec.json', encode(u.json_sha256, 'hex')),
    'requested_by', v_login,
    'requested_at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'authors', v_auth,
    'note', btrim(p_note),
    'uat_trial', v_trial,
    'reviews', v_rev,
    'protocol_document', v_doc,
    'changes', coalesce(p_changes, '[]'::jsonb),
    'recheck', jsonb_path_exists(coalesce(p_changes, '[]'::jsonb), '$[*] ? (@.migration == "recheck")'));

  INSERT INTO release_packages (study_id, package_no, uat_version_id, base_version_id, expected_label, manifest,
                                created_by, channel, request_id, mcp_plan_id)
  VALUES (p_study_id, p_package_no, u.id, b.id, v_label, m,
          edc_current_user_id(), edc_ctx('channel'), edc_ctx('request_id'), edc_ctx('mcp_plan_id'));
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.package_build', 'target_type', 'release_package', 'target_ref', p_package_no,
    'target_id', (SELECT p.id FROM release_packages p WHERE p.package_no = p_package_no),
    'new_value', jsonb_build_object('package', p_package_no, 'uat_version_id', u.id, 'uat_seq', u.seq, 'expected_label', v_label,
                                    'base_label', b.version_label, 'authors', v_auth),
    'reason', btrim(p_note))));
  RETURN m;
END $$;

-- 送付の記録（5.2）。manifest.json（JCS）の SHA-256・鍵 ID・保存キー。1 回だけ。申請と同じ経路か、送付するワーカー（system）
CREATE FUNCTION release_package_sent(p_study_id bigint, p_package_no text, p_manifest_sha256 text, p_key_id text, p_storage_key text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  p release_packages;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_package_sent', 'uat', ARRAY['web', 'mcp', 'system'], 'release.request');
  IF coalesce(p_manifest_sha256, '') !~ '^[0-9a-f]{64}$' OR char_length(coalesce(p_key_id, '')) NOT BETWEEN 1 AND 2048
     OR char_length(coalesce(p_storage_key, '')) NOT BETWEEN 1 AND 1024 THEN
    RAISE EXCEPTION 'release_package_sent: SHA-256（16 進 64 桁）・鍵 ID・保存キーが要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO p FROM release_packages x WHERE x.study_id = p_study_id AND x.package_no = p_package_no FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'release_package_sent: パッケージ % がありません', p_package_no USING ERRCODE = 'check_violation';
  END IF;
  IF p.sent_at IS NOT NULL OR p.result IS NOT NULL THEN
    RAISE EXCEPTION 'release_package_sent: 送付又は結果を記録済みのパッケージです' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  UPDATE release_packages
     SET manifest_sha256 = decode(p_manifest_sha256, 'hex'), key_id = p_key_id, storage_key = p_storage_key,
         sent_by = edc_current_user_id(), sent_at = clock_timestamp(), sent_request_id = edc_ctx('request_id')
   WHERE id = p.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.package_send', 'target_type', 'release_package', 'target_id', p.id, 'target_ref', p.package_no,
    'new_value', jsonb_build_object('manifest_sha256', p_manifest_sha256, 'key_id', p_key_id, 'storage_key', p_storage_key))));
END $$;

-- ---------------------------------------------------------------------
-- 12. UAT 側の結果の記録（9 章、決定 10）。published なら UAT 側の公開版を作り、その ID を返す（rejected は null）
--     本番の結果の知らせをシステムが記録する release_package_receive_result（2026-12-13）と、届かないときに画面で人が記録する
--     release_package_record_result がある。どちらも edc_release_record_result（アプリには与えない）で記録する
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_release_record_result(p_study_id bigint, p_package_no text, p_result text, p_label text, p_comment text,
                                          p_source text, p_receipt_sha256 text, p_key_id text, p_decided_by text,
                                          p_decided_at timestamptz)
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  p    release_packages;
  u    study_versions;
  b    study_versions;
  v_id bigint;
BEGIN
  IF p_result IS NULL OR p_result NOT IN ('published', 'rejected') THEN
    RAISE EXCEPTION 'release_package_record_result: 結果は published か rejected です' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO p FROM release_packages x WHERE x.study_id = p_study_id AND x.package_no = p_package_no FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'release_package_record_result: パッケージ % がありません', p_package_no USING ERRCODE = 'check_violation';
  END IF;
  IF p.result IS NOT NULL THEN
    RAISE EXCEPTION 'RELEASE_RESULT_RECORDED: 結果は記録済みです（%）', p.result USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF char_length(btrim(coalesce(p_comment, ''))) > 1000 THEN
    RAISE EXCEPTION 'release_package_record_result: コメントは 1000 文字までです' USING ERRCODE = 'check_violation';
  END IF;

  IF p_result = 'published' THEN
    IF p.sent_at IS NULL THEN
      RAISE EXCEPTION 'RELEASE_NOT_SENT: 送付を記録していないパッケージは公開済みにできません' USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    IF p_label IS DISTINCT FROM p.expected_label THEN
      RAISE EXCEPTION 'RELEASE_LABEL_MISMATCH: 版の番号 % がパッケージの番号 % と違います（本番の承認記録を確かめてください）',
        p_label, p.expected_label USING ERRCODE = 'check_violation';
    END IF;
    b := edc_release_latest(p_study_id, 'published');
    IF b.id IS DISTINCT FROM p.base_version_id THEN
      RAISE EXCEPTION 'RELEASE_BASE_MISMATCH: パッケージの作成後に UAT 側の公開版が変わっています' USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    SELECT * INTO u FROM study_versions v WHERE v.study_id = p_study_id AND v.id = p.uat_version_id;
    INSERT INTO study_versions (study_id, kind, seq, version_label, based_on_id, spec_version, spec_yaml, spec_json,
                                yaml_sha256, json_sha256, change_reason, source_documents, warnings)
    VALUES (p_study_id, 'published', coalesce(b.seq, 0) + 1, p_label, u.id, u.spec_version, u.spec_yaml, u.spec_json,
            u.yaml_sha256, u.json_sha256, p.manifest ->> 'note', u.source_documents, u.warnings)
    RETURNING id INTO v_id;
  ELSIF char_length(btrim(coalesce(p_comment, ''))) < 5 THEN
    RAISE EXCEPTION 'release_package_record_result: 却下・不着の記録にはコメント（5 文字以上）が要ります' USING ERRCODE = 'check_violation';
  END IF;

  UPDATE release_packages
     SET result = p_result, result_label = CASE WHEN p_result = 'published' THEN p_label END,
         result_comment = nullif(btrim(coalesce(p_comment, '')), ''), published_version_id = v_id,
         result_by = edc_current_user_id(), result_at = clock_timestamp(), result_request_id = edc_ctx('request_id'),
         result_source = p_source, result_receipt_sha256 = decode(p_receipt_sha256, 'hex'), result_key_id = p_key_id,
         result_decided_by = p_decided_by, result_decided_at = p_decided_at
   WHERE id = p.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.package_result', 'target_type', 'release_package', 'target_id', p.id, 'target_ref', p.package_no,
    'new_value', jsonb_strip_nulls(jsonb_build_object(
                   'result', p_result, 'label', CASE WHEN p_result = 'published' THEN p_label END, 'published_version_id', v_id,
                   'source', p_source, 'receipt_sha256', p_receipt_sha256, 'key_id', p_key_id, 'decided_by', p_decided_by,
                   'decided_at', to_char(p_decided_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))),
    'reason', nullif(btrim(coalesce(p_comment, '')), ''))));
  RETURN v_id;
END $$;

-- 画面で人が記録する（本番の結果の知らせが届かないとき）。権限 release.request
CREATE FUNCTION release_package_record_result(p_study_id bigint, p_package_no text, p_result text, p_label text, p_comment text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_package_record_result', 'uat', ARRAY['web'], 'release.request');
  RETURN edc_release_record_result(p_study_id, p_package_no, p_result, p_label, p_comment, 'manual', NULL, NULL, NULL, NULL);
END $$;

-- 本番の結果の知らせを記録する（システム。署名はアプリが本番の公開鍵で検証し、鍵 ID と本文の SHA-256 を渡す）
CREATE FUNCTION release_package_receive_result(p_study_id bigint, p_package_no text, p_result text, p_label text, p_comment text,
                                               p_receipt_sha256 text, p_key_id text, p_decided_by text, p_decided_at timestamptz)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_package_receive_result', 'uat', ARRAY['system'], NULL);
  IF coalesce(p_receipt_sha256, '') !~ '^[0-9a-f]{64}$' OR char_length(coalesce(p_key_id, '')) NOT BETWEEN 1 AND 2048
     OR p_decided_at IS NULL OR (p_decided_by IS NOT NULL AND p_decided_by !~ '^[A-Za-z0-9][A-Za-z0-9._@-]{2,63}$') THEN
    RAISE EXCEPTION 'release_package_receive_result: 結果の知らせの SHA-256（16 進 64 桁）・鍵 ID・決めた日時が要ります'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN edc_release_record_result(p_study_id, p_package_no, p_result, p_label, p_comment, 'receipt', p_receipt_sha256, p_key_id,
                                   p_decided_by, p_decided_at);
END $$;

-- ---------------------------------------------------------------------
-- 13. 本番の取り込み（6 章）。ワーカー（経路 system）が呼ぶ。署名はアプリが検証し、鍵 ID を渡す。申請の ID を返す
--     p_spec_yaml・p_spec_json は受け取ったファイルのテキスト（そのバイト列の SHA-256 を manifest の files と照合する）
-- ---------------------------------------------------------------------
CREATE FUNCTION release_import(p_study_id bigint, p_manifest text, p_spec_yaml text, p_spec_json text, p_key_id text, p_storage_key text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  m        jsonb;
  s        jsonb;
  v_bad    text[];
  v_oid    text;
  b        study_versions;
  v_pv     text;
  v_label  text;
  v_chg    jsonb;
  v_impact jsonb;
  v_access jsonb;
  v_cr     bigint;
  v_id     bigint;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_import', 'production', ARRAY['system'], NULL);
  IF char_length(coalesce(p_key_id, '')) NOT BETWEEN 1 AND 2048 OR char_length(coalesce(p_storage_key, '')) NOT BETWEEN 1 AND 1024 THEN
    RAISE EXCEPTION 'release_import: 署名を検証した鍵 ID と保存キーが要ります' USING ERRCODE = 'check_violation';
  END IF;
  -- manifest の形
  BEGIN
    m := p_manifest::jsonb;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'RELEASE_MANIFEST_INVALID: manifest.json が JSON ではありません' USING ERRCODE = 'check_violation';
  END;
  v_bad := edc_release_manifest_problems(m);
  IF cardinality(v_bad) > 0 OR octet_length(p_manifest) > 4194304 THEN
    RAISE EXCEPTION 'RELEASE_MANIFEST_INVALID: manifest の不正なキー: %', array_to_string(v_bad, ', ') USING ERRCODE = 'check_violation';
  END IF;
  -- 同じパッケージは 1 回だけ
  IF EXISTS (SELECT 1 FROM release_imports i WHERE i.package_no = m ->> 'package') THEN
    RAISE EXCEPTION 'RELEASE_DUPLICATE: パッケージ % は取り込み済みです', m ->> 'package' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- ハッシュ: 受け取ったバイト列が manifest の files と一致する
  IF encode(sha256(convert_to(coalesce(p_spec_yaml, ''), 'UTF8')), 'hex') <> m #>> '{files,spec.yaml}'
     OR encode(sha256(convert_to(coalesce(p_spec_json, ''), 'UTF8')), 'hex') <> m #>> '{files,spec.json}' THEN
    RAISE EXCEPTION 'RELEASE_HASH_MISMATCH: 受け取ったファイルが manifest と違います' USING ERRCODE = 'check_violation';
  END IF;
  BEGIN
    s := p_spec_json::jsonb;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'RELEASE_MANIFEST_INVALID: spec.json が JSON ではありません' USING ERRCODE = 'check_violation';
  END;
  IF jsonb_typeof(s) IS DISTINCT FROM 'object' OR jsonb_typeof(s -> 'spec_version') IS DISTINCT FROM 'string'
     OR octet_length(p_spec_yaml) > 2097152 THEN
    RAISE EXCEPTION 'RELEASE_MANIFEST_INVALID: spec.json に spec_version がないか、spec.yaml が大きすぎます' USING ERRCODE = 'check_violation';
  END IF;
  v_pv := s #>> '{study,protocol,version}';
  IF v_pv IS DISTINCT FROM m #>> '{version,protocol_version}' THEN
    RAISE EXCEPTION 'RELEASE_MANIFEST_INVALID: spec の study.protocol.version（%）が manifest（%）と違います', v_pv, m #>> '{version,protocol_version}'
      USING ERRCODE = 'check_violation';
  END IF;
  -- 試験
  SELECT st.oid INTO v_oid FROM studies st WHERE st.id = p_study_id;
  IF m #>> '{study,oid}' IS DISTINCT FROM v_oid OR s #>> '{study,oid}' IS DISTINCT FROM v_oid THEN
    RAISE EXCEPTION 'RELEASE_STUDY_MISMATCH: パッケージの試験（manifest %、spec %）がこの試験（%）と違います',
      m #>> '{study,oid}', s #>> '{study,oid}', v_oid USING ERRCODE = 'check_violation';
  END IF;
  -- 承認待ちの申請・終わっていない移行
  IF EXISTS (SELECT 1 FROM change_requests c WHERE c.study_id = p_study_id AND c.kind = 'publish' AND c.status = 'pending') THEN
    RAISE EXCEPTION 'RELEASE_PENDING: 承認待ちの公開の申請があります' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF EXISTS (SELECT 1 FROM release_migrations g WHERE g.study_id = p_study_id AND g.status = 'pending') THEN
    RAISE EXCEPTION 'RELEASE_MIGRATION_PENDING: 前の公開の移行が終わっていません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 基準と番号: UAT 側の記録漏れ・取り違えをここで止める
  b := edc_release_latest(p_study_id, 'published');
  v_label := edc_release_next_label(b.version_label, b.spec_json #>> '{study,protocol,version}', v_pv);
  IF m #>> '{version,base_label}' IS DISTINCT FROM b.version_label OR m #>> '{version,expected_label}' IS DISTINCT FROM v_label THEN
    RAISE EXCEPTION 'RELEASE_BASE_MISMATCH: パッケージの基準 %・番号 % が本番（基準 %・次の番号 %）と合いません',
      coalesce(m #>> '{version,base_label}', 'なし'), m #>> '{version,expected_label}', coalesce(b.version_label, 'なし'), v_label
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 変更の一覧と移行の可否
  v_chg := m -> 'changes';
  PERFORM edc_release_changes_check(v_chg, b.id IS NOT NULL);
  IF (m -> 'recheck') <> to_jsonb(jsonb_path_exists(v_chg, '$[*] ? (@.migration == "recheck")')) THEN
    RAISE EXCEPTION 'RELEASE_CHANGES_INVALID: manifest の recheck が変更の一覧と合いません' USING ERRCODE = 'check_violation';
  END IF;
  IF b.id IS NOT NULL AND jsonb_path_exists(v_chg, '$[*] ? (@.migration == "not_allowed")') THEN
    RAISE EXCEPTION 'RELEASE_NOT_MIGRATABLE: 公開版がある試験で、移行できない変更があります' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 影響の集計と申請。ロールの変更は書かずに確かめ、影響に入れる（承認者が見て署名する。OI-A11）
  v_impact := release_impact(p_study_id, v_chg, s, b.spec_json);
  v_access := edc_release_sync_access(p_study_id, s, false, NULL);
  IF v_access IS NOT NULL THEN
    v_impact := v_impact || jsonb_build_object('access', v_access);
  END IF;
  INSERT INTO change_requests (study_id, kind, summary, payload, payload_sha256, change_reason)
  VALUES (p_study_id, 'publish',
          jsonb_build_object('package', m ->> 'package', 'version_label', v_label, 'base_label', b.version_label,
                             'requested_by', m ->> 'requested_by', 'impact', v_impact -> 'total'),
          m, sha256(convert_to(p_manifest, 'UTF8')), btrim(m ->> 'note'))
  RETURNING id INTO v_cr;
  INSERT INTO release_imports (study_id, package_no, change_request_id, manifest_text, manifest, manifest_sha256, spec_version,
                               spec_yaml, spec_json, yaml_sha256, json_sha256, key_id, storage_key, version_label, base_version_id,
                               impact, imported_by, request_id)
  VALUES (p_study_id, m ->> 'package', v_cr, p_manifest, m, sha256(convert_to(p_manifest, 'UTF8')), s ->> 'spec_version',
          p_spec_yaml, s, sha256(convert_to(p_spec_yaml, 'UTF8')), sha256(convert_to(p_spec_json, 'UTF8')), p_key_id, p_storage_key,
          v_label, b.id, v_impact, edc_current_user_id(), edc_ctx('request_id'))
  RETURNING id INTO v_id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.import', 'target_type', 'change_request', 'target_id', v_cr, 'target_ref', m ->> 'package',
    'new_value', jsonb_build_object('import_id', v_id, 'package', m ->> 'package', 'version_label', v_label, 'base_label', b.version_label,
                                    'manifest_sha256', encode(sha256(convert_to(p_manifest, 'UTF8')), 'hex'), 'key_id', p_key_id,
                                    'impact', v_impact -> 'total'))));
  RETURN v_cr;
END $$;

-- ---------------------------------------------------------------------
-- 14. 承認（7.1）。画面・人だけ。職務分離・再認証・署名・公開版・移行の記録。公開版の ID を返す
-- ---------------------------------------------------------------------
CREATE FUNCTION release_approve(p_study_id bigint, p_change_request_id bigint, p_reauth_id bigint, p_comment text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  c       change_requests;
  i       release_imports;
  b       study_versions;
  u       record;
  r       signature_reauths;
  v_hash  bytea;
  v_ver   bigint;
  v_sig   bigint;
  v_n     integer;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_approve', 'production', ARRAY['web'], 'release.approve');
  IF p_comment IS NOT NULL AND char_length(btrim(p_comment)) > 1000 THEN
    RAISE EXCEPTION 'release_approve: コメントは 1000 文字までです' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO c FROM change_requests x WHERE x.study_id = p_study_id AND x.id = p_change_request_id FOR UPDATE;
  IF NOT FOUND OR c.kind <> 'publish' THEN
    RAISE EXCEPTION 'release_approve: 公開の申請 % がありません', p_change_request_id USING ERRCODE = 'check_violation';
  END IF;
  IF c.status <> 'pending' THEN
    RAISE EXCEPTION 'release_approve: 決定済み（%）の申請です', c.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT * INTO i FROM release_imports x WHERE x.study_id = p_study_id AND x.change_request_id = c.id FOR UPDATE;
  -- 職務分離（決定 2）: 申請者・作成者とログイン ID で照合する（本番は UAT と DB が別のため）。承認者の前のログイン ID とも照合する
  -- （メールの変更でログイン ID が変わる。DS-02 3.1。2026-12-19）
  SELECT x.login, x.name_ja || coalesce(' (' || x.name_en || ')', '') AS name INTO u FROM users x WHERE x.id = edc_current_user_id();
  IF EXISTS (SELECT 1 FROM (SELECT i.manifest ->> 'requested_by' AS l
                            UNION ALL SELECT a FROM jsonb_array_elements_text(i.manifest -> 'authors') a) m
              WHERE m.l IS NOT NULL AND edc_current_user_id() IN (SELECT edc_login_user_ids(m.l))) THEN
    RAISE EXCEPTION 'SOD_VIOLATION: 公開の申請者・定義の作成者（%）は承認できません', u.login USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- 基準の再確認
  b := edc_release_latest(p_study_id, 'published');
  IF b.id IS DISTINCT FROM i.base_version_id THEN
    RAISE EXCEPTION 'RELEASE_BASE_MISMATCH: 取り込みの後に本番の公開版が変わっています' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  r := edc_consume_reauth(p_reauth_id);

  -- 試験の排他: 承認の前に始まった書き込みを終わらせ、後の書き込みは新しい版を見て判定させる（8.2）
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.lock.' || p_study_id, 0));
  INSERT INTO study_versions (study_id, kind, seq, version_label, based_on_id, spec_version, spec_yaml, spec_json,
                              yaml_sha256, json_sha256, change_reason)
  VALUES (p_study_id, 'published', coalesce(b.seq, 0) + 1, i.version_label, NULL, i.spec_version, i.spec_yaml, i.spec_json,
          i.yaml_sha256, i.json_sha256, btrim(i.manifest ->> 'note'))
  RETURNING id INTO v_ver;

  -- 署名（承認者が見た内容: パッケージ・manifest の SHA-256・番号・影響）
  v_hash := sha256(convert_to(jsonb_build_object('package', i.package_no, 'manifest_sha256', encode(i.manifest_sha256, 'hex'),
                                                 'version_label', i.version_label, 'impact', i.impact)::text, 'UTF8'));
  INSERT INTO release_approvals (study_id, import_id, change_request_id, version_id, version_label, meaning, signer_id, signer_login,
                                 signer_name, content_sha256, reauth_id, reauth_kind, comment, request_id)
  VALUES (p_study_id, i.id, c.id, v_ver, i.version_label, 'approval', edc_current_user_id(), u.login, u.name, v_hash, r.id, r.kind,
          nullif(btrim(coalesce(p_comment, '')), ''), edc_ctx('request_id'))
  RETURNING id INTO v_sig;
  UPDATE change_requests SET status = 'approved', decision_comment = nullif(btrim(coalesce(p_comment, '')), '') WHERE id = c.id;
  UPDATE release_imports SET published_version_id = v_ver WHERE id = i.id;

  -- 既存のフォームがある OID ごとに移行を pending で作る（変更の分類は前の公開版との差）
  INSERT INTO release_migrations (study_id, version_id, form_oid, changed, migration, request_id)
  SELECT p_study_id, v_ver, o.form_oid, cl.form_oid IS NOT NULL, cl.migration, edc_ctx('request_id')
    FROM (SELECT DISTINCT fi.form_oid FROM form_instances fi WHERE fi.study_id = p_study_id AND fi.study_version_id <> v_ver) o
    LEFT JOIN edc_release_form_classes(i.manifest -> 'changes', i.spec_json, b.spec_json) cl ON cl.form_oid = o.form_oid;
  GET DIAGNOSTICS v_n = ROW_COUNT;

  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.approve', 'target_type', 'change_request', 'target_id', c.id, 'target_ref', i.version_label,
    'new_value', jsonb_build_object('version_id', v_ver, 'version_label', i.version_label, 'package', i.package_no,
                                    'approval_id', v_sig, 'meaning', 'approval', 'signer_name', u.name,
                                    'content_sha256', encode(v_hash, 'hex'), 'reauth_kind', r.kind,
                                    'impact', i.impact -> 'total', 'migrations', v_n),
    'reason', nullif(btrim(coalesce(p_comment, '')), ''))));
  -- ロールを spec から写す（OI-A11）。承認者の権限を使う書き込みの後に行う（ロールの変更で承認者の付与が効かなくなることがある）。
  -- 取り込みの後に付与が変わり、施設単位にできなくなっていれば、ここでエラーになる
  PERFORM edc_release_sync_access(p_study_id, i.spec_json, true, i.version_label || ' の公開の承認');
  RETURN v_ver;
END $$;

-- 却下（7.2）。画面・人、release.approve、コメント 5 文字以上。職務分離はかけない
CREATE FUNCTION release_reject(p_study_id bigint, p_change_request_id bigint, p_comment text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  c change_requests;
  i release_imports;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_reject', 'production', ARRAY['web'], 'release.approve');
  IF char_length(btrim(coalesce(p_comment, ''))) NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'release_reject: 却下の理由（5〜1000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO c FROM change_requests x WHERE x.study_id = p_study_id AND x.id = p_change_request_id FOR UPDATE;
  IF NOT FOUND OR c.kind <> 'publish' THEN
    RAISE EXCEPTION 'release_reject: 公開の申請 % がありません', p_change_request_id USING ERRCODE = 'check_violation';
  END IF;
  IF c.status <> 'pending' THEN
    RAISE EXCEPTION 'release_reject: 決定済み（%）の申請です', c.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT * INTO i FROM release_imports x WHERE x.study_id = p_study_id AND x.change_request_id = c.id;
  UPDATE change_requests SET status = 'rejected', decision_comment = btrim(p_comment) WHERE id = c.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.reject', 'target_type', 'change_request', 'target_id', c.id, 'target_ref', i.version_label,
    'new_value', jsonb_build_object('package', i.package_no, 'version_label', i.version_label),
    'reason', btrim(p_comment))));
END $$;

-- UAT への結果の知らせの送付の記録（9 章。2026-12-13）。承認・却下の後、アプリが本文を JCS にして本番の鍵で署名し、UAT の結果の
-- 受け取り箱に置いてから記録する（本文の SHA-256・鍵 ID・保存キー）。1 回だけ。承認・却下した人の画面か、送り直す画面・ワーカー
CREATE FUNCTION release_result_sent(p_study_id bigint, p_change_request_id bigint, p_sha256 text, p_key_id text, p_storage_key text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  i release_imports;
  c change_requests;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_result_sent', 'production', ARRAY['web', 'system'], 'release.approve');
  IF coalesce(p_sha256, '') !~ '^[0-9a-f]{64}$' OR char_length(coalesce(p_key_id, '')) NOT BETWEEN 1 AND 2048
     OR char_length(coalesce(p_storage_key, '')) NOT BETWEEN 1 AND 1024 THEN
    RAISE EXCEPTION 'release_result_sent: SHA-256（16 進 64 桁）・鍵 ID・保存キーが要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO i FROM release_imports x WHERE x.study_id = p_study_id AND x.change_request_id = p_change_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'release_result_sent: 公開の申請 % がありません', p_change_request_id USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO c FROM change_requests x WHERE x.study_id = p_study_id AND x.id = p_change_request_id;
  IF c.status NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'release_result_sent: 承認か却下が決まっていない申請です' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF i.result_sent_at IS NOT NULL THEN
    RAISE EXCEPTION 'RELEASE_RESULT_SENT: 結果の知らせは送付済みです' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  UPDATE release_imports
     SET result_sha256 = decode(p_sha256, 'hex'), result_key_id = p_key_id, result_storage_key = p_storage_key,
         result_sent_by = edc_current_user_id(), result_sent_at = clock_timestamp(), result_request_id = edc_ctx('request_id')
   WHERE id = i.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.result_send', 'target_type', 'change_request', 'target_id', c.id, 'target_ref', i.package_no,
    'new_value', jsonb_build_object('package', i.package_no, 'result', c.status, 'sha256', p_sha256, 'key_id', p_key_id,
                                    'storage_key', p_storage_key))));
END $$;

-- ---------------------------------------------------------------------
-- 15. 既存フォームの移行（8 章）。フォーム（OID）1 つを 1 トランザクションで。ワーカー（経路 system）が呼ぶ。付け替えた数を返す
-- ---------------------------------------------------------------------
CREATE FUNCTION release_migrate_form(p_study_id bigint, p_version_id bigint, p_form_oid text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  g release_migrations;
  r record;
  v text;
BEGIN
  PERFORM edc_release_check(p_study_id, 'release_migrate_form', 'production', ARRAY['system'], NULL);
  SELECT * INTO g FROM release_migrations x
   WHERE x.study_id = p_study_id AND x.version_id = p_version_id AND x.form_oid = p_form_oid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'release_migrate_form: 版 % のフォーム % の移行がありません', p_version_id, p_form_oid USING ERRCODE = 'check_violation';
  END IF;
  IF g.status <> 'pending' THEN
    RAISE EXCEPTION 'release_migrate_form: 移行は終わっています' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT x.version_label INTO v FROM study_versions x WHERE x.study_id = p_study_id AND x.id = p_version_id;
  SELECT * INTO r FROM edc_release_retarget(p_study_id, p_version_id, p_form_oid);
  UPDATE release_migrations
     SET status = 'done', done_at = clock_timestamp(), forms_migrated = r.n, held_form_ids = r.held, done_request_id = edc_ctx('request_id')
   WHERE id = g.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'release.migrate_form', 'target_type', 'study_version', 'target_id', p_version_id, 'target_ref', v,
    'form_oid', p_form_oid,
    'new_value', jsonb_build_object('version_id', p_version_id, 'migration', g.migration, 'forms', r.n, 'held', cardinality(r.held),
                                    'held_form_ids', to_jsonb(r.held)))));
  RETURN r.n;
END $$;

-- ---------------------------------------------------------------------
-- 16. 版の履歴と承認記録（11 章、URS-REL-006）。DS-12 が CSV・PDF を出す
-- ---------------------------------------------------------------------
CREATE VIEW release_version_history WITH (security_invoker = true) AS
SELECT v.study_id, v.id AS version_id, v.kind, v.seq, v.version_label, v.created_at, v.change_reason,
       cu.login AS created_by_login,
       d.seq AS draft_seq,
       coalesce(i.package_no, p.package_no) AS package_no,
       encode(coalesce(i.manifest_sha256, p.manifest_sha256), 'hex') AS manifest_sha256,
       coalesce(i.manifest, p.manifest) ->> 'requested_by' AS requested_by,
       coalesce(i.manifest, p.manifest) -> 'authors' AS authors,
       a.signer_name AS approver_name, a.signer_login AS approver_login, a.signed_at AS approved_at,
       encode(a.content_sha256, 'hex') AS approval_sha256, a.comment AS approval_comment,
       i.impact -> 'total' AS impact_total,
       mg.done AS migrations_done, mg.total AS migrations_total
  FROM study_versions v
  JOIN users cu ON cu.id = v.created_by
  LEFT JOIN study_versions d ON d.study_id = v.study_id AND d.id = v.based_on_id AND v.kind = 'uat'
  LEFT JOIN release_imports i ON i.study_id = v.study_id AND i.published_version_id = v.id
  LEFT JOIN release_packages p ON p.study_id = v.study_id AND p.published_version_id = v.id
  LEFT JOIN release_approvals a ON a.study_id = v.study_id AND a.version_id = v.id
  LEFT JOIN LATERAL (SELECT count(*) FILTER (WHERE g.status = 'done')::integer AS done, count(*)::integer AS total
                       FROM release_migrations g WHERE g.study_id = v.study_id AND g.version_id = v.id) mg ON true
 WHERE v.kind IN ('uat', 'published');

-- ---------------------------------------------------------------------
-- 17. RLS（試験ごと）
-- ---------------------------------------------------------------------
ALTER TABLE release_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE release_packages FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON release_packages
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE release_imports ENABLE ROW LEVEL SECURITY;
ALTER TABLE release_imports FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON release_imports
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE release_approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE release_approvals FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON release_approvals
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE release_migrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE release_migrations FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON release_migrations
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

-- ---------------------------------------------------------------------
-- 18. 権限。書くのは関数だけ。部品（edc_release_check・edc_release_retarget・edc_release_changes_check・
--     edc_release_manifest_problems・edc_release_sync_access・release_impact）は与えない。edc_unblinded には与えない
-- ---------------------------------------------------------------------
GRANT SELECT ON release_packages, release_imports, release_approvals, release_migrations, release_version_history TO edc_app;
GRANT EXECUTE ON FUNCTION edc_release_latest(bigint, text), edc_release_next_label(text, text, text), edc_release_rank(text),
                          edc_release_change_forms(text, jsonb, jsonb), edc_release_form_classes(jsonb, jsonb, jsonb),
                          release_preconditions(bigint, bigint),
                          release_deploy_uat(bigint, bigint, text, jsonb), release_build_package(bigint, text, bigint, text, jsonb),
                          release_package_sent(bigint, text, text, text, text),
                          release_package_record_result(bigint, text, text, text, text),
                          release_package_receive_result(bigint, text, text, text, text, text, text, text, timestamptz),
                          release_import(bigint, text, text, text, text, text), release_approve(bigint, bigint, bigint, text),
                          release_reject(bigint, bigint, text), release_result_sent(bigint, bigint, text, text, text),
                          release_migrate_form(bigint, bigint, text) TO edc_app;

COMMIT;
RESET ROLE;
