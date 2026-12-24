-- =====================================================================
-- 13_archive.sql  試験の終了・アーカイブ・DB からの削除・廃棄（DS-13）
--
-- 実行: 12_exports.sql の後に、edc_migrator で接続し SET ROLE edc_owner の下で。
-- 対象: PostgreSQL 17
-- 流れ（DS-13 3 章）:
--   終了の申請 → 別人の承認（電子署名）→ 試験は closed、アーカイブの依頼（requested）
--   → ワーカーがアーカイブを作る: REPEATABLE READ で archive_start → archive_table_rows（行を読んで S3 に書く）→ コミット
--     → READ COMMITTED で archive_finish（DB が要約値を計算し直して照合し、監査証跡を書く）
--   → 非盲検の部分（edc_unblinded。unblinded.archive_unblinded_rows → unblinded.archive_unblinded_finish）
--   → 独立した検証ツールの結果（archive_record_verification）
--   → 確定の申請 → 別人の承認（電子署名。DB からの削除の承認を兼ねる）→ 試験は archived
--   → Object Lock の保持期限を保存期間の満了日へ延ばす（archive_record_object_lock）
--   → 管理タスク（edc_migrator。アプリのロールは実行できない）が DB から削除:
--     archive_purge_begin（照合）→ archive_purge_steps の文（区画の DETACH … CONCURRENTLY と移動）
--     → 追補（アーカイブの後の監査証跡・アクセスログ）を S3 に書く → archive_purge_finish（照合して削除）
--   → （要れば）保存期間の延長の申請 → 別人の承認（電子署名）→ Object Lock の保持期限を延ばし直す（archive_object_lock_due）
--   → 保存期間の満了前の通知 → 廃棄の申請 → 別人の承認（電子署名）→ S3 から削除（archive_record_disposal）
-- 終了の後も、付与の取り消しだけはできる（アーカイブの作成中・DB からの削除の途中を除く）。付与の最終の状態と利用者の一覧は追補に入れる
-- 要約値（7.3）: 表の行を主キー順に row_to_json の文字列にし、10,000 行ずつの塊の SHA-256 を順につないだものの SHA-256。
--   ワーカーは DB が返す行の文字列をそのまま書くため、ファイルからも同じ値を計算できる（独立した検証ツール）。
--   表と監査証跡のファイルは圧縮しない UTF-8 のテキスト（1 行 1 レコード、改行 LF）。保存期間の後でも特別な道具なしで読める（7.2）
-- エラーの SQLSTATE: 23514 = 規則違反（入力の形）、42501 = 権限・経路・再認証、55000 = 状態が合わない
--   メッセージの先頭が DS-13 15 章のコード（LIFECYCLE_STATE など）。画面はこれで文言を選ぶ。
-- =====================================================================
\set ON_ERROR_STOP on
SET ROLE edc_owner;
SET client_min_messages = warning;
BEGIN;

-- ---------------------------------------------------------------------
-- 1. 試験の状態（4 章）: setup → active → closed（⇄ active）→ archived → disposed
-- ---------------------------------------------------------------------
ALTER TABLE studies ADD COLUMN closed_at timestamptz, ADD COLUMN retain_until date,
                    ADD COLUMN archived_at timestamptz, ADD COLUMN disposed_at timestamptz;
COMMENT ON COLUMN studies.retain_until IS '保存期間の満了日（終了の承認日（日本時間）+ retention_years。延長の承認で延ばせる。短くはしない）';

-- 移行の前に closed・archived にした試験（手で状態を変えたもの）に終了日と満了日を入れる。RLS のため全試験をスコープに入れる
SELECT set_config('app.study_ids', coalesce((SELECT array_agg(h.study_id ORDER BY h.study_id)::text FROM audit_heads h WHERE h.study_id > 0), '{}'), true);
UPDATE studies
   SET closed_at = updated_at,
       retain_until = ((updated_at AT TIME ZONE 'Asia/Tokyo')::date + make_interval(years => retention_years))::date,
       archived_at = CASE WHEN status = 'archived' THEN updated_at END
 WHERE status IN ('closed', 'archived');
SELECT set_config('app.study_ids', '', true);

ALTER TABLE studies DROP CONSTRAINT studies_status;
ALTER TABLE studies
  ADD CONSTRAINT studies_status CHECK (status IN ('setup', 'active', 'closed', 'archived', 'disposed')),
  ADD CONSTRAINT studies_lifecycle CHECK ((status IN ('setup', 'active')) = (closed_at IS NULL)
                                          AND (closed_at IS NULL) = (retain_until IS NULL)
                                          AND (status IN ('archived', 'disposed')) = (archived_at IS NOT NULL)
                                          AND (status = 'disposed') = (disposed_at IS NOT NULL));

-- 状態と終了の列は所有者の関数（終了・アーカイブの手続き）だけが変える。新しい試験は setup。終了の後は保存期間を変えられない
CREATE FUNCTION studies_lifecycle_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'setup' OR NEW.closed_at IS NOT NULL OR NEW.archived_at IS NOT NULL OR NEW.disposed_at IS NOT NULL THEN
      RAISE EXCEPTION 'STUDY_LIFECYCLE: 試験は setup の状態で作ります' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  IF (NEW.status, NEW.closed_at, NEW.retain_until, NEW.archived_at, NEW.disposed_at)
     IS DISTINCT FROM (OLD.status, OLD.closed_at, OLD.retain_until, OLD.archived_at, OLD.disposed_at) THEN
    IF current_user <> 'edc_owner' THEN
      RAISE EXCEPTION 'STUDY_LIFECYCLE: 試験の状態は終了・アーカイブの手続き（関数）だけが変えます' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.status <> OLD.status
       AND (OLD.status, NEW.status) NOT IN (('setup', 'active'), ('active', 'closed'), ('closed', 'active'),
                                            ('closed', 'archived'), ('archived', 'disposed')) THEN
      RAISE EXCEPTION 'STUDY_LIFECYCLE: 試験の状態を % から % には変えられません', OLD.status, NEW.status
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
  END IF;
  IF OLD.status NOT IN ('setup', 'active') AND NEW.retention_years IS DISTINCT FROM OLD.retention_years THEN
    RAISE EXCEPTION 'STUDY_CLOSED: 終了した試験の保存期間は変えられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 確定の後の満了日は、保存期間の延長（申請と承認。決定 20）で延ばすことだけができる。短くはしない
  IF OLD.status IN ('archived', 'disposed') AND NEW.retain_until IS DISTINCT FROM OLD.retain_until
     AND NOT coalesce(NEW.retain_until > OLD.retain_until, false) THEN
    RAISE EXCEPTION 'STUDY_LIFECYCLE: 保存期間の満了日は延ばすことだけができます（% → %）', OLD.retain_until, NEW.retain_until
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER studies_lifecycle_guard BEFORE INSERT OR UPDATE ON studies
  FOR EACH ROW EXECUTE FUNCTION studies_lifecycle_guard();

-- 入力に使う版ができたら（本番は公開版、UAT・開発は UAT 版）setup → active
CREATE FUNCTION study_versions_activate_study() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF NEW.kind = (CASE WHEN edc_env() = 'production' THEN 'published' ELSE 'uat' END) THEN
    UPDATE studies SET status = 'active', updated_at = now() WHERE id = NEW.study_id AND status = 'setup';
    IF FOUND THEN
      PERFORM audit_append(NEW.study_id, jsonb_build_array(jsonb_build_object(
        'action', 'study.activate', 'target_type', 'study', 'target_id', NEW.study_id,
        'new_value', jsonb_build_object('status', 'active', 'version_id', NEW.id, 'kind', NEW.kind))));
    END IF;
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER study_versions_activate_study AFTER INSERT ON study_versions
  FOR EACH ROW EXECUTE FUNCTION study_versions_activate_study();

-- 日時を UTC の文字列に（区切りの値。ワーカーが返して DB が読み直す）
CREATE FUNCTION edc_utc(p timestamptz) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT to_char(p AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') $$;

-- ---------------------------------------------------------------------
-- 2. 試験の表の登録（5 章）。study_id を持つ表はすべて登録する（archive_registry_problems が漏れを返す）
--    data    = アーカイブに入れ、作成時と削除の前に照合し、DB から削除する（区画の表は切り離す）。終了の後は書けない
--    log     = 監査証跡・アクセスログ。区切りまでをアーカイブに、その後を追補に入れる。区画を切り離し、新しい区画で続ける
--    record  = 試験・終了の申請と承認。アーカイブに写しを入れ（作成時に照合）、DB に残す
--    counter = 件数の集計（ほかの表から作り直せる）と、短い間だけ使う作業の表（プロトコル原本の URL・出力の zip のパスワード。取り出しの記録はアクセスログ）。
--              アーカイブに入れず、DB から削除する
--    keep    = 連鎖の先頭・検証と外部保管の記録・アーカイブの記録。アーカイブに入れず、DB に残す
-- ---------------------------------------------------------------------
CREATE TABLE edc_archive_tables (
  schema_name  text NOT NULL,
  table_name   text NOT NULL,
  class        text NOT NULL,
  detach_order integer,                                   -- 区画の表を切り離す順（参照する側が先）
  purge_order  integer,                                   -- 区画でない表を削除する順（参照する側が先）。0 は archive_purge_begin で消す
  PRIMARY KEY (schema_name, table_name),
  CONSTRAINT eat_schema CHECK (schema_name IN ('public', 'unblinded')),
  CONSTRAINT eat_class CHECK (class IN ('data', 'log', 'record', 'counter', 'keep')),
  CONSTRAINT eat_order CHECK (CASE WHEN class IN ('data', 'log', 'counter') THEN (detach_order IS NULL) <> (purge_order IS NULL)
                                   ELSE detach_order IS NULL AND purge_order IS NULL END),
  CONSTRAINT eat_detach_unique UNIQUE (detach_order),
  CONSTRAINT eat_purge_unique UNIQUE (purge_order)
);
COMMENT ON TABLE edc_archive_tables IS '試験に属する表の扱い（DS-13 5 章）。マイグレーションだけが書く。新しい表を足すモジュールは登録する';

INSERT INTO edc_archive_tables (schema_name, table_name, class, detach_order, purge_order) VALUES
  ('public', 'sdv_records', 'data', 1, NULL),
  ('public', 'item_data', 'data', 2, NULL),
  ('public', 'item_group_rows', 'data', 3, NULL),
  ('public', 'query_messages', 'data', 4, NULL),
  ('public', 'queries', 'data', 5, NULL),
  ('public', 'check_results', 'data', 6, NULL),
  ('public', 'spec_elements', 'data', 7, NULL),
  ('public', 'audit_events', 'log', 8, NULL),
  ('public', 'access_logs', 'log', 9, NULL),
  ('public', 'deviations', 'data', NULL, 0),              -- 区画の表（クエリ・判定）を参照するため、切り離しの前に消す
  ('unblinded', 'allocation_arms', 'data', NULL, 1),
  ('unblinded', 'allocation_list_entries', 'data', NULL, 2),
  ('unblinded', 'allocation_lists', 'data', NULL, 3),
  ('public', 'unblinding_events', 'data', NULL, 4),
  ('public', 'allocations', 'data', NULL, 5),
  ('public', 'rand_verifications', 'data', NULL, 6),
  ('public', 'release_approvals', 'data', NULL, 7),
  ('public', 'release_imports', 'data', NULL, 8),
  ('public', 'release_migrations', 'data', NULL, 9),
  ('public', 'release_packages', 'data', NULL, 10),
  ('public', 'pending_invitations', 'data', NULL, 11), -- 本人確認待ちの招待（DS-02 9.2。2026-12-19）。申請（12）を参照する
  ('public', 'change_requests', 'data', NULL, 12),
  ('public', 'check_trial_results', 'data', NULL, 13),
  ('public', 'check_runs', 'data', NULL, 14),
  ('public', 'data_lock_releases', 'data', NULL, 15),
  ('public', 'data_locks', 'data', NULL, 16),
  ('public', 'signatures', 'data', NULL, 17),
  ('public', 'query_drafts', 'data', NULL, 18),
  ('public', 'form_instances', 'data', NULL, 19),
  ('public', 'event_instances', 'data', NULL, 20),
  ('public', 'subjects', 'data', NULL, 21),
  ('public', 'subject_counters', 'counter', NULL, 22),
  ('public', 'role_assignments', 'data', NULL, 23),
  ('public', 'roles', 'data', NULL, 24),
  ('public', 'study_sites', 'data', NULL, 25),
  ('public', 'spec_review_items', 'data', NULL, 26),
  ('public', 'spec_reviews', 'data', NULL, 27),
  ('public', 'mcp_plans', 'data', NULL, 28),
  ('public', 'mcp_daily_reads', 'counter', NULL, 29),
  ('public', 'mcp_daily_read_totals', 'counter', NULL, 30),
  ('public', 'protocol_download_tokens', 'counter', NULL, 31), -- 原本を参照するため原本より先（DS-03 決定 16。2026-12-14）
  ('public', 'export_passwords', 'counter', NULL, 32),       -- 出力の zip のパスワード（DS-12 7.7。2026-12-22）。依頼（33）を参照する
  ('public', 'export_jobs', 'data', NULL, 33),
  ('public', 'protocol_documents', 'data', NULL, 34),
  ('public', 'study_versions', 'data', NULL, 35),
  ('public', 'key_open_signatures', 'data', NULL, 36),   -- キーオープン（DS-09 8.1）。出力の依頼（33）が参照するため後に消す
  ('public', 'key_opens', 'data', NULL, 37),
  ('public', 'rand_simulations', 'data', NULL, 38),     -- 割付のシミュレーション（DS-09 11 章。2026-12-21）。報告はアーカイブの rand_simulations/
  ('public', 'studies', 'record', NULL, NULL),
  ('public', 'study_lifecycle_requests', 'record', NULL, NULL),
  ('public', 'study_lifecycle_approvals', 'record', NULL, NULL),
  ('public', 'audit_heads', 'keep', NULL, NULL),
  ('public', 'audit_verifications', 'keep', NULL, NULL),
  ('public', 'sig_verifications', 'keep', NULL, NULL),    -- 署名の検証の記録（DS-10 4.3）。終了の後も削除まで毎晩書く
  ('public', 'audit_exports', 'keep', NULL, NULL),
  ('public', 'study_archives', 'keep', NULL, NULL),
  ('unblinded', 'archive_parts', 'keep', NULL, NULL);

-- 表の列（親の定義順）と主キー
CREATE FUNCTION edc_archive_columns(p_schema text, p_table text, OUT cols text, OUT pk text)
LANGUAGE sql STABLE AS $$
  SELECT (SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY a.attnum)
            FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped),
         (SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY array_position(i.indkey::int2[], a.attnum))
            FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY (i.indkey)
           WHERE i.indrelid = c.oid AND i.indisprimary)
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = p_schema AND c.relname = p_table
$$;

-- 行の条件。p_part: all = 試験の全行、head = アーカイブに入れる範囲（監査証跡は連番、アクセスログは時刻で区切る）、tail = その後
CREATE FUNCTION edc_archive_cond(p_table text, p_study_id bigint, p_markers jsonb, p_part text) RETURNS text
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  IF p_table = 'studies' THEN
    RETURN format('t.id = %s', p_study_id);
  ELSIF p_part = 'all' OR p_table NOT IN ('audit_events', 'access_logs') THEN
    RETURN format('t.study_id = %s', p_study_id);
  ELSIF p_table = 'audit_events' THEN
    RETURN format('t.study_id = %s AND t.seq %s %s', p_study_id, CASE p_part WHEN 'head' THEN '<=' ELSE '>' END,
                  (p_markers ->> 'audit_through_seq')::bigint);
  END IF;
  RETURN format('t.study_id = %s AND t.occurred_at %s %L::timestamptz', p_study_id, CASE p_part WHEN 'head' THEN '<' ELSE '>=' END,
                p_markers ->> 'access_cutoff');
END $$;

-- 行を返す SQL（n = 主キー順の番号、line = row_to_json の文字列）。p_rel は読む表（切り離した後は archive スキーマの表）
CREATE FUNCTION edc_archive_source(p_schema text, p_table text, p_rel text, p_cond text) RETURNS text
LANGUAGE plpgsql STABLE AS $$
DECLARE
  c record;
BEGIN
  SELECT * INTO c FROM edc_archive_columns(p_schema, p_table);
  IF c.cols IS NULL OR c.pk IS NULL THEN
    RAISE EXCEPTION 'ARCHIVE_TABLE: 表 %.% の列・主キーがありません', p_schema, p_table USING ERRCODE = 'check_violation';
  END IF;
  RETURN format('SELECT row_number() OVER (ORDER BY %s) AS n, row_to_json(x)::text AS line FROM (SELECT %s FROM %s t WHERE %s) x',
                c.pk, c.cols, p_rel, p_cond);
END $$;

-- 監査証跡の連鎖のファイル（DS-01 7.7 と同じ形: hash の 16 進 TAB canonical）
CREATE FUNCTION edc_archive_chain_source(p_rel text, p_cond text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT format('SELECT row_number() OVER (ORDER BY t.seq) AS n, encode(t.hash, %L) || chr(9) || audit_canonical(ROW(t.*)::audit_events) AS line FROM %s t WHERE %s',
                'hex', p_rel, p_cond)
$$;

-- 利用者の一覧（決定 22）: 試験の付与の対象者・付与した人・取り消した人と、監査証跡・アクセスログの操作者。
-- ID・種類・ログイン ID・氏名だけ（メール・パスワード等は入れない）。監査証跡のログイン ID と署名の氏名をアーカイブだけで結び付けるため
CREATE FUNCTION edc_archive_users_source(p_study_id bigint, p_audit_rel text, p_audit_cond text, p_access_rel text, p_access_cond text)
RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT format('SELECT row_number() OVER (ORDER BY x.id) AS n, row_to_json(x)::text AS line FROM ('
                || 'SELECT u.id, u.kind, u.login, u.name_ja, u.name_en FROM public.users u WHERE u.id IN ('
                || 'SELECT r.user_id FROM public.role_assignments r WHERE r.study_id = %1$s '
                || 'UNION SELECT r.granted_by FROM public.role_assignments r WHERE r.study_id = %1$s '
                || 'UNION SELECT r.revoked_by FROM public.role_assignments r WHERE r.study_id = %1$s '
                || 'UNION SELECT t.actor_id FROM %2$s t WHERE %3$s '
                || 'UNION SELECT t.actor_id FROM %4$s t WHERE %5$s)) x',
                p_study_id, p_audit_rel, p_audit_cond, p_access_rel, p_access_cond)
$$;

-- 行の文字列を主キー順に返す。日時は UTC、バイト列は 16 進（設定によらず同じ文字列にする）
CREATE FUNCTION edc_archive_lines(p_source text) RETURNS TABLE (n bigint, line text)
LANGUAGE plpgsql STABLE SET timezone = 'UTC' SET bytea_output = 'hex' SET intervalstyle = 'postgres' SET extra_float_digits = '1' AS $$
BEGIN
  RETURN QUERY EXECUTE 'SELECT s.n, s.line FROM (' || p_source || ') s ORDER BY s.n';
END $$;

-- 要約値（7.3）: {rows, sha256}。10,000 行ずつの塊ごとに「行 + 改行」をつないだ UTF-8 の SHA-256 を求め、
-- 塊の SHA-256（32 バイト）を順につないだものの SHA-256。行がなければ空のバイト列の SHA-256
CREATE FUNCTION edc_archive_digest(p_source text) RETURNS jsonb
LANGUAGE plpgsql STABLE SET timezone = 'UTC' SET bytea_output = 'hex' SET intervalstyle = 'postgres' SET extra_float_digits = '1' AS $$
DECLARE
  v_rows bigint;
  v_hash bytea;
BEGIN
  EXECUTE format($q$
    SELECT coalesce(sum(z.k), 0)::bigint, sha256(coalesce(string_agg(z.h, ''::bytea ORDER BY z.c), ''::bytea))
      FROM (SELECT (s.n - 1) / 10000 AS c, count(*) AS k, sha256(convert_to(string_agg(s.line || chr(10), '' ORDER BY s.n), 'UTF8')) AS h
              FROM (%s) s GROUP BY 1) z $q$, p_source)
    INTO v_rows, v_hash;
  RETURN jsonb_build_object('rows', v_rows, 'sha256', encode(v_hash, 'hex'));
END $$;

-- 表の要約値（p_rel を省くと元の表）
CREATE FUNCTION edc_archive_table_digest(p_schema text, p_table text, p_study_id bigint, p_markers jsonb, p_part text, p_rel text DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT edc_archive_digest(edc_archive_source(p_schema, p_table, coalesce(p_rel, format('%I.%I', p_schema, p_table)),
                                               edc_archive_cond(p_table, p_study_id, p_markers, p_part)))
$$;

-- 要約値を比べる。違えば例外
CREATE FUNCTION edc_archive_compare(p_label text, p_db jsonb, p_expected jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  IF p_expected IS NULL OR (p_db ->> 'rows')::numeric IS DISTINCT FROM (p_expected ->> 'rows')::numeric
     OR (p_db ->> 'sha256') IS DISTINCT FROM (p_expected ->> 'sha256') THEN
    RAISE EXCEPTION 'ARCHIVE_DIGEST_MISMATCH: % の要約値が一致しません（DB % 行、アーカイブ % 行）', p_label, p_db ->> 'rows',
      coalesce(p_expected ->> 'rows', '-') USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
END $$;

-- 報告された要約値の形: {名前: {rows, sha256}}。名前は p_keys と一致すること
CREATE FUNCTION edc_archive_check_digests(p_digests jsonb, p_keys text[]) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  IF jsonb_typeof(p_digests) IS DISTINCT FROM 'object'
     OR (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(p_digests) k) IS DISTINCT FROM (SELECT array_agg(k ORDER BY k) FROM unnest(p_keys) k)
     OR EXISTS (SELECT 1 FROM jsonb_each(p_digests) e
                 WHERE CASE WHEN jsonb_typeof(e.value) <> 'object' THEN true
                            WHEN (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(e.value) k) <> ARRAY['rows', 'sha256'] THEN true
                            WHEN jsonb_typeof(e.value -> 'rows') <> 'number' THEN true
                            WHEN (e.value ->> 'rows')::numeric < 0 OR (e.value ->> 'rows')::numeric <> trunc((e.value ->> 'rows')::numeric) THEN true
                            ELSE coalesce(e.value ->> 'sha256', '') !~ '^[0-9a-f]{64}$' END) THEN
    RAISE EXCEPTION 'ARCHIVE_DIGESTS: 要約値は {表: {rows, sha256}} で、表は %', left(array_to_string(p_keys, '・'), 800)
      USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- ファイルの一覧の形と、要るファイル。名前はフォルダを / で区切る（.. は使えない）
CREATE FUNCTION edc_archive_check_files(p_files jsonb, p_required text[]) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  v_missing text;
BEGIN
  IF jsonb_typeof(p_files) IS DISTINCT FROM 'array' OR jsonb_array_length(p_files) NOT BETWEEN 1 AND 100000
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_files) e
                 WHERE CASE WHEN jsonb_typeof(e) <> 'object' THEN true
                            WHEN (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(e) k) <> ARRAY['bytes', 'name', 'rows', 'sha256'] THEN true
                            WHEN coalesce(e ->> 'name', '') !~ '^[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*)*$'
                                 OR char_length(e ->> 'name') > 255 OR strpos(e ->> 'name', '..') > 0 THEN true
                            WHEN jsonb_typeof(e -> 'rows') <> 'number' OR jsonb_typeof(e -> 'bytes') <> 'number' THEN true
                            WHEN (e ->> 'rows')::numeric < 0 OR (e ->> 'bytes')::numeric < 0
                                 OR (e ->> 'rows')::numeric <> trunc((e ->> 'rows')::numeric)
                                 OR (e ->> 'bytes')::numeric <> trunc((e ->> 'bytes')::numeric) THEN true
                            ELSE coalesce(e ->> 'sha256', '') !~ '^[0-9a-f]{64}$' END)
     OR (SELECT count(DISTINCT e ->> 'name') FROM jsonb_array_elements(p_files) e) <> jsonb_array_length(p_files) THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: ファイルの一覧は [{name, rows, bytes, sha256}]（名前は重複なし、フォルダは / で区切る、.. は使えない）です'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT string_agg(r, '・' ORDER BY r) INTO v_missing FROM unnest(p_required) r
   WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_files) e WHERE e ->> 'name' = r);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: 要るファイルがありません: %', left(v_missing, 800) USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- 漏れの検査（テストと、新しい表を足すマイグレーションの後に 0 行であること）
CREATE FUNCTION archive_registry_problems() RETURNS TABLE (table_name text, problem text)
LANGUAGE sql STABLE AS $$
  SELECT n.nspname || '.' || c.relname, 'study_id を持つ表がアーカイブの登録（edc_archive_tables）にない'
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname IN ('public', 'unblinded') AND c.relkind IN ('r', 'p') AND NOT c.relispartition
     AND EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attname = 'study_id' AND NOT a.attisdropped)
     AND NOT EXISTS (SELECT 1 FROM edc_archive_tables t WHERE t.schema_name = n.nspname AND t.table_name = c.relname)
  UNION ALL
  SELECT t.schema_name || '.' || t.table_name, '登録した表がない'
    FROM edc_archive_tables t WHERE to_regclass(format('%I.%I', t.schema_name, t.table_name)) IS NULL
  UNION ALL
  SELECT t.schema_name || '.' || t.table_name, '区画の表には切り離す順、区画でない表には削除の順が要る'
    FROM edc_archive_tables t
   WHERE t.class IN ('data', 'log', 'counter')
     AND (t.schema_name = 'public' AND EXISTS (SELECT 1 FROM edc_partitioned_tables p WHERE p.table_name = t.table_name))
         IS DISTINCT FROM (t.detach_order IS NOT NULL)
  UNION ALL
  SELECT t.schema_name || '.' || t.table_name, '主キーがない'
    FROM edc_archive_tables t
   WHERE t.class IN ('data', 'log', 'record') AND to_regclass(format('%I.%I', t.schema_name, t.table_name)) IS NOT NULL
     AND (edc_archive_columns(t.schema_name, t.table_name)).pk IS NULL
$$;

-- ---------------------------------------------------------------------
-- 3. 終了の後の書き込みの拒否（4.3）。data の表（出力の依頼は追加だけ）。フリーズ・ロックと同じ試験のロックを共有で取り、
--    終了の承認（排他）より前に始まった書き込みは承認の前に終わり、後の書き込みは終了を見て止まる。
--    付与の取り消し（revoked_at を入れる更新）だけは終了の後も許す（決定 21）。ただし、アーカイブの作成中（requested）と
--    DB からの削除の途中（purging）は止める（作成の照合と追補の照合を変えないため。作り直しと削除の開始も試験のロックを排他で取る）
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_study_open_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c CONSTANT text[] := ARRAY['revoked_by', 'revoked_at', 'revoke_reason', 'lock_version'];
  v_status text;
  v_arc    text;
BEGIN
  PERFORM pg_advisory_xact_lock_shared(hashtextextended('edc.lock.' || NEW.study_id, 0));
  SELECT st.status INTO v_status FROM public.studies st WHERE st.id = NEW.study_id;   -- RLS: スコープ外の判定はほかの検査で
  IF v_status IN ('closed', 'archived', 'disposed') THEN
    IF TG_TABLE_NAME = 'role_assignments' AND TG_OP = 'UPDATE' AND v_status IN ('closed', 'archived') THEN
      IF to_jsonb(OLD) ->> 'revoked_at' IS NULL AND to_jsonb(NEW) ->> 'revoked_at' IS NOT NULL
         AND (to_jsonb(NEW) - c) = (to_jsonb(OLD) - c) THEN
        SELECT x.status INTO v_arc FROM public.study_archives x
         WHERE x.study_id = NEW.study_id AND x.status NOT IN ('failed', 'void') ORDER BY x.id DESC LIMIT 1;
        IF v_arc IN ('requested', 'purging') THEN
          RAISE EXCEPTION 'STUDY_CLOSED: アーカイブの作成中・DB からの削除の途中（%）は付与を取り消せません（終わった後に取り消します）', v_arc
            USING ERRCODE = 'object_not_in_prerequisite_state';
        END IF;
        RETURN NEW;
      END IF;
    END IF;
    RAISE EXCEPTION 'STUDY_CLOSED: 試験の状態が % のため % は変えられません（再開の承認の後に変えます）', v_status, TG_TABLE_NAME
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN NEW;
END $$;

DO $$
DECLARE
  t record;
BEGIN
  FOR t IN SELECT schema_name, table_name FROM edc_archive_tables WHERE class = 'data' ORDER BY 1, 2 LOOP
    EXECUTE format('CREATE TRIGGER %I BEFORE INSERT %s ON %I.%I FOR EACH ROW EXECUTE FUNCTION public.edc_study_open_guard()',
                   t.table_name || '_study_open', CASE WHEN t.table_name = 'export_jobs' THEN '' ELSE 'OR UPDATE' END,
                   t.schema_name, t.table_name);
  END LOOP;
END $$;

-- 追記のみの表の削除は、DB からの削除の処理（所有者の関数が edc.purge_study にその試験を入れたとき）だけ許す。
-- 監査証跡・アクセスログ・検証（監査証跡・署名）と外部保管の記録は区画ごと切り離すか DB に残すため、ここでも削除させない
CREATE OR REPLACE FUNCTION edc_reject_change() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' AND current_user = 'edc_owner' AND TG_TABLE_NAME !~ '^(audit_|access_logs|sig_verifications)'
     AND coalesce(current_setting('edc.purge_study', true), '') <> ''
     AND current_setting('edc.purge_study', true) = to_jsonb(OLD) ->> 'study_id' THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION '% は追記のみです（% は許可されていません）', TG_TABLE_NAME, TG_OP
    USING ERRCODE = 'insufficient_privilege';
END $$;

-- ライブラリの元の版（DS-03）: 試験を DB から削除するときは参照を外し、元を文字で残す
ALTER TABLE library_forms ADD COLUMN source_archived text;
CREATE OR REPLACE FUNCTION library_forms_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND current_user = 'edc_owner' AND coalesce(current_setting('edc.purge_study', true), '') <> ''
     AND OLD.source_version_id IS NOT NULL AND NEW.source_version_id IS NULL AND NEW.source_archived IS NOT NULL
     AND (to_jsonb(NEW) - ARRAY['source_version_id', 'source_archived']) = (to_jsonb(OLD) - ARRAY['source_version_id', 'source_archived']) THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.registered_by := edc_current_user_id();
    NEW.registered_at := now();
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'library_forms: 登録時の状態は draft です' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.status = OLD.status THEN
    RAISE EXCEPTION 'library_forms: 状態を変えずに更新はできません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF (OLD.status, NEW.status) IN (('draft', 'approved'), ('draft', 'rejected')) THEN
    NEW.decided_by := edc_current_user_id();
    NEW.decided_at := now();
    IF NEW.decided_by = OLD.registered_by THEN
      RAISE EXCEPTION 'SOD_VIOLATION: ライブラリは登録した人とは別の人が承認・却下します' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF (OLD.status, NEW.status) = ('approved', 'retired') THEN
    NEW.retired_by := edc_current_user_id();
    NEW.retired_at := now();
  ELSE
    RAISE EXCEPTION 'library_forms: % から % には変えられません', OLD.status, NEW.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN NEW;
END $$;

-- アーカイブのダウンロードと、出力の zip のパスワードの表示（12_exports.sql）（アクセスログの出来事を足す）
ALTER TABLE access_logs DROP CONSTRAINT al_event;
ALTER TABLE access_logs ADD CONSTRAINT al_event CHECK (event IN (
  'login_success', 'login_failure', 'logout', 'session_timeout', 'mfa_failure', 'account_locked', 'reauth_failure', 'permission_change',
  'data_read', 'export_download', 'unblinded_view', 'emergency_unblind', 'audit_view', 'session_superseded', 'recovery_code_used',
  'password_reset_requested', 'oauth_authorized', 'oauth_denied', 'token_reuse_detected', 'token_revoked', 'mcp_read_warning',
  'protocol_download', 'archive_download', 'export_password'));

-- ---------------------------------------------------------------------
-- 4. 終了・再開・確定・廃棄の申請と承認（6 章）
-- ---------------------------------------------------------------------
CREATE TABLE study_lifecycle_requests (
  id                bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id          bigint NOT NULL REFERENCES studies (id),
  number            text NOT NULL,                        -- lcr_ + ULID（アプリが付ける）
  kind              text NOT NULL,
  status            text NOT NULL DEFAULT 'pending',
  reason            text NOT NULL,
  payload           jsonb NOT NULL DEFAULT '{}',          -- 終了: 条件の結果、確定・廃棄・延長: アーカイブの番号と manifest のハッシュ・満了日（延長は新しい満了日も）
  archive_id        bigint,                               -- 確定・廃棄・延長の対象
  requested_by      bigint NOT NULL REFERENCES users (id),
  requested_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_id        text NOT NULL,
  decided_by        bigint REFERENCES users (id),
  decided_at        timestamptz,
  decision_comment  text,
  decide_request_id text,
  CONSTRAINT slr_number_unique UNIQUE (number),
  CONSTRAINT slr_id_study UNIQUE (study_id, id),
  CONSTRAINT slr_number CHECK (number ~ '^lcr_[0-9A-Z]{26}$'),
  CONSTRAINT slr_kind CHECK (kind IN ('close', 'reopen', 'finalize', 'dispose', 'extend')),
  CONSTRAINT slr_status CHECK (status IN ('pending', 'approved', 'rejected', 'withdrawn')),
  CONSTRAINT slr_reason CHECK (char_length(btrim(reason)) BETWEEN 5 AND 1000),
  CONSTRAINT slr_archive CHECK ((kind IN ('finalize', 'dispose', 'extend')) = (archive_id IS NOT NULL)),
  CONSTRAINT slr_decided CHECK ((status = 'pending') = (decided_at IS NULL) AND (decided_at IS NULL) = (decided_by IS NULL)
                                AND (decided_at IS NULL) = (decide_request_id IS NULL)),
  CONSTRAINT slr_other_person CHECK (decided_by IS NULL OR (status = 'withdrawn') = (decided_by = requested_by)),
  CONSTRAINT slr_comment CHECK (decision_comment IS NULL OR char_length(btrim(decision_comment)) BETWEEN 1 AND 1000),
  CONSTRAINT slr_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$' AND coalesce(decide_request_id ~ '^req_[0-9A-Z]{26}$', true))
);
CREATE UNIQUE INDEX study_lifecycle_requests_pending ON study_lifecycle_requests (study_id) WHERE status = 'pending';
COMMENT ON TABLE study_lifecycle_requests IS '試験の終了・再開・アーカイブの確定・廃棄・保存期間の延長の申請（DS-13 6 章）。関数だけが書く';

CREATE FUNCTION study_lifecycle_requests_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c CONSTANT text[] := ARRAY['status', 'decided_by', 'decided_at', 'decision_comment', 'decide_request_id'];
BEGIN
  IF OLD.status <> 'pending' OR (to_jsonb(NEW) - c) IS DISTINCT FROM (to_jsonb(OLD) - c) THEN
    RAISE EXCEPTION 'study_lifecycle_requests: 決定は 1 回だけで、変えられるのは決定の列だけです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER study_lifecycle_requests_before_update BEFORE UPDATE ON study_lifecycle_requests
  FOR EACH ROW EXECUTE FUNCTION study_lifecycle_requests_before_update();
CREATE TRIGGER study_lifecycle_requests_no_delete BEFORE DELETE ON study_lifecycle_requests
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER study_lifecycle_requests_no_truncate BEFORE TRUNCATE ON study_lifecycle_requests
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- 承認の電子署名（DS-11 の release_approvals と同じ形。§11.50・§11.70・§11.200）
CREATE TABLE study_lifecycle_approvals (
  id                   bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id             bigint NOT NULL REFERENCES studies (id),
  lifecycle_request_id bigint NOT NULL,
  kind                 text NOT NULL,
  meaning              text NOT NULL,
  signer_id            bigint NOT NULL REFERENCES users (id),
  signer_login         text NOT NULL,
  signer_name          text NOT NULL,                     -- 署名時の氏名（§11.50）
  signed_at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  content_sha256       bytea NOT NULL,                    -- 承認した内容（6.3）の SHA-256
  reauth_id            bigint NOT NULL REFERENCES signature_reauths (id),
  reauth_kind          text NOT NULL,
  comment              text,
  request_id           text NOT NULL,
  CONSTRAINT sla_request_unique UNIQUE (lifecycle_request_id),
  CONSTRAINT sla_reauth_unique UNIQUE (reauth_id),
  CONSTRAINT sla_request_fk FOREIGN KEY (study_id, lifecycle_request_id) REFERENCES study_lifecycle_requests (study_id, id),
  CONSTRAINT sla_kind CHECK (kind IN ('close', 'reopen', 'finalize', 'dispose', 'extend')),
  CONSTRAINT sla_meaning CHECK (meaning = 'approval'),
  CONSTRAINT sla_hash CHECK (octet_length(content_sha256) = 32),
  CONSTRAINT sla_reauth_kind CHECK (reauth_kind IN ('id_password', 'password')),
  CONSTRAINT sla_comment CHECK (comment IS NULL OR char_length(btrim(comment)) BETWEEN 1 AND 1000),
  CONSTRAINT sla_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE TRIGGER study_lifecycle_approvals_append_only BEFORE UPDATE OR DELETE ON study_lifecycle_approvals
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER study_lifecycle_approvals_no_truncate BEFORE TRUNCATE ON study_lifecycle_approvals
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 5. アーカイブ（7 章）
-- ---------------------------------------------------------------------
CREATE TABLE study_archives (
  id                  bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id            bigint NOT NULL REFERENCES studies (id),
  number              text NOT NULL,                      -- arc_ + ULID（最初は終了の申請と同じ ULID）
  status              text NOT NULL DEFAULT 'requested',
  close_request_id    bigint NOT NULL,                    -- 承認された終了の申請
  requested_by        bigint NOT NULL REFERENCES users (id),
  requested_at        timestamptz NOT NULL DEFAULT clock_timestamp(),
  requested_audit_seq bigint NOT NULL,                    -- 依頼の時点の監査証跡の末尾（アーカイブはここまでを必ず含む）
  request_id          text NOT NULL,
  retain_until        date NOT NULL,                      -- 保存期間の満了日（試験の retain_until と同じ。延長で延ばす）
  object_prefix       text NOT NULL,                      -- archive/<試験 OID>/<番号>
  -- 作成（ワーカー。archive_finish）
  snapshot_at         timestamptz,                        -- データ抽出時点
  audit_through_seq   bigint,                             -- 監査証跡の区切り（この連番まで）
  access_cutoff       timestamptz,                        -- アクセスログの区切り（この時刻より前）
  study_version_id    bigint,
  files               jsonb,                              -- [{name, rows, bytes, sha256}]
  manifest_sha256     text,
  table_digests       jsonb,                              -- {表: {rows, sha256}}（盲検の部分と監査証跡の連鎖）
  built_at            timestamptz,
  unblinded_at        timestamptz,                        -- 非盲検の部分（要約値は unblinded.archive_parts）
  -- 検証・確定・Object Lock
  verification        jsonb,
  verified_at         timestamptz,
  finalized_at        timestamptz,
  object_lock_until   date,
  object_lock_at      timestamptz,
  -- DB からの削除（管理タスク）
  purge_started_at    timestamptz,
  purge_detached      text[] NOT NULL DEFAULT '{}',
  purge_audit_seq     bigint,                             -- 切り離した監査証跡の末尾。DB の連鎖はこの次から続く
  purge_audit_hash    bytea,
  addendum            jsonb,                              -- 追補 {files, manifest_sha256, digests}
  addendum_verification jsonb,                            -- 追補を置いた後の独立した検証の結果（9.5。決定 24）
  addendum_verified_at timestamptz,
  purge_counts        jsonb,
  purged_at           timestamptz,
  -- 通知・廃棄
  notified_180_at     timestamptz,
  notified_30_at      timestamptz,
  disposal            jsonb,
  disposed_at         timestamptz,
  error               text,
  CONSTRAINT sa_number_unique UNIQUE (number),
  CONSTRAINT sa_id_study UNIQUE (study_id, id),
  CONSTRAINT sa_close_fk FOREIGN KEY (study_id, close_request_id) REFERENCES study_lifecycle_requests (study_id, id),
  CONSTRAINT sa_number CHECK (number ~ '^arc_[0-9A-Z]{26}$'),
  CONSTRAINT sa_status CHECK (status IN ('requested', 'built', 'verified', 'finalized', 'purging', 'purged', 'disposing', 'disposed',
                                         'failed', 'void')),
  CONSTRAINT sa_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$'),
  CONSTRAINT sa_built CHECK (coalesce(array_position(ARRAY['requested', 'built', 'verified', 'finalized', 'purging', 'purged', 'disposing',
                                                           'disposed'], status), 0) < 2
                             OR (built_at IS NOT NULL AND snapshot_at IS NOT NULL AND audit_through_seq IS NOT NULL AND access_cutoff IS NOT NULL
                                 AND files IS NOT NULL AND manifest_sha256 ~ '^[0-9a-f]{64}$' AND table_digests IS NOT NULL)),
  CONSTRAINT sa_verified CHECK (coalesce(array_position(ARRAY['requested', 'built', 'verified', 'finalized', 'purging', 'purged', 'disposing',
                                                              'disposed'], status), 0) < 3
                                OR (verified_at IS NOT NULL AND verification IS NOT NULL AND unblinded_at IS NOT NULL)),
  CONSTRAINT sa_finalized CHECK (coalesce(array_position(ARRAY['requested', 'built', 'verified', 'finalized', 'purging', 'purged', 'disposing',
                                                               'disposed'], status), 0) < 4 OR finalized_at IS NOT NULL),
  CONSTRAINT sa_purging CHECK (coalesce(array_position(ARRAY['requested', 'built', 'verified', 'finalized', 'purging', 'purged', 'disposing',
                                                             'disposed'], status), 0) < 5
                               OR (purge_started_at IS NOT NULL AND object_lock_at IS NOT NULL)),
  CONSTRAINT sa_purged CHECK (coalesce(array_position(ARRAY['requested', 'built', 'verified', 'finalized', 'purging', 'purged', 'disposing',
                                                            'disposed'], status), 0) < 6
                              OR (purged_at IS NOT NULL AND purge_counts IS NOT NULL AND purge_audit_seq IS NOT NULL AND addendum IS NOT NULL
                                  AND addendum_verification IS NOT NULL AND addendum_verified_at IS NOT NULL)),
  CONSTRAINT sa_disposed CHECK ((status = 'disposed') = (disposed_at IS NOT NULL) AND (disposed_at IS NULL) = (disposal IS NULL)),
  -- 保持期限は記録のときに満了日以後（archive_record_object_lock）。延長の後は記録し直すまで満了日より前になる（archive_object_lock_due）
  CONSTRAINT sa_lock CHECK ((object_lock_at IS NULL) = (object_lock_until IS NULL)),
  CONSTRAINT sa_error CHECK ((status = 'failed') = (error IS NOT NULL) AND coalesce(char_length(error) <= 2000, true))
);
-- 試験ごとに今のアーカイブ（失敗・無効にしたものを除く）は 1 つ
CREATE UNIQUE INDEX study_archives_current ON study_archives (study_id) WHERE status NOT IN ('failed', 'void');
COMMENT ON TABLE study_archives IS '試験のアーカイブ（DS-13 7 章）。関数だけが書く。DB からの削除の後も残す';

ALTER TABLE study_lifecycle_requests
  ADD CONSTRAINT slr_archive_fk FOREIGN KEY (study_id, archive_id) REFERENCES study_archives (study_id, id);

CREATE FUNCTION study_archives_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c CONSTANT text[] := ARRAY['id', 'study_id', 'number', 'close_request_id', 'requested_by', 'requested_at', 'requested_audit_seq',
                             'request_id', 'object_prefix'];
BEGIN
  IF current_user <> 'edc_owner' THEN
    RAISE EXCEPTION 'study_archives: アーカイブの記録は関数だけが書きます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.status <> OLD.status
     AND (OLD.status, NEW.status) NOT IN (('requested', 'built'), ('requested', 'failed'), ('requested', 'void'),
                                          ('built', 'verified'), ('built', 'failed'), ('built', 'void'), ('verified', 'finalized'),
                                          ('verified', 'void'), ('finalized', 'purging'), ('purging', 'purged'),
                                          ('purged', 'disposing'), ('disposing', 'disposed')) THEN
    RAISE EXCEPTION 'study_archives: % から % には変えられません', OLD.status, NEW.status USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF (SELECT jsonb_object_agg(k, to_jsonb(NEW) -> k) FROM unnest(c) k) IS DISTINCT FROM (SELECT jsonb_object_agg(k, to_jsonb(OLD) -> k) FROM unnest(c) k) THEN
    RAISE EXCEPTION 'study_archives: 依頼の列は変えられません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER study_archives_before_update BEFORE UPDATE ON study_archives
  FOR EACH ROW EXECUTE FUNCTION study_archives_before_update();
CREATE TRIGGER study_archives_no_delete BEFORE DELETE ON study_archives
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER study_archives_no_truncate BEFORE TRUNCATE ON study_archives
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- 非盲検の部分の要約値・ファイル（edc_app からは見えない）
CREATE TABLE unblinded.archive_parts (
  archive_id      bigint PRIMARY KEY,
  study_id        bigint NOT NULL,
  files           jsonb NOT NULL,
  manifest_sha256 text NOT NULL,
  table_digests   jsonb NOT NULL,
  recorded_by     bigint NOT NULL REFERENCES users (id),
  recorded_at     timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_id      text NOT NULL,
  CONSTRAINT uap_archive_fk FOREIGN KEY (study_id, archive_id) REFERENCES study_archives (study_id, id),
  CONSTRAINT uap_sha CHECK (manifest_sha256 ~ '^[0-9a-f]{64}$'),
  CONSTRAINT uap_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE TRIGGER archive_parts_append_only BEFORE UPDATE OR DELETE ON unblinded.archive_parts
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER archive_parts_no_truncate BEFORE TRUNCATE ON unblinded.archive_parts
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 6. 申請・承認の部品
-- ---------------------------------------------------------------------
-- 文脈: 利用者・要求 ID・試験スコープ・経路。全体の権限の操作（廃棄・保存期間の延長・ダウンロード）は全体の読み取りの文脈
CREATE FUNCTION edc_lifecycle_context(p_study_id bigint, p_fn text, p_channels text[], p_global boolean DEFAULT false) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL
     OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION '%: 試験 % は現在の試験スコープにありません', p_fn, p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_global AND NOT edc_global_read() THEN
    RAISE EXCEPTION '%: 全体の権限の操作は全体の読み取りの文脈で行います', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT coalesce(edc_ctx('channel'), '-') = ANY (p_channels) THEN
    RAISE EXCEPTION 'LIFECYCLE_CHANNEL: %: 経路 % では行えません（%）', p_fn, coalesce(edc_ctx('channel'), '-'), array_to_string(p_channels, '・')
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') = 'web' AND edc_ctx('origin') IS DISTINCT FROM 'human' THEN
    RAISE EXCEPTION '%: 画面の操作は人が行います', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
END $$;

-- 権限（8 章）。終了・再開・確定は試験の権限、廃棄・保存期間の延長は全体の権限（DB から削除した後は試験のロールが残らないため）
CREATE FUNCTION edc_lifecycle_permission(p_study_id bigint, p_kind text, p_approve boolean) RETURNS void
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v text;
BEGIN
  IF p_kind IN ('dispose', 'extend') THEN
    v := CASE WHEN p_approve THEN 'archive.approve' ELSE 'archive.manage' END;
    IF NOT edc_has_global_permission(v) THEN
      RAISE EXCEPTION 'LIFECYCLE_PERMISSION: %の%には全体の % の権限が要ります', CASE p_kind WHEN 'dispose' THEN '廃棄' ELSE '保存期間の延長' END,
        CASE WHEN p_approve THEN '承認' ELSE '申請' END, v USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSE
    v := CASE WHEN p_approve THEN 'study.lifecycle_approve' ELSE 'study.lifecycle' END;
    IF NOT edc_has_study_permission(p_study_id, v) THEN
      RAISE EXCEPTION 'LIFECYCLE_PERMISSION: 試験全体の % の権限が要ります', v USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
END $$;

-- 今のアーカイブ（失敗・無効を除く。なければ全列 null）
CREATE FUNCTION edc_archive_current(p_study_id bigint) RETURNS study_archives
LANGUAGE sql STABLE AS $$
  SELECT * FROM study_archives a WHERE a.study_id = p_study_id AND a.status NOT IN ('failed', 'void') ORDER BY a.id DESC LIMIT 1
$$;

-- 終了の条件（6.1）。画面は一覧で示す。すべて ok なら終了を申請・承認できる
CREATE FUNCTION study_close_preconditions(p_study_id bigint) RETURNS TABLE (name text, ok boolean, detail jsonb)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_st text;
  v_n  bigint;
BEGIN
  SELECT st.status INTO v_st FROM studies st WHERE st.id = p_study_id;
  name := 'study_active'; ok := v_st = 'active'; detail := jsonb_build_object('status', v_st);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM data_locks l
   WHERE l.study_id = p_study_id AND l.scope = 'study' AND l.level = 'lock' AND l.released_at IS NULL;
  name := 'study_locked'; ok := v_n > 0; detail := '{}';
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM queries q WHERE q.study_id = p_study_id AND q.status IN ('open', 'answered');
  name := 'no_open_query'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM query_drafts d WHERE d.study_id = p_study_id AND d.status = 'pending';
  name := 'no_pending_query_draft'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM data_lock_releases r WHERE r.study_id = p_study_id AND r.decided_at IS NULL;
  name := 'no_pending_lock_release'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM change_requests c WHERE c.study_id = p_study_id AND c.status = 'pending';
  name := 'no_pending_change_request'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM release_migrations m WHERE m.study_id = p_study_id AND m.status = 'pending';
  name := 'no_pending_migration'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM check_runs r WHERE r.study_id = p_study_id AND r.status IN ('queued', 'running');
  name := 'no_running_check'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM export_jobs j
   WHERE j.study_id = p_study_id AND (j.status IN ('queued', 'running') OR (j.status = 'done' AND j.audited_at IS NULL));
  name := 'exports_settled'; ok := v_n = 0; detail := jsonb_build_object('count', v_n);
  RETURN NEXT;
END $$;

-- 種類ごとの状態の条件。満たさなければ理由（コード付き）、満たせば null
CREATE FUNCTION edc_lifecycle_state_problem(p_study_id bigint, p_kind text, s studies, a study_archives) RETURNS text
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_fail text;
BEGIN
  IF p_kind = 'close' THEN
    IF s.status <> 'active' THEN
      RETURN format('LIFECYCLE_STATE: 試験の状態が %s のため終了できません（active だけ）', s.status);
    END IF;
    SELECT string_agg(c.name, '・' ORDER BY c.name) INTO v_fail FROM study_close_preconditions(p_study_id) c WHERE NOT c.ok;
    IF v_fail IS NOT NULL THEN
      RETURN 'LIFECYCLE_PRECONDITION: 終了の条件を満たしていません: ' || v_fail;
    END IF;
  ELSIF p_kind = 'reopen' THEN
    IF s.status <> 'closed' THEN
      RETURN format('LIFECYCLE_STATE: 試験の状態が %s のため再開できません（closed だけ。アーカイブを確定した後は再開できない）', s.status);
    END IF;
  ELSIF p_kind = 'finalize' THEN
    IF s.status <> 'closed' OR a.status IS DISTINCT FROM 'verified' THEN
      RETURN format('LIFECYCLE_STATE: 確定には終了した試験と検証済みのアーカイブが要ります（試験 %s、アーカイブ %s）', s.status, coalesce(a.status, 'なし'));
    END IF;
  ELSIF p_kind = 'dispose' THEN
    IF s.status <> 'archived' OR a.status IS DISTINCT FROM 'purged' THEN
      RETURN format('LIFECYCLE_STATE: 廃棄には DB から削除済みのアーカイブが要ります（試験 %s、アーカイブ %s）', s.status, coalesce(a.status, 'なし'));
    END IF;
    IF (now() AT TIME ZONE 'Asia/Tokyo')::date < a.retain_until THEN
      RETURN format('RETENTION_NOT_REACHED: 保存期間の満了日（%s）の前は廃棄できません', a.retain_until);
    END IF;
  ELSIF p_kind = 'extend' THEN
    IF s.status <> 'archived' OR a.status IS NULL OR a.status NOT IN ('finalized', 'purged') THEN
      RETURN format('LIFECYCLE_STATE: 保存期間の延長は確定したアーカイブ（finalized・purged。削除の途中・廃棄の承認の後は不可）に行います（試験 %s、アーカイブ %s）',
                    s.status, coalesce(a.status, 'なし'));
    END IF;
  END IF;
  RETURN NULL;
END $$;

-- 延長の新しい満了日（決定 20）: 今の満了日と今日より後で、終了の承認日（日本時間）+ 25 年（URS-REC-002 の上限）まで。満たさなければ理由
CREATE FUNCTION edc_retention_extend_problem(s studies, a study_archives, p_new date) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN p_new IS NULL THEN 'RETENTION_EXTEND: 保存期間の延長には新しい満了日が要ります'
              WHEN p_new <= a.retain_until OR p_new <= (now() AT TIME ZONE 'Asia/Tokyo')::date
                THEN format('RETENTION_EXTEND: 新しい満了日は今の満了日（%s）と今日より後にします（短くはしない）', a.retain_until)
              WHEN p_new > ((s.closed_at AT TIME ZONE 'Asia/Tokyo')::date + interval '25 years')::date
                THEN format('RETENTION_EXTEND: 満了日は終了の承認日から 25 年（%s）までです', ((s.closed_at AT TIME ZONE 'Asia/Tokyo')::date + interval '25 years')::date)
         END
$$;

-- 申請（画面。6.2）。番号はアプリが付ける（lcr_ + ULID）。決定を待つ申請は試験ごとに 1 件。p_retain_until は延長（extend）の新しい満了日
CREATE FUNCTION study_lifecycle_request(p_study_id bigint, p_number text, p_kind text, p_reason text, p_retain_until date DEFAULT NULL) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  s     studies;
  a     study_archives;
  v_pay jsonb := '{}';
  v_bad text;
  v_id  bigint;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('close', 'reopen', 'finalize', 'dispose', 'extend') THEN
    RAISE EXCEPTION 'LIFECYCLE_KIND: 申請の種類 % はありません（close・reopen・finalize・dispose・extend）', coalesce(p_kind, '-')
      USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_lifecycle_context(p_study_id, 'study_lifecycle_request', ARRAY['web'], p_kind IN ('dispose', 'extend'));
  PERFORM edc_lifecycle_permission(p_study_id, p_kind, false);
  IF char_length(btrim(coalesce(p_reason, ''))) NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'LIFECYCLE_REASON: 申請の理由（5〜1000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(p_number, '') !~ '^lcr_[0-9A-Z]{26}$' THEN
    RAISE EXCEPTION 'LIFECYCLE_NUMBER: 申請の番号は lcr_ + ULID です' USING ERRCODE = 'check_violation';
  END IF;
  IF (p_kind = 'extend') <> (p_retain_until IS NOT NULL) THEN
    RAISE EXCEPTION 'RETENTION_EXTEND: %', CASE WHEN p_kind = 'extend' THEN '保存期間の延長には新しい満了日が要ります'
                                                ELSE '新しい満了日は保存期間の延長の申請だけに付けます' END USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO s FROM studies x WHERE x.id = p_study_id FOR UPDATE;
  IF EXISTS (SELECT 1 FROM study_lifecycle_requests r WHERE r.study_id = p_study_id AND r.status = 'pending') THEN
    RAISE EXCEPTION 'LIFECYCLE_PENDING: 決定を待つ申請があります（決定か取り下げの後に申請します）' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  a := edc_archive_current(p_study_id);
  v_bad := edc_lifecycle_state_problem(p_study_id, p_kind, s, a);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%', v_bad USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF p_kind = 'extend' THEN
    v_bad := edc_retention_extend_problem(s, a, p_retain_until);
    IF v_bad IS NOT NULL THEN
      RAISE EXCEPTION '%', v_bad USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  IF p_kind = 'close' THEN
    SELECT jsonb_object_agg(c.name, c.ok) INTO v_pay FROM study_close_preconditions(p_study_id) c;
  ELSIF p_kind IN ('finalize', 'dispose', 'extend') THEN
    v_pay := jsonb_build_object('archive', a.number, 'manifest_sha256', a.manifest_sha256, 'retain_until', a.retain_until);
    IF p_kind = 'extend' THEN
      v_pay := v_pay || jsonb_build_object('retain_until_new', p_retain_until);
    END IF;
  END IF;
  INSERT INTO study_lifecycle_requests (study_id, number, kind, reason, payload, archive_id, requested_by, request_id)
  VALUES (p_study_id, p_number, p_kind, btrim(p_reason), v_pay, CASE WHEN p_kind IN ('finalize', 'dispose', 'extend') THEN a.id END,
          edc_current_user_id(), edc_ctx('request_id'))
  RETURNING id INTO v_id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'study.lifecycle_request', 'target_type', 'study_lifecycle_request', 'target_id', v_id, 'target_ref', p_number,
    'new_value', jsonb_build_object('kind', p_kind, 'payload', v_pay), 'reason', btrim(p_reason))));
  RETURN v_id;
END $$;

-- 承認（画面・人・別人・再認証。6.3）。承認した内容の SHA-256 を署名に残し、種類ごとの効果を同じトランザクションで行う。署名の ID を返す
CREATE FUNCTION study_lifecycle_approve(p_study_id bigint, p_request_id bigint, p_reauth_id bigint, p_comment text DEFAULT NULL) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  q        study_lifecycle_requests;
  s        studies;
  a        study_archives;
  u        record;
  r        signature_reauths;
  v_bad    text;
  v_today  date := (now() AT TIME ZONE 'Asia/Tokyo')::date;
  v_retain date;
  v_arcno  text;
  v_body   jsonb;
  v_hash   bytea;
  v_sig    bigint;
  v_seq    bigint;
  v_action text;
BEGIN
  SELECT * INTO q FROM study_lifecycle_requests x WHERE x.study_id = p_study_id AND x.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'LIFECYCLE_NOT_FOUND: 申請 % がありません', p_request_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_lifecycle_context(p_study_id, 'study_lifecycle_approve', ARRAY['web'], q.kind IN ('dispose', 'extend'));
  PERFORM edc_lifecycle_permission(p_study_id, q.kind, true);
  IF p_comment IS NOT NULL AND char_length(btrim(p_comment)) > 1000 THEN
    RAISE EXCEPTION 'LIFECYCLE_REASON: コメントは 1000 文字までです' USING ERRCODE = 'check_violation';
  END IF;
  IF q.status <> 'pending' THEN
    RAISE EXCEPTION 'LIFECYCLE_STATE: 決定済み（%）の申請です', q.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF q.requested_by = edc_current_user_id() THEN
    RAISE EXCEPTION 'SOD_VIOLATION: 申請した人は承認できません（別の人が承認します）' USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- 試験の排他: 書き込み中（共有で持つ）が終わるのを待ち、以降の書き込みは新しい状態を見て判定する（4.3）
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.lock.' || p_study_id, 0));
  SELECT * INTO s FROM studies x WHERE x.id = p_study_id FOR UPDATE;
  a := edc_archive_current(p_study_id);
  IF q.kind IN ('finalize', 'dispose', 'extend') AND a.id IS DISTINCT FROM q.archive_id THEN
    RAISE EXCEPTION 'LIFECYCLE_STATE: 申請の後にアーカイブが変わっています（申請し直します）' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  v_bad := edc_lifecycle_state_problem(p_study_id, q.kind, s, a);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%', v_bad USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF q.kind = 'extend' THEN
    IF (q.payload ->> 'retain_until')::date IS DISTINCT FROM a.retain_until THEN
      RAISE EXCEPTION 'LIFECYCLE_STATE: 申請の後に満了日が変わっています（申請し直します）' USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    v_retain := (q.payload ->> 'retain_until_new')::date;
    v_bad := edc_retention_extend_problem(s, a, v_retain);
    IF v_bad IS NOT NULL THEN
      RAISE EXCEPTION '%', v_bad USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  SELECT x.login, x.name_ja || coalesce(' (' || x.name_en || ')', '') AS name INTO u FROM users x WHERE x.id = edc_current_user_id();
  r := edc_consume_reauth(p_reauth_id);

  -- 承認した内容（6.3）
  IF q.kind = 'close' THEN
    v_retain := (v_today + make_interval(years => s.retention_years))::date;
    v_arcno := 'arc_' || substr(q.number, 5);
    v_body := jsonb_build_object('meaning', '試験を終了し、アーカイブを作る', 'study', s.oid, 'request', q.number, 'reason', q.reason,
                                 'retention_years', s.retention_years, 'retain_until', v_retain, 'archive', v_arcno,
                                 'preconditions', q.payload);
  ELSIF q.kind = 'reopen' THEN
    v_body := jsonb_build_object('meaning', '終了した試験を再開する（作ったアーカイブは無効にする）', 'study', s.oid, 'request', q.number,
                                 'reason', q.reason, 'archive', a.number);
  ELSIF q.kind = 'finalize' THEN
    v_body := jsonb_build_object('meaning', 'アーカイブを確定し、照合の後に試験のデータを DB から削除する', 'study', s.oid,
                                 'request', q.number, 'reason', q.reason, 'archive', a.number, 'manifest_sha256', a.manifest_sha256,
                                 'tables_sha256', encode(sha256(convert_to(a.table_digests::text, 'UTF8')), 'hex'),
                                 'snapshot_at', edc_utc(a.snapshot_at), 'retain_until', a.retain_until);
  ELSIF q.kind = 'dispose' THEN
    v_body := jsonb_build_object('meaning', '保存期間が満了したアーカイブを廃棄する', 'study', s.oid, 'request', q.number,
                                 'reason', q.reason, 'archive', a.number, 'manifest_sha256', a.manifest_sha256, 'retain_until', a.retain_until);
  ELSE
    v_body := jsonb_build_object('meaning', '保存期間を延長する（アーカイブと監査証跡の保持期限も延ばす。短くはしない）', 'study', s.oid,
                                 'request', q.number, 'reason', q.reason, 'archive', a.number, 'manifest_sha256', a.manifest_sha256,
                                 'retain_until', a.retain_until, 'retain_until_new', v_retain);
  END IF;
  v_hash := sha256(convert_to(v_body::text, 'UTF8'));
  INSERT INTO study_lifecycle_approvals (study_id, lifecycle_request_id, kind, meaning, signer_id, signer_login, signer_name,
                                         content_sha256, reauth_id, reauth_kind, comment, request_id)
  VALUES (p_study_id, q.id, q.kind, 'approval', edc_current_user_id(), u.login, u.name, v_hash, r.id, r.kind,
          nullif(btrim(coalesce(p_comment, '')), ''), edc_ctx('request_id'))
  RETURNING id INTO v_sig;
  UPDATE study_lifecycle_requests
     SET status = 'approved', decided_by = edc_current_user_id(), decided_at = clock_timestamp(),
         decision_comment = nullif(btrim(coalesce(p_comment, '')), ''), decide_request_id = edc_ctx('request_id')
   WHERE id = q.id;

  -- 効果
  IF q.kind = 'close' THEN
    UPDATE studies SET status = 'closed', closed_at = clock_timestamp(), retain_until = v_retain, updated_at = now() WHERE id = s.id;
    v_action := 'study.close';
  ELSIF q.kind = 'reopen' THEN
    UPDATE study_archives SET status = 'void' WHERE study_id = p_study_id AND status IN ('requested', 'built', 'verified');
    UPDATE studies SET status = 'active', closed_at = NULL, retain_until = NULL, updated_at = now() WHERE id = s.id;
    v_action := 'study.reopen';
  ELSIF q.kind = 'finalize' THEN
    UPDATE study_archives SET status = 'finalized', finalized_at = clock_timestamp() WHERE id = a.id;
    UPDATE studies SET status = 'archived', archived_at = clock_timestamp(), updated_at = now() WHERE id = s.id;
    v_action := 'archive.finalize';
  ELSIF q.kind = 'dispose' THEN
    UPDATE study_archives SET status = 'disposing' WHERE id = a.id;
    v_action := 'archive.dispose_approve';
  ELSE
    -- 延長: 満了日を延ばし、通知の記録を空にする（新しい満了日の 180・30 日前に改めて通知する。前の通知は監査証跡に残る）。
    -- Object Lock の保持期限はワーカーが延ばし直して記録する（archive_object_lock_due → archive_record_object_lock）
    UPDATE study_archives SET retain_until = v_retain, notified_180_at = NULL, notified_30_at = NULL WHERE id = a.id;
    UPDATE studies SET retain_until = v_retain, updated_at = now() WHERE id = s.id;
    v_action := 'archive.retention_extend';
  END IF;
  SELECT max(x.out_seq) INTO v_seq FROM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', v_action, 'target_type', 'study_lifecycle_request', 'target_id', q.id, 'target_ref', q.number,
    'new_value', v_body || jsonb_build_object('approval_id', v_sig, 'signer_name', u.name, 'content_sha256', encode(v_hash, 'hex'),
                                              'reauth_kind', r.kind),
    'reason', nullif(btrim(coalesce(p_comment, '')), '')))) x;
  -- 終了: アーカイブを依頼する（監査証跡の終了の記録まで含める）
  IF q.kind = 'close' THEN
    INSERT INTO study_archives (study_id, number, close_request_id, requested_by, requested_audit_seq, request_id, retain_until, object_prefix)
    VALUES (p_study_id, v_arcno, q.id, edc_current_user_id(), v_seq, edc_ctx('request_id'), v_retain, format('archive/%s/%s', s.oid, v_arcno));
  END IF;
  RETURN v_sig;
END $$;

-- 却下（画面・人・承認の権限・理由 5 文字以上。申請した人は却下できない＝取り下げを使う）
CREATE FUNCTION study_lifecycle_reject(p_study_id bigint, p_request_id bigint, p_comment text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  q study_lifecycle_requests;
BEGIN
  SELECT * INTO q FROM study_lifecycle_requests x WHERE x.study_id = p_study_id AND x.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'LIFECYCLE_NOT_FOUND: 申請 % がありません', p_request_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_lifecycle_context(p_study_id, 'study_lifecycle_reject', ARRAY['web'], q.kind IN ('dispose', 'extend'));
  PERFORM edc_lifecycle_permission(p_study_id, q.kind, true);
  IF char_length(btrim(coalesce(p_comment, ''))) NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'LIFECYCLE_REASON: 却下の理由（5〜1000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  IF q.status <> 'pending' THEN
    RAISE EXCEPTION 'LIFECYCLE_STATE: 決定済み（%）の申請です', q.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF q.requested_by = edc_current_user_id() THEN
    RAISE EXCEPTION 'SOD_VIOLATION: 申請した人は却下できません（取り下げます）' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE study_lifecycle_requests
     SET status = 'rejected', decided_by = edc_current_user_id(), decided_at = clock_timestamp(), decision_comment = btrim(p_comment),
         decide_request_id = edc_ctx('request_id')
   WHERE id = q.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'study.lifecycle_reject', 'target_type', 'study_lifecycle_request', 'target_id', q.id, 'target_ref', q.number,
    'new_value', jsonb_build_object('kind', q.kind), 'reason', btrim(p_comment))));
END $$;

-- 取り下げ（申請した本人）
CREATE FUNCTION study_lifecycle_withdraw(p_study_id bigint, p_request_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  q study_lifecycle_requests;
BEGIN
  SELECT * INTO q FROM study_lifecycle_requests x WHERE x.study_id = p_study_id AND x.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'LIFECYCLE_NOT_FOUND: 申請 % がありません', p_request_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_lifecycle_context(p_study_id, 'study_lifecycle_withdraw', ARRAY['web'], q.kind IN ('dispose', 'extend'));
  IF q.requested_by <> edc_current_user_id() THEN
    RAISE EXCEPTION 'LIFECYCLE_PERMISSION: 取り下げられるのは申請した本人だけです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF q.status <> 'pending' THEN
    RAISE EXCEPTION 'LIFECYCLE_STATE: 決定済み（%）の申請です', q.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  UPDATE study_lifecycle_requests
     SET status = 'withdrawn', decided_by = edc_current_user_id(), decided_at = clock_timestamp(), decide_request_id = edc_ctx('request_id')
   WHERE id = q.id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'study.lifecycle_withdraw', 'target_type', 'study_lifecycle_request', 'target_id', q.id, 'target_ref', q.number,
    'new_value', jsonb_build_object('kind', q.kind))));
END $$;

-- ---------------------------------------------------------------------
-- 7. アーカイブの作成（7 章）
-- ---------------------------------------------------------------------
-- アーカイブを読み、文脈を確かめる
CREATE FUNCTION edc_archive_for(p_archive_id bigint, p_fn text, p_channels text[], p_global boolean DEFAULT false, p_lock boolean DEFAULT true)
RETURNS study_archives
LANGUAGE plpgsql AS $$
DECLARE
  a study_archives;
BEGIN
  IF p_lock THEN
    SELECT * INTO a FROM study_archives x WHERE x.id = p_archive_id FOR UPDATE;
  ELSE
    SELECT * INTO a FROM study_archives x WHERE x.id = p_archive_id;
  END IF;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ARCHIVE_NOT_FOUND: アーカイブ % がありません', p_archive_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_lifecycle_context(a.study_id, p_fn, p_channels, p_global);
  RETURN a;
END $$;

-- 区切りの検査（archive_start が返した markers）
CREATE FUNCTION edc_archive_markers(a study_archives, m jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_snap timestamptz;
  v_cut  timestamptz;
  v_seq  bigint;
  v_head bigint;
BEGIN
  IF jsonb_typeof(m) IS DISTINCT FROM 'object'
     OR (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(m) k)
        IS DISTINCT FROM ARRAY['access_cutoff', 'audit_through_seq', 'snapshot_at', 'study_version_id'] THEN
    RAISE EXCEPTION 'ARCHIVE_MARKERS: 区切りは archive_start が返した markers（snapshot_at・audit_through_seq・access_cutoff・study_version_id）です'
      USING ERRCODE = 'check_violation';
  END IF;
  BEGIN
    v_snap := (m ->> 'snapshot_at')::timestamptz;
    v_cut := (m ->> 'access_cutoff')::timestamptz;
    v_seq := (m ->> 'audit_through_seq')::bigint;
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'ARCHIVE_MARKERS: 区切りの値の形が違います' USING ERRCODE = 'check_violation';
  END;
  SELECT h.last_seq INTO v_head FROM audit_heads h WHERE h.study_id = a.study_id;
  IF v_snap IS NULL OR v_snap < a.requested_at OR v_snap > clock_timestamp() OR v_cut IS DISTINCT FROM v_snap - interval '10 minutes'
     OR v_seq IS NULL OR v_seq < a.requested_audit_seq OR v_seq > v_head
     OR (m ->> 'study_version_id')::bigint IS DISTINCT FROM edc_study_version_id(a.study_id) THEN
    RAISE EXCEPTION 'ARCHIVE_MARKERS: 区切りが合いません（抽出時点・監査証跡の末尾・アクセスログの区切り・入力に使う版）'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN m;
END $$;

-- アーカイブに入れる表（盲検の部分）
CREATE FUNCTION edc_archive_blinded_tables() RETURNS text[]
LANGUAGE sql STABLE AS $$
  SELECT array_agg(t.table_name ORDER BY t.table_name) FROM edc_archive_tables t
   WHERE t.schema_name = 'public' AND t.class IN ('data', 'log', 'record')
$$;
CREATE FUNCTION edc_archive_unblinded_tables() RETURNS text[]
LANGUAGE sql STABLE AS $$
  SELECT array_agg(t.table_name ORDER BY t.table_name) FROM edc_archive_tables t WHERE t.schema_name = 'unblinded' AND t.class = 'data'
$$;

-- 作り直し（画面。作成・検証に失敗した後）。番号はアプリが付ける（arc_ + ULID）
CREATE FUNCTION archive_retry(p_study_id bigint, p_number text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  s     studies;
  v_req bigint;
  v_seq bigint;
  v_id  bigint;
BEGIN
  PERFORM edc_lifecycle_context(p_study_id, 'archive_retry', ARRAY['web']);
  PERFORM edc_lifecycle_permission(p_study_id, 'close', false);
  IF coalesce(p_number, '') !~ '^arc_[0-9A-Z]{26}$' THEN
    RAISE EXCEPTION 'ARCHIVE_NUMBER: アーカイブの番号は arc_ + ULID です' USING ERRCODE = 'check_violation';
  END IF;
  -- 付与の取り消し（試験のロックを共有で持つ）が終わるのを待つ。依頼の後の取り消しは作成中を見て止まる（4.3）
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.lock.' || p_study_id, 0));
  SELECT * INTO s FROM studies x WHERE x.id = p_study_id FOR UPDATE;
  IF s.status <> 'closed' OR (edc_archive_current(p_study_id)).id IS NOT NULL THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 作り直せるのは、終了した試験でアーカイブが失敗したときだけです' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT r.id INTO v_req FROM study_lifecycle_requests r
   WHERE r.study_id = p_study_id AND r.kind = 'close' AND r.status = 'approved' ORDER BY r.id DESC LIMIT 1;
  SELECT max(x.out_seq) INTO v_seq FROM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.retry', 'target_type', 'study', 'target_id', p_study_id, 'target_ref', p_number))) x;
  INSERT INTO study_archives (study_id, number, close_request_id, requested_by, requested_audit_seq, request_id, retain_until, object_prefix)
  VALUES (p_study_id, p_number, v_req, edc_current_user_id(), v_seq, edc_ctx('request_id'), s.retain_until,
          format('archive/%s/%s', s.oid, p_number))
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- 開始（ワーカー。REPEATABLE READ のトランザクションの最初の文で呼ぶ）。書き込みはしない。区切りとファイルの構成を返す
CREATE FUNCTION archive_start(p_archive_id bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a    study_archives;
  v_ts timestamptz := statement_timestamp();
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_start', ARRAY['system'], false, false);
  IF current_setting('transaction_isolation') NOT IN ('repeatable read', 'serializable') THEN
    RAISE EXCEPTION 'ARCHIVE_SNAPSHOT: アーカイブの行は REPEATABLE READ のトランザクションで読みます' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF a.status <> 'requested' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN jsonb_build_object(
    'archive', a.number, 'object_prefix', a.object_prefix, 'retain_until', a.retain_until,
    'markers', jsonb_build_object('snapshot_at', edc_utc(v_ts), 'access_cutoff', edc_utc(v_ts - interval '10 minutes'),
                                  'audit_through_seq', (SELECT h.last_seq FROM audit_heads h WHERE h.study_id = a.study_id),
                                  'study_version_id', edc_study_version_id(a.study_id)),
    'tables', to_jsonb(edc_archive_blinded_tables() || 'users'::text),   -- users = 利用者の一覧（決定 22）
    'sites', coalesce((SELECT jsonb_agg(ss.site_code ORDER BY ss.site_code) FROM study_sites ss
                        WHERE ss.study_id = a.study_id AND EXISTS (SELECT 1 FROM subjects x WHERE x.study_id = a.study_id AND x.study_site_id = ss.id)),
                      '[]'),
    'documents', (SELECT count(*) FROM protocol_documents d WHERE d.study_id = a.study_id));
END $$;

-- 行（ワーカー。開始と同じトランザクション）。p_table は盲検の部分の表、users（利用者の一覧）、又は audit_chain（監査証跡の連鎖のファイル）
CREATE FUNCTION archive_table_rows(p_archive_id bigint, p_table text, p_markers jsonb) RETURNS TABLE (n bigint, line text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
  m jsonb;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_table_rows', ARRAY['system'], false, false);
  IF current_setting('transaction_isolation') NOT IN ('repeatable read', 'serializable') THEN
    RAISE EXCEPTION 'ARCHIVE_SNAPSHOT: アーカイブの行は REPEATABLE READ のトランザクションで読みます' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF a.status <> 'requested' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  m := edc_archive_markers(a, p_markers);
  IF p_table = 'audit_chain' THEN
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_chain_source('public.audit_events', edc_archive_cond('audit_events', a.study_id, m, 'head')));
  ELSIF p_table = 'users' THEN
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_users_source(a.study_id, 'public.audit_events', edc_archive_cond('audit_events', a.study_id, m, 'head'),
                                                                         'public.access_logs', edc_archive_cond('access_logs', a.study_id, m, 'head')));
  ELSIF p_table = ANY (edc_archive_blinded_tables()) THEN
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_source('public', p_table, format('public.%I', p_table),
                                                                   edc_archive_cond(p_table, a.study_id, m, 'head')));
  ELSE
    RAISE EXCEPTION 'ARCHIVE_TABLE: 表 % はアーカイブの盲検の部分にありません', coalesce(p_table, '-') USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- データの出力（data/。7.1 の 3。DS-12 の形式）の行（ワーカー。開始と同じトランザクション。2026-12-18 のユーザーの選択「すべて入れる」）:
-- 症例・値はデータの出力と同じ問い合わせ（edc_data_subject_rows・edc_data_item_rows）で、すべての施設・入力中の値（form_status 付き）・
-- identifiable の値を含める。群はキーオープン（DS-09 8.1）の後だけ（archive_data_key_open_rows。承認済みのキーオープンがなければ断る）
-- （確かめる部品は所有者の権限。行は呼び出し元の権限（RLS の下）で読む）
CREATE FUNCTION edc_archive_data(p_archive_id bigint, p_fn text) RETURNS study_archives
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
BEGIN
  a := edc_archive_for(p_archive_id, p_fn, ARRAY['system'], false, false);
  IF current_setting('transaction_isolation') NOT IN ('repeatable read', 'serializable') THEN
    RAISE EXCEPTION 'ARCHIVE_SNAPSHOT: アーカイブの行は REPEATABLE READ のトランザクションで読みます' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF a.status <> 'requested' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN a;
END $$;

CREATE FUNCTION archive_data_subject_rows(p_archive_id bigint)
RETURNS TABLE (site_code text, subject_no text, status text, is_test boolean, enrolled_on date, eligibility_confirmed_on date,
               randomized_on date, treatment_ended_on date, ended_on date, consent_withdrawn_on date, withdrawal_data_use text,
               excluded boolean, cohort text, rand_dates jsonb)
LANGUAGE plpgsql AS $$
DECLARE
  a study_archives := edc_archive_data(p_archive_id, 'archive_data_subject_rows');
BEGIN
  RETURN QUERY SELECT * FROM edc_data_subject_rows(a.study_id, edc_study_version_id(a.study_id), NULL);
END $$;

CREATE FUNCTION archive_data_item_rows(p_archive_id bigint, p_form_oid text DEFAULT NULL)
RETURNS TABLE (dataset text, site_code text, subject_no text, excluded boolean, event_oid text, visitnum numeric, repeat_no integer,
               form_oid text, form_status text, group_oid text, row_no integer, row_removed boolean, item_oid text, data_type text,
               state text, value text, masked boolean, source text, version integer,
               entered_by text, entered_at timestamptz, updated_by text, updated_at timestamptz)
LANGUAGE plpgsql AS $$
DECLARE
  a study_archives := edc_archive_data(p_archive_id, 'archive_data_item_rows');
BEGIN
  RETURN QUERY SELECT * FROM edc_data_item_rows(a.study_id, edc_study_version_id(a.study_id), NULL, true, true, p_form_oid);
END $$;

-- 群（キーオープンの後だけ）。群を読むため所有者の権限
CREATE FUNCTION archive_data_key_open_rows(p_archive_id bigint)
RETURNS TABLE (site_code text, subject_no text, allocation_no text, arm text, levels text[], rand_id text, stage integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives := edc_archive_data(p_archive_id, 'archive_data_key_open_rows');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM key_opens k WHERE k.study_id = a.study_id AND k.status = 'approved') THEN
    RAISE EXCEPTION 'ARCHIVE_KEY_OPEN: 試験 % はキーオープンの前です（アーカイブの data/ に群は入れません）', a.study_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN QUERY SELECT * FROM edc_data_key_open_rows(a.study_id, NULL);
END $$;

-- 症例 PDF（casebooks/。7.2。段階 16 の 16-3。2026-12-18 のユーザーの選択「フォームごとにまとめる」「症例の監査証跡すべて」「すべて」）の
-- 変更の履歴・クエリ・署名（ワーカー。開始と同じトランザクションなので、監査証跡は開始の区切り（audit_through_seq）までと同じ行）。
-- 変更の履歴は症例に結び付いた監査証跡のすべて（identifiable の値も伏せない。data/ と同じ）。フォームの記録に結び付けられる行
-- （フォーム・値・行・クエリ・クエリの案・SDV・フォームへの署名）には Visit・回・フォームを付け、ほかの行（症例の登録・状態・Visit・割付・
-- 症例への署名など）は form_oid を null にする。クエリはやりとりを含めすべて（閉じた・取り消したものも）、署名は無効になったものも含める
CREATE FUNCTION archive_casebook_audit_rows(p_archive_id bigint)
RETURNS TABLE (site_code text, subject_no text, seq bigint, occurred_at timestamptz, actor_login text, actor_name text, channel text,
               origin text, action text, target_type text, target_ref text, event_oid text, repeat_no integer, form_oid text,
               item_oid text, row_no integer, old_value jsonb, new_value jsonb, reason text, test_role text)
LANGUAGE plpgsql AS $$
DECLARE
  a study_archives := edc_archive_data(p_archive_id, 'archive_casebook_audit_rows');
BEGIN
  RETURN QUERY
  SELECT ss.site_code, s.subject_no, e.seq, e.occurred_at, e.actor_login, u.name_ja, e.channel, e.origin, e.action, e.target_type,
         e.target_ref, coalesce(ei.event_oid, e.event_oid), ei.repeat_no, fi.form_oid, e.item_oid, e.row_no, e.old_value, e.new_value,
         e.reason, e.test_role
    FROM audit_events e
    JOIN subjects s ON s.study_id = e.study_id AND s.id = e.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
    JOIN users u ON u.id = e.actor_id
    CROSS JOIN LATERAL (
      SELECT CASE e.target_type
               WHEN 'form_instance' THEN e.target_id
               WHEN 'item_data' THEN (SELECT d.form_instance_id FROM item_data d WHERE d.study_id = e.study_id AND d.id = e.target_id)
               WHEN 'query' THEN (SELECT q.form_instance_id FROM queries q WHERE q.study_id = e.study_id AND q.id = e.target_id)
               WHEN 'query_draft' THEN (SELECT q.form_instance_id FROM query_drafts q WHERE q.study_id = e.study_id AND q.id = e.target_id)
               WHEN 'sdv_record' THEN (SELECT r.form_instance_id FROM sdv_records r WHERE r.study_id = e.study_id AND r.id = e.target_id)
               WHEN 'signature' THEN (SELECT g.target_id FROM signatures g
                                       WHERE g.study_id = e.study_id AND g.id = e.target_id AND g.target_type = 'form_instance')
             END AS form_instance_id) x
    LEFT JOIN form_instances fi ON fi.study_id = e.study_id AND fi.id = x.form_instance_id
    LEFT JOIN event_instances ei ON ei.study_id = e.study_id
                                AND ei.id = coalesce(fi.event_instance_id, CASE WHEN e.target_type = 'event_instance' THEN e.target_id END)
   WHERE e.study_id = a.study_id
   ORDER BY ss.site_code, s.subject_no, e.seq;
END $$;

CREATE FUNCTION archive_casebook_query_rows(p_archive_id bigint)
RETURNS TABLE (number text, site_code text, subject_no text, event_oid text, repeat_no integer, form_oid text, group_oid text,
               row_no integer, item_oid text, check_oid text, origin text, status text, text_ja text, text_en text,
               raised_by text, raised_at timestamptz, channel text, answer_count integer, reopen_count integer,
               closed_by text, closed_at timestamptz, close_kind text, messages jsonb)
LANGUAGE plpgsql AS $$
DECLARE
  a study_archives := edc_archive_data(p_archive_id, 'archive_casebook_query_rows');
BEGIN
  RETURN QUERY SELECT * FROM edc_query_rows(a.study_id, NULL);
END $$;

CREATE FUNCTION archive_casebook_signature_rows(p_archive_id bigint)
RETURNS TABLE (site_code text, subject_no text, target_type text, target_ref text, meaning text, signer_login text, signer_name text,
               signed_at timestamptz, content_sha256 text, invalidated_at timestamptz, invalidated_reason text,
               event_oid text, repeat_no integer, form_oid text)
LANGUAGE plpgsql AS $$
DECLARE
  a study_archives := edc_archive_data(p_archive_id, 'archive_casebook_signature_rows');
BEGIN
  RETURN QUERY SELECT * FROM edc_signature_rows(a.study_id, NULL);
END $$;

-- 完了（ワーカー。行を読んだトランザクションをコミットした後に、READ COMMITTED の別のトランザクションで）。
-- DB が要約値を計算し直して報告と照合する（データの表は終了の後に変わらず、監査証跡・アクセスログは区切りまでのため一致する）
CREATE FUNCTION archive_finish(p_archive_id bigint, p_markers jsonb, p_files jsonb, p_manifest_sha256 text, p_digests jsonb)
RETURNS study_archives
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a       study_archives;
  m       jsonb;
  v_t     text;
  v_db    jsonb;
  v_req   text[];
  v_keys  text[] := edc_archive_blinded_tables() || ARRAY['users', 'audit_chain'];
  v_docs  bigint;
  v_rows  numeric := 0;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_finish', ARRAY['system']);
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'ARCHIVE_SNAPSHOT: 完了は READ COMMITTED の別のトランザクションで記録します（監査証跡を書くため）'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF a.status <> 'requested' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  m := edc_archive_markers(a, p_markers);
  IF coalesce(p_manifest_sha256, '') !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: manifest の SHA-256（16 進 64 桁）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  -- 要るファイル（7.2）: manifest・検証ツール・CRF・監査証跡の連鎖・表ごとの行（利用者の一覧を含む）・施設ごとの症例 PDF
  v_req := ARRAY['manifest.json', 'tools/verify_archive.py', 'crf/crf_blank.pdf', 'crf/acrf.pdf', 'audit/audit_chain.tsv']
           || ARRAY(SELECT 'db/' || x || '.jsonl' FROM unnest(edc_archive_blinded_tables() || 'users'::text) x)
           || ARRAY(SELECT 'casebooks/' || ss.site_code || '.zip' FROM study_sites ss
                     WHERE ss.study_id = a.study_id AND EXISTS (SELECT 1 FROM subjects x WHERE x.study_id = a.study_id AND x.study_site_id = ss.id));
  PERFORM edc_archive_check_files(p_files, v_req);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_files) e WHERE e ->> 'name' LIKE 'data/%') THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: データの出力（data/）がありません' USING ERRCODE = 'check_violation';
  END IF;
  SELECT count(*) INTO v_docs FROM protocol_documents d WHERE d.study_id = a.study_id;
  IF (SELECT count(*) FROM jsonb_array_elements(p_files) e WHERE e ->> 'name' LIKE 'documents/%') < v_docs THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: 試験の文書（documents/）が % 件より少ないです', v_docs USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_archive_check_digests(p_digests, v_keys);
  -- 照合（7.3）
  FOREACH v_t IN ARRAY v_keys LOOP
    IF v_t = 'audit_chain' THEN
      v_db := edc_archive_digest(edc_archive_chain_source('public.audit_events', edc_archive_cond('audit_events', a.study_id, m, 'head')));
      IF (v_db ->> 'rows')::bigint <> (m ->> 'audit_through_seq')::bigint THEN
        RAISE EXCEPTION 'ARCHIVE_CHAIN: 監査証跡の行数（%）が連番（%）と合いません', v_db ->> 'rows', m ->> 'audit_through_seq'
          USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
    ELSE
      IF v_t = 'users' THEN
        -- 利用者の一覧は共有の表のため、作成の途中で氏名・ログイン ID が変わると一致しない（失敗として記録し、作り直す）
        v_db := edc_archive_digest(edc_archive_users_source(a.study_id, 'public.audit_events', edc_archive_cond('audit_events', a.study_id, m, 'head'),
                                                            'public.access_logs', edc_archive_cond('access_logs', a.study_id, m, 'head')));
      ELSE
        v_db := edc_archive_table_digest('public', v_t, a.study_id, m, 'head');
      END IF;
      IF (SELECT (e ->> 'rows')::numeric FROM jsonb_array_elements(p_files) e WHERE e ->> 'name' = 'db/' || v_t || '.jsonl')
         IS DISTINCT FROM (v_db ->> 'rows')::numeric THEN
        RAISE EXCEPTION 'ARCHIVE_FILES: db/%.jsonl の行数が DB と違います', v_t USING ERRCODE = 'check_violation';
      END IF;
      v_rows := v_rows + (v_db ->> 'rows')::numeric;
    END IF;
    PERFORM edc_archive_compare(v_t, v_db, p_digests -> v_t);
  END LOOP;
  UPDATE study_archives
     SET status = 'built', snapshot_at = (m ->> 'snapshot_at')::timestamptz, audit_through_seq = (m ->> 'audit_through_seq')::bigint,
         access_cutoff = (m ->> 'access_cutoff')::timestamptz, study_version_id = (m ->> 'study_version_id')::bigint,
         files = p_files, manifest_sha256 = p_manifest_sha256, table_digests = p_digests, built_at = clock_timestamp()
   WHERE id = a.id
  RETURNING * INTO a;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.build', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('snapshot_at', edc_utc(a.snapshot_at), 'audit_through_seq', a.audit_through_seq,
                                    'access_cutoff', edc_utc(a.access_cutoff), 'study_version_id', a.study_version_id,
                                    'tables', cardinality(v_keys) - 1, 'rows', v_rows, 'files', jsonb_array_length(p_files),
                                    'manifest_sha256', p_manifest_sha256))));
  RETURN a;
END $$;

-- 失敗（ワーカー。作成・非盲検の部分の失敗）
CREATE FUNCTION archive_fail(p_archive_id bigint, p_error text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_fail', ARRAY['system']);
  IF a.status NOT IN ('requested', 'built') THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF char_length(btrim(coalesce(p_error, ''))) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'ARCHIVE_FAIL: 失敗の内容（1〜2000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE study_archives SET status = 'failed', error = btrim(p_error) WHERE id = a.id;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.fail', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('from', a.status, 'error', btrim(p_error)))));
END $$;

-- 非盲検の部分の行（ワーカー。edc_unblinded の接続、REPEATABLE READ）
CREATE FUNCTION unblinded.archive_unblinded_rows(p_archive_id bigint, p_table text) RETURNS TABLE (n bigint, line text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_unblinded_rows', ARRAY['system'], false, false);
  IF current_setting('transaction_isolation') NOT IN ('repeatable read', 'serializable') THEN
    RAISE EXCEPTION 'ARCHIVE_SNAPSHOT: アーカイブの行は REPEATABLE READ のトランザクションで読みます' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF a.status <> 'built' OR a.unblinded_at IS NOT NULL THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 非盲検の部分は、盲検の部分ができた後に 1 回だけ作ります（%）', a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT coalesce(p_table = ANY (edc_archive_unblinded_tables()), false) THEN
    RAISE EXCEPTION 'ARCHIVE_TABLE: 表 % はアーカイブの非盲検の部分にありません', coalesce(p_table, '-') USING ERRCODE = 'check_violation';
  END IF;
  RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_source('unblinded', p_table, format('unblinded.%I', p_table),
                                                                 edc_archive_cond(p_table, a.study_id, NULL, 'all')));
END $$;

-- 非盲検の部分の完了（ワーカー。READ COMMITTED）。要約値は unblinded.archive_parts だけに残す
CREATE FUNCTION unblinded.archive_unblinded_finish(p_archive_id bigint, p_files jsonb, p_manifest_sha256 text, p_digests jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a      study_archives;
  v_t    text;
  v_db   jsonb;
  v_keys text[] := edc_archive_unblinded_tables();
  v_rows numeric := 0;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_unblinded_finish', ARRAY['system']);
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'ARCHIVE_SNAPSHOT: 完了は READ COMMITTED の別のトランザクションで記録します（監査証跡を書くため）'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF a.status <> 'built' OR a.unblinded_at IS NOT NULL THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 非盲検の部分は、盲検の部分ができた後に 1 回だけ作ります（%）', a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF coalesce(p_manifest_sha256, '') !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: manifest の SHA-256（16 進 64 桁）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_archive_check_files(p_files, ARRAY['db_unblinded/manifest.json']
                                           || ARRAY(SELECT 'db_unblinded/' || x || '.jsonl' FROM unnest(v_keys) x));
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_files) e WHERE e ->> 'name' NOT LIKE 'db\_unblinded/%') THEN
    RAISE EXCEPTION 'ARCHIVE_FILES: 非盲検の部分のファイルは db_unblinded/ に置きます' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_archive_check_digests(p_digests, v_keys);
  FOREACH v_t IN ARRAY v_keys LOOP
    v_db := edc_archive_digest(edc_archive_source('unblinded', v_t, format('unblinded.%I', v_t), edc_archive_cond(v_t, a.study_id, NULL, 'all')));
    PERFORM edc_archive_compare('unblinded.' || v_t, v_db, p_digests -> v_t);
    v_rows := v_rows + (v_db ->> 'rows')::numeric;
  END LOOP;
  INSERT INTO unblinded.archive_parts (archive_id, study_id, files, manifest_sha256, table_digests, recorded_by, request_id)
  VALUES (a.id, a.study_id, p_files, p_manifest_sha256, p_digests, edc_current_user_id(), edc_ctx('request_id'));
  UPDATE study_archives SET unblinded_at = clock_timestamp() WHERE id = a.id;
  -- 監査証跡には表と行の数だけ（群・要約値を書かない）
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.build_unblinded', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('tables', cardinality(v_keys), 'rows', v_rows, 'files', jsonb_array_length(p_files)))));
END $$;

-- 独立した検証の結果（7.4、9.5）。p_report: {tool, tool_version, files_checked, tables_checked, chain_ok, problems,
-- manifest_sha256, addendum_manifest_sha256}。合格（p_ok）は、問題 0 件・連鎖が正しい・p_files 以上のファイルを確かめた・
-- 確かめた manifest.json と追補の manifest.json の SHA-256 が DB の記録と同じ（追補がなければ null）とき
CREATE FUNCTION edc_archive_report_ok(p_report jsonb, p_ok boolean, p_files integer, p_manifest text, p_addendum text) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN jsonb_typeof(p_report) IS DISTINCT FROM 'object' OR p_ok IS NULL THEN false
    WHEN (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(p_report) k)
         IS DISTINCT FROM ARRAY['addendum_manifest_sha256', 'chain_ok', 'files_checked', 'manifest_sha256', 'problems', 'tables_checked',
                                'tool', 'tool_version'] THEN false
    WHEN jsonb_typeof(p_report -> 'problems') <> 'array' OR jsonb_typeof(p_report -> 'chain_ok') <> 'boolean'
         OR jsonb_typeof(p_report -> 'files_checked') <> 'number' THEN false
    WHEN NOT p_ok THEN true
    ELSE jsonb_array_length(p_report -> 'problems') = 0 AND (p_report ->> 'chain_ok')::boolean
         AND (p_report ->> 'files_checked')::numeric >= p_files
         AND p_report ->> 'manifest_sha256' IS NOT DISTINCT FROM p_manifest
         AND p_report ->> 'addendum_manifest_sha256' IS NOT DISTINCT FROM p_addendum
  END
$$;

-- 独立した検証ツールの結果（ワーカー。7.4）。p_report は edc_archive_report_ok の形
CREATE FUNCTION archive_record_verification(p_archive_id bigint, p_ok boolean, p_report jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_record_verification', ARRAY['system']);
  IF a.status <> 'built' OR a.unblinded_at IS NULL THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 検証は盲検・非盲検の両方の部分ができた後です（%）', a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT edc_archive_report_ok(p_report, p_ok, jsonb_array_length(a.files), a.manifest_sha256, NULL) THEN
    RAISE EXCEPTION 'ARCHIVE_VERIFY: 検証の結果は {tool, tool_version, files_checked, tables_checked, chain_ok, problems, manifest_sha256, addendum_manifest_sha256} で、合格は問題 0 件・連鎖が正しい・全ファイルを確かめた・このアーカイブの manifest を確かめた（追補なし）とき'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_ok THEN
    UPDATE study_archives SET status = 'verified', verification = p_report, verified_at = clock_timestamp() WHERE id = a.id;
  ELSE
    UPDATE study_archives SET status = 'failed', verification = p_report,
           error = left('検証で問題: ' || (p_report -> 'problems')::text, 2000) WHERE id = a.id;
  END IF;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.verify', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('ok', p_ok, 'tool', p_report -> 'tool', 'tool_version', p_report -> 'tool_version',
                                    'files_checked', p_report -> 'files_checked', 'problems', jsonb_array_length(p_report -> 'problems')))));
END $$;

-- Object Lock の保持期限を延ばした記録（ワーカー。7.5）。確定の後に 1 回と、保存期間の延長の後（満了日が保持期限を越えたとき）に記録し直す。
-- p_objects = アーカイブ（追補を含む）のオブジェクト数、p_audit_objects = 外部保管（DS-01 7.7）の監査証跡のオブジェクト数
CREATE FUNCTION archive_record_object_lock(p_archive_id bigint, p_lock_until date, p_objects integer, p_audit_objects integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a       study_archives;
  v_files integer;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_record_object_lock', ARRAY['system']);
  IF NOT ((a.status = 'finalized' AND a.object_lock_at IS NULL)
          OR (a.status IN ('finalized', 'purging', 'purged') AND a.object_lock_until < a.retain_until)) THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 保持期限の記録は、確定の後に 1 回と、保存期間の延長の後です（%、保持期限 %、満了日 %）',
      a.status, coalesce(a.object_lock_until::text, '-'), a.retain_until USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF p_lock_until IS NULL OR p_lock_until < a.retain_until THEN
    RAISE EXCEPTION 'ARCHIVE_LOCK: 保持期限は保存期間の満了日（%）以後にします', a.retain_until USING ERRCODE = 'check_violation';
  END IF;
  v_files := jsonb_array_length(a.files) + coalesce(jsonb_array_length(a.addendum -> 'files'), 0);
  IF p_objects IS NULL OR p_objects < v_files OR p_audit_objects IS NULL OR p_audit_objects < 0 THEN
    RAISE EXCEPTION 'ARCHIVE_LOCK: オブジェクト数はアーカイブ（追補を含む）のファイル数（%）以上です', v_files USING ERRCODE = 'check_violation';
  END IF;
  UPDATE study_archives SET object_lock_until = p_lock_until, object_lock_at = clock_timestamp() WHERE id = a.id;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.object_lock', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'old_value', CASE WHEN a.object_lock_until IS NOT NULL THEN jsonb_build_object('lock_until', a.object_lock_until) END,
    'new_value', jsonb_build_object('lock_until', p_lock_until, 'retain_until', a.retain_until, 'objects', p_objects,
                                    'audit_objects', p_audit_objects))));
END $$;

-- 保持期限を延ばす（記録する）対象（ワーカー。毎日。スコープ内の試験）: 確定の後で、まだ記録がないか、延長で満了日が保持期限を越えたもの
CREATE FUNCTION archive_object_lock_due()
RETURNS TABLE (archive_id bigint, study_id bigint, number text, object_prefix text, retain_until date, object_lock_until date)
LANGUAGE sql STABLE AS $$
  SELECT a.id, a.study_id, a.number, a.object_prefix, a.retain_until, a.object_lock_until
    FROM study_archives a
   WHERE a.status IN ('finalized', 'purging', 'purged') AND (a.object_lock_until IS NULL OR a.object_lock_until < a.retain_until)
   ORDER BY a.id
$$;

-- ---------------------------------------------------------------------
-- 8. DB からの削除（9 章）。管理タスク（edc_migrator → SET ROLE edc_owner、経路 system）だけ。アプリには与えない
-- ---------------------------------------------------------------------
-- 区画の表（切り離す表）
CREATE FUNCTION edc_archive_partitioned() RETURNS SETOF edc_archive_tables
LANGUAGE sql STABLE AS $$ SELECT * FROM edc_archive_tables WHERE detach_order IS NOT NULL ORDER BY detach_order $$;

-- 切り離した表の名前
CREATE FUNCTION edc_archive_detached_name(p_table text, a study_archives) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT p_table || '_s' || a.study_id || '_a' || a.id $$;

-- 開始: 照合（データの表・監査証跡とアクセスログの区切りまで・非盲検の表）。参照の都合で先に消す表を消して purging にする
CREATE FUNCTION archive_purge_begin(p_archive_id bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a       study_archives;
  t       edc_archive_tables;
  m       jsonb;
  v_parts jsonb;
  v_n     bigint;
  v_cmp   integer := 0;
  v_del   jsonb := '{}';
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_purge_begin', ARRAY['system']);
  IF a.status <> 'finalized' OR a.object_lock_at IS NULL OR a.object_lock_until < a.retain_until THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: DB からの削除は確定と Object Lock の記録（保持期限が満了日以後）の後です（%）', a.status
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM audit_verifications v
                  WHERE v.study_id = a.study_id AND v.ok AND v.through_seq >= a.audit_through_seq AND v.run_at >= a.built_at)
     OR EXISTS (SELECT 1 FROM audit_verifications v WHERE v.study_id = a.study_id AND NOT v.ok AND v.run_at >= a.built_at) THEN
    RAISE EXCEPTION 'ARCHIVE_PRECONDITION: アーカイブの後に、アーカイブの範囲までの監査証跡の連鎖の検証（合格）が要ります'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM sig_verifications v WHERE v.study_id = a.study_id AND v.run_at >= a.built_at)
     OR EXISTS (SELECT 1 FROM sig_verifications v WHERE v.study_id = a.study_id AND v.mismatches > 0 AND v.run_at >= a.built_at) THEN
    RAISE EXCEPTION 'ARCHIVE_PRECONDITION: アーカイブの後に、署名の検証（不一致 0）が要ります（DS-10 4.3）'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF coalesce((SELECT max(x.to_seq) FROM audit_exports x WHERE x.study_id = a.study_id), 0) < a.audit_through_seq THEN
    RAISE EXCEPTION 'ARCHIVE_PRECONDITION: 監査証跡の外部保管（DS-01 7.7）がアーカイブの範囲（%）まで済んでいません', a.audit_through_seq
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF EXISTS (SELECT 1 FROM study_lifecycle_requests r WHERE r.study_id = a.study_id AND r.status = 'pending') THEN
    RAISE EXCEPTION 'ARCHIVE_PRECONDITION: 決定を待つ申請があります' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 付与の取り消し（試験のロックを共有で持つ）が終わるのを待つ。purging の後の取り消しは止まる（4.3）
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.lock.' || a.study_id, 0));
  m := jsonb_build_object('audit_through_seq', a.audit_through_seq, 'access_cutoff', edc_utc(a.access_cutoff));
  -- 照合（盲検の data・log。record は作成のときだけ照合する）。付与は作成の後の取り消しで変わりうるため、
  -- 削除の完了で最終の状態（追補）と照合する
  FOR t IN SELECT * FROM edc_archive_tables WHERE schema_name = 'public' AND class IN ('data', 'log') AND table_name <> 'role_assignments'
            ORDER BY table_name LOOP
    PERFORM edc_archive_compare(t.table_name, edc_archive_table_digest('public', t.table_name, a.study_id, m, 'head'), a.table_digests -> t.table_name);
    v_cmp := v_cmp + 1;
  END LOOP;
  SELECT p.table_digests INTO v_parts FROM unblinded.archive_parts p WHERE p.archive_id = a.id;
  FOR t IN SELECT * FROM edc_archive_tables WHERE schema_name = 'unblinded' AND class = 'data' ORDER BY table_name LOOP
    PERFORM edc_archive_compare('unblinded.' || t.table_name, edc_archive_table_digest('unblinded', t.table_name, a.study_id, NULL, 'all'),
                                v_parts -> t.table_name);
    v_cmp := v_cmp + 1;
  END LOOP;
  -- 区画の表を参照する表（逸脱）を先に消す（参照が残っていると区画を切り離せない）
  PERFORM set_config('edc.purge_study', a.study_id::text, true);
  FOR t IN SELECT * FROM edc_archive_tables WHERE purge_order = 0 LOOP
    EXECUTE format('DELETE FROM %I.%I WHERE study_id = $1', t.schema_name, t.table_name) USING a.study_id;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_del := v_del || jsonb_build_object(t.schema_name || '.' || t.table_name, v_n);
  END LOOP;
  PERFORM set_config('edc.purge_study', '', true);
  UPDATE study_archives SET status = 'purging', purge_started_at = clock_timestamp(), purge_counts = v_del WHERE id = a.id;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.purge_begin', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('compared', v_cmp, 'deleted', v_del))));
  RETURN jsonb_build_object('compared', v_cmp, 'deleted', v_del);
END $$;

-- 切り離しの文（管理タスクが順に 1 文ずつ、トランザクションの外で実行する）。途中で止まった場合も、残りの文だけを返す。
-- 監査証跡・アクセスログは削除の途中も書かれるため、CONCURRENTLY で先に切り離さず、archive_purge_detached が切り離しと新しい区画を
-- 1 つのトランザクションで行う（書ける区画のない時間を作らない。OI-B09）
CREATE FUNCTION archive_purge_steps(p_archive_id bigint) RETURNS TABLE (step integer, sql text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a      study_archives;
  t      edc_archive_tables;
  v_part text;
  v_oid  regclass;
  v_pend boolean;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_purge_steps', ARRAY['system'], false, false);
  IF a.status <> 'purging' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です（purging のときだけ）', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  step := 0;
  FOR t IN SELECT * FROM edc_archive_partitioned() LOOP
    CONTINUE WHEN t.table_name = ANY (a.purge_detached);
    v_part := t.table_name || '_s' || a.study_id;
    v_oid := to_regclass(format('public.%I', v_part));
    SELECT i.inhdetachpending INTO v_pend FROM pg_inherits i WHERE i.inhrelid = v_oid;
    IF v_oid IS NOT NULL AND v_pend IS NOT NULL AND (v_pend OR t.class <> 'log') THEN
      step := step + 1;
      sql := format('ALTER TABLE public.%I DETACH PARTITION public.%I %s', t.table_name, v_part, CASE WHEN v_pend THEN 'FINALIZE' ELSE 'CONCURRENTLY' END);
      RETURN NEXT;
    END IF;
    step := step + 1;
    sql := format('SELECT archive_purge_detached(%s, %L)', a.id, t.table_name);
    RETURN NEXT;
  END LOOP;
END $$;

-- 切り離した区画を archive スキーマに移し、外部キーを外す。監査証跡・アクセスログは、ここで切り離し、新しい空の区画をつなぐ（連鎖は
-- audit_heads から続く）。表全体の強いロックを短く取るため、待ちは 1 秒までにし、取れなければ 55P03 で止まる（管理タスクがやり直す）。
-- 待っている間はほかの試験の書き込みも並ぶので、待ちを長くしない
CREATE FUNCTION archive_purge_detached(p_archive_id bigint, p_table text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a      study_archives;
  t      edc_archive_tables;
  v_part text;
  v_new  text;
  v_oid  regclass;
  c      text;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_purge_detached', ARRAY['system']);
  IF a.status <> 'purging' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です（purging のときだけ）', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT * INTO t FROM edc_archive_partitioned() x WHERE x.table_name = p_table;
  IF NOT FOUND OR p_table = ANY (a.purge_detached) THEN
    RAISE EXCEPTION 'ARCHIVE_TABLE: 表 % は切り離す区画の表でないか、移動済みです', coalesce(p_table, '-') USING ERRCODE = 'check_violation';
  END IF;
  -- 前の表を切り離し終えていること（参照する側が先）
  IF EXISTS (SELECT 1 FROM edc_archive_partitioned() x WHERE x.detach_order < t.detach_order AND NOT x.table_name = ANY (a.purge_detached)) THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 切り離しの順が違います（% より前の表が残っています）', p_table USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  v_part := p_table || '_s' || a.study_id;
  v_new := edc_archive_detached_name(p_table, a);
  v_oid := to_regclass(format('public.%I', v_part));
  IF t.class = 'log' AND EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = v_oid AND NOT i.inhdetachpending) THEN
    PERFORM set_config('lock_timeout', '1s', true);
    EXECUTE format('ALTER TABLE public.%I DETACH PARTITION public.%I', p_table, v_part);
  END IF;
  IF v_oid IS NULL OR EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = v_oid) THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 区画 % がまだ切り離されていません（ALTER TABLE … DETACH PARTITION … CONCURRENTLY）', v_part
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  EXECUTE format('ALTER TABLE public.%I SET SCHEMA archive', v_part);
  EXECUTE format('ALTER TABLE archive.%I RENAME TO %I', v_part, v_new);
  FOR c IN SELECT con.conname FROM pg_constraint con
            WHERE con.conrelid = format('archive.%I', v_new)::regclass AND con.contype = 'f' AND con.conparentid = 0 LOOP
    EXECUTE format('ALTER TABLE archive.%I DROP CONSTRAINT %I', v_new, c);
  END LOOP;
  IF t.class = 'log' THEN
    PERFORM edc_attach_partition(p_table, a.study_id);
  END IF;
  UPDATE study_archives SET purge_detached = purge_detached || p_table WHERE id = a.id;
END $$;

-- 追補の行（管理タスク。監査証跡・アクセスログを切り離した後）。p_kind:
--   audit_events・access_logs = 切り離した表のうちアーカイブの区切りの後、audit_chain = その連鎖、
--   role_assignments = 付与の最終の状態（作成の後の取り消しを含む。決定 21）、users = 削除の時点で試験が参照する利用者の全員（決定 22）
CREATE FUNCTION archive_purge_tail_rows(p_archive_id bigint, p_kind text) RETURNS TABLE (n bigint, line text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a        study_archives;
  m        jsonb;
  v_t      text := CASE WHEN p_kind = 'audit_chain' THEN 'audit_events' ELSE p_kind END;
  v_audit  text;
  v_access text;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_purge_tail_rows', ARRAY['system'], false, false);
  IF a.status <> 'purging' OR NOT coalesce(p_kind IN ('audit_events', 'access_logs', 'audit_chain', 'role_assignments', 'users'), false)
     OR NOT ARRAY['audit_events', 'access_logs'] <@ a.purge_detached THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 追補の行は、監査証跡・アクセスログを切り離した後に読みます（%）', coalesce(p_kind, '-')
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  m := jsonb_build_object('audit_through_seq', a.audit_through_seq, 'access_cutoff', edc_utc(a.access_cutoff));
  v_audit := format('archive.%I', edc_archive_detached_name('audit_events', a));
  v_access := format('archive.%I', edc_archive_detached_name('access_logs', a));
  IF p_kind = 'audit_chain' THEN
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_chain_source(v_audit, edc_archive_cond(v_t, a.study_id, m, 'tail')));
  ELSIF p_kind = 'role_assignments' THEN
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_source('public', 'role_assignments', 'public.role_assignments',
                                                                   edc_archive_cond('role_assignments', a.study_id, m, 'all')));
  ELSIF p_kind = 'users' THEN
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_users_source(a.study_id, v_audit, edc_archive_cond('audit_events', a.study_id, m, 'all'),
                                                                         v_access, edc_archive_cond('access_logs', a.study_id, m, 'all')));
  ELSE
    RETURN QUERY SELECT * FROM edc_archive_lines(edc_archive_source('public', v_t, format('archive.%I', edc_archive_detached_name(v_t, a)),
                                                                   edc_archive_cond(v_t, a.study_id, m, 'tail')));
  END IF;
END $$;

-- 完了: 切り離した表と残りの表を照合し、追補と照合し、連鎖のつながりを確かめてから削除する（1 トランザクション）
-- p_addendum: {files: [...], manifest_sha256, digests: {audit_events, access_logs, audit_chain, role_assignments, users}}
-- p_verification: 追補を置いた後の独立した検証の結果（edc_archive_report_ok の形。合格で、このアーカイブと追補を確かめたもの。決定 24）
CREATE FUNCTION archive_purge_finish(p_archive_id bigint, p_addendum jsonb, p_verification jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a          study_archives;
  t          edc_archive_tables;
  m          jsonb;
  v_rel      text;
  v_db       jsonb;
  v_parts    jsonb;
  v_cut_seq  bigint;
  v_cut_hash bytea;
  v_head     audit_heads;
  v_first    record;
  v_n        bigint;
  v_counts   jsonb;
  v_lib      bigint;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_purge_finish', ARRAY['system']);
  IF a.status <> 'purging' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % です（purging のときだけ）', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF EXISTS (SELECT 1 FROM edc_archive_partitioned() x WHERE NOT x.table_name = ANY (a.purge_detached)) THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 切り離していない区画があります（archive_purge_steps の文を最後まで実行します）'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF jsonb_typeof(p_addendum) IS DISTINCT FROM 'object'
     OR (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(p_addendum) k) IS DISTINCT FROM ARRAY['digests', 'files', 'manifest_sha256']
     OR coalesce(p_addendum ->> 'manifest_sha256', '') !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'ARCHIVE_ADDENDUM: 追補は {files, manifest_sha256, digests} です' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_archive_check_files(p_addendum -> 'files', ARRAY['addendum/manifest.json', 'addendum/audit_events.jsonl',
                                                               'addendum/access_logs.jsonl', 'addendum/audit_chain.tsv',
                                                               'addendum/role_assignments.jsonl', 'addendum/users.jsonl']);
  PERFORM edc_archive_check_digests(p_addendum -> 'digests', ARRAY['audit_events', 'access_logs', 'audit_chain', 'role_assignments', 'users']);
  IF NOT edc_archive_report_ok(p_verification, true, jsonb_array_length(a.files) + jsonb_array_length(p_addendum -> 'files'),
                               a.manifest_sha256, p_addendum ->> 'manifest_sha256') THEN
    RAISE EXCEPTION 'ARCHIVE_VERIFY: 追補を置いた後の独立した検証の合格の結果（問題 0 件・連鎖が正しい・アーカイブと追補の全ファイルを確かめた・このアーカイブと追補の manifest を確かめた）がなければ削除しません'
      USING ERRCODE = 'check_violation';
  END IF;
  m := jsonb_build_object('audit_through_seq', a.audit_through_seq, 'access_cutoff', edc_utc(a.access_cutoff));

  -- 照合: 切り離した区画（data は全行、log は区切りまでをアーカイブ・その後を追補と）
  FOR t IN SELECT * FROM edc_archive_partitioned() LOOP
    v_rel := format('archive.%I', edc_archive_detached_name(t.table_name, a));
    IF t.class = 'data' THEN
      PERFORM edc_archive_compare(t.table_name, edc_archive_table_digest('public', t.table_name, a.study_id, m, 'all', v_rel),
                                  a.table_digests -> t.table_name);
    ELSE
      PERFORM edc_archive_compare(t.table_name, edc_archive_table_digest('public', t.table_name, a.study_id, m, 'head', v_rel),
                                  a.table_digests -> t.table_name);
      PERFORM edc_archive_compare(t.table_name || '（追補）', edc_archive_table_digest('public', t.table_name, a.study_id, m, 'tail', v_rel),
                                  p_addendum -> 'digests' -> t.table_name);
    END IF;
  END LOOP;
  v_rel := format('archive.%I', edc_archive_detached_name('audit_events', a));
  PERFORM edc_archive_compare('audit_chain（追補）',
                              edc_archive_digest(edc_archive_chain_source(v_rel, edc_archive_cond('audit_events', a.study_id, m, 'tail'))),
                              p_addendum -> 'digests' -> 'audit_chain');
  -- 照合: 区画でない data の表（逸脱は開始で消した）と非盲検の表。付与は最終の状態（作成の後の取り消しを含む）を追補と
  FOR t IN SELECT * FROM edc_archive_tables WHERE schema_name = 'public' AND class = 'data' AND purge_order > 0 LOOP
    IF t.table_name = 'role_assignments' THEN
      PERFORM edc_archive_compare('role_assignments（追補）', edc_archive_table_digest('public', t.table_name, a.study_id, m, 'all'),
                                  p_addendum -> 'digests' -> 'role_assignments');
    ELSE
      PERFORM edc_archive_compare(t.table_name, edc_archive_table_digest('public', t.table_name, a.study_id, m, 'all'),
                                  a.table_digests -> t.table_name);
    END IF;
  END LOOP;
  -- 照合: 利用者の一覧（削除の時点で試験が参照する全員）を追補と
  PERFORM edc_archive_compare('users（追補）',
                              edc_archive_digest(edc_archive_users_source(a.study_id, v_rel, edc_archive_cond('audit_events', a.study_id, m, 'all'),
                                                                          format('archive.%I', edc_archive_detached_name('access_logs', a)),
                                                                          edc_archive_cond('access_logs', a.study_id, m, 'all'))),
                              p_addendum -> 'digests' -> 'users');
  SELECT p.table_digests INTO v_parts FROM unblinded.archive_parts p WHERE p.archive_id = a.id;
  FOR t IN SELECT * FROM edc_archive_tables WHERE schema_name = 'unblinded' AND class = 'data' LOOP
    PERFORM edc_archive_compare('unblinded.' || t.table_name, edc_archive_table_digest('unblinded', t.table_name, a.study_id, NULL, 'all'),
                                v_parts -> t.table_name);
  END LOOP;
  -- 連鎖のつながり: 切り離した末尾の次が、DB に残る連鎖の最初（又は連鎖の先頭）
  EXECUTE format('SELECT seq, hash FROM %s ORDER BY seq DESC LIMIT 1', v_rel) INTO v_cut_seq, v_cut_hash;
  SELECT * INTO v_head FROM audit_heads h WHERE h.study_id = a.study_id;
  SELECT e.seq, e.prev_hash INTO v_first FROM audit_events e WHERE e.study_id = a.study_id ORDER BY e.seq LIMIT 1;
  IF v_cut_seq IS NULL
     OR (v_first.seq IS NULL AND (v_head.last_seq <> v_cut_seq OR v_head.last_hash <> v_cut_hash))
     OR (v_first.seq IS NOT NULL AND (v_first.seq <> v_cut_seq + 1 OR v_first.prev_hash <> v_cut_hash)) THEN
    RAISE EXCEPTION 'ARCHIVE_CHAIN: 切り離した監査証跡の末尾（%）と、DB に残る連鎖がつながりません', v_cut_seq
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  -- 削除: 切り離した表を消し（外部キーは外してある）、区画でない表を参照する側から消す
  FOR t IN SELECT * FROM edc_archive_partitioned() LOOP
    EXECUTE format('DROP TABLE archive.%I', edc_archive_detached_name(t.table_name, a));
  END LOOP;
  PERFORM set_config('edc.purge_study', a.study_id::text, true);
  UPDATE library_forms lf
     SET source_version_id = NULL,
         source_archived = format('%s %s（%s）', st.oid, coalesce(v.version_label, v.kind || ' #' || v.seq), a.number)
    FROM study_versions v, studies st
   WHERE v.study_id = a.study_id AND lf.source_version_id = v.id AND st.id = a.study_id;
  GET DIAGNOSTICS v_lib = ROW_COUNT;
  v_counts := coalesce(a.purge_counts, '{}');
  FOR t IN SELECT * FROM edc_archive_tables WHERE purge_order > 0 ORDER BY purge_order LOOP
    EXECUTE format('DELETE FROM %I.%I WHERE study_id = $1', t.schema_name, t.table_name) USING a.study_id;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_counts := v_counts || jsonb_build_object(t.schema_name || '.' || t.table_name, v_n);
  END LOOP;
  PERFORM set_config('edc.purge_study', '', true);
  UPDATE study_archives
     SET status = 'purged', purged_at = clock_timestamp(), purge_counts = v_counts, purge_audit_seq = v_cut_seq,
         purge_audit_hash = v_cut_hash, addendum = p_addendum, addendum_verification = p_verification,
         addendum_verified_at = clock_timestamp()
   WHERE id = a.id;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.purge_finish', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('detached', to_jsonb(a.purge_detached), 'deleted', v_counts, 'library_forms', v_lib,
                                    'audit_cut_seq', v_cut_seq, 'audit_cut_hash', encode(v_cut_hash, 'hex'),
                                    'addendum_manifest_sha256', p_addendum ->> 'manifest_sha256',
                                    'verification', jsonb_build_object('tool', p_verification -> 'tool',
                                                                       'tool_version', p_verification -> 'tool_version',
                                                                       'files_checked', p_verification -> 'files_checked',
                                                                       'tables_checked', p_verification -> 'tables_checked')))));
  RETURN jsonb_build_object('deleted', v_counts, 'audit_cut_seq', v_cut_seq, 'library_forms', v_lib);
END $$;

-- ---------------------------------------------------------------------
-- 9. 閲覧（ダウンロード）・保存期間の通知・廃棄（10 章・11 章）
-- ---------------------------------------------------------------------
-- ダウンロード（画面・全体の archive.manage・全体の読み取りの文脈）。返すのは S3 のキー（アプリが 5 分の署名付き URL にする）
CREATE FUNCTION archive_download(p_archive_id bigint, p_file text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a      study_archives;
  v_unb  boolean := false;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_download', ARRAY['web'], true, false);
  IF NOT edc_has_global_permission('archive.manage') THEN
    RAISE EXCEPTION 'ARCHIVE_PERMISSION: アーカイブのダウンロードには全体の archive.manage の権限が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF a.status NOT IN ('built', 'verified', 'finalized', 'purged', 'disposing') THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: アーカイブ % は % のためダウンロードできません', a.number, a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(a.files || coalesce(a.addendum -> 'files', '[]')) e WHERE e ->> 'name' = p_file) THEN
    IF EXISTS (SELECT 1 FROM unblinded.archive_parts p, jsonb_array_elements(p.files) e WHERE p.archive_id = a.id AND e ->> 'name' = p_file) THEN
      v_unb := true;
    ELSE
      RAISE EXCEPTION 'ARCHIVE_FILES: アーカイブ % にファイル % はありません', a.number, coalesce(p_file, '-') USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  INSERT INTO access_logs (study_id, event, actor_id, channel, tool, filters, returned, request_id)
  VALUES (a.study_id, 'archive_download', edc_current_user_id(), 'web', 'archive_download',
          jsonb_build_object('archive', a.number, 'status', a.status), jsonb_build_object('file', p_file, 'unblinded', v_unb),
          edc_ctx('request_id'));
  IF v_unb THEN
    PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
      'action', 'archive.download_unblinded', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
      'new_value', jsonb_build_object('file', p_file))));
  END IF;
  RETURN a.object_prefix || '/' || p_file;
END $$;

-- 保存期間の満了前の通知の対象（ワーカー。毎日。スコープ内の試験）。満了の 180 日前と 30 日前
CREATE FUNCTION archive_due_notices(p_today date DEFAULT NULL)
RETURNS TABLE (archive_id bigint, study_id bigint, number text, retain_until date, notice text)
LANGUAGE sql STABLE AS $$
  SELECT a.id, a.study_id, a.number, a.retain_until, x.notice
    FROM study_archives a
   CROSS JOIN LATERAL (SELECT CASE WHEN coalesce(p_today, (now() AT TIME ZONE 'Asia/Tokyo')::date) >= a.retain_until - 30
                                        AND a.notified_30_at IS NULL THEN '30'
                                   WHEN coalesce(p_today, (now() AT TIME ZONE 'Asia/Tokyo')::date) >= a.retain_until - 180
                                        AND a.notified_180_at IS NULL AND a.notified_30_at IS NULL THEN '180' END AS notice) x
   WHERE a.status IN ('finalized', 'purging', 'purged') AND x.notice IS NOT NULL
   ORDER BY a.retain_until, a.id
$$;

-- 通知した記録（ワーカー。メールは archive.manage・archive.approve を持つ人へ。本文に臨床データを含めない）
CREATE FUNCTION archive_record_notice(p_archive_id bigint, p_notice text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_record_notice', ARRAY['system']);
  IF p_notice IS NULL OR p_notice NOT IN ('180', '30') THEN
    RAISE EXCEPTION 'ARCHIVE_NOTICE: 通知は 180（日前）か 30（日前）です' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM archive_due_notices() d WHERE d.archive_id = a.id AND d.notice = p_notice) THEN
    RAISE EXCEPTION 'ARCHIVE_NOTICE: アーカイブ % は今 % 日前の通知の対象ではありません', a.number, p_notice USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF p_notice = '180' THEN
    UPDATE study_archives SET notified_180_at = clock_timestamp() WHERE id = a.id;
  ELSE
    UPDATE study_archives SET notified_30_at = clock_timestamp() WHERE id = a.id;
  END IF;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.retention_notice', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('notice_days', p_notice::integer, 'retain_until', a.retain_until))));
END $$;

-- 廃棄の記録（ワーカー。承認の後、Object Lock の保持期限が過ぎたオブジェクトを S3 から消してから）
CREATE FUNCTION archive_record_disposal(p_archive_id bigint, p_objects integer, p_audit_objects integer, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  a study_archives;
BEGIN
  a := edc_archive_for(p_archive_id, 'archive_record_disposal', ARRAY['system']);
  IF a.status <> 'disposing' THEN
    RAISE EXCEPTION 'ARCHIVE_STATE: 廃棄の記録は廃棄の承認の後です（%）', a.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF (now() AT TIME ZONE 'Asia/Tokyo')::date < greatest(a.retain_until, a.object_lock_until) THEN
    RAISE EXCEPTION 'RETENTION_NOT_REACHED: 保持期限（%）の前は廃棄できません', greatest(a.retain_until, a.object_lock_until)
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF p_objects IS NULL OR p_objects < 1 OR p_audit_objects IS NULL OR p_audit_objects < 0
     OR (p_note IS NOT NULL AND char_length(btrim(p_note)) > 1000) THEN
    RAISE EXCEPTION 'ARCHIVE_DISPOSAL: 消したオブジェクトの数（1 以上）と外部保管の監査証跡のオブジェクトの数が要ります' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE study_archives
     SET status = 'disposed', disposed_at = clock_timestamp(),
         disposal = jsonb_build_object('objects', p_objects, 'audit_objects', p_audit_objects, 'note', nullif(btrim(coalesce(p_note, '')), ''))
   WHERE id = a.id;
  UPDATE studies SET status = 'disposed', disposed_at = clock_timestamp(), updated_at = now() WHERE id = a.study_id;
  PERFORM audit_append(a.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'archive.dispose', 'target_type', 'study_archive', 'target_id', a.id, 'target_ref', a.number,
    'new_value', jsonb_build_object('objects', p_objects, 'audit_objects', p_audit_objects, 'retain_until', a.retain_until))));
END $$;

-- ---------------------------------------------------------------------
-- 10. RLS（試験ごと）
-- ---------------------------------------------------------------------
ALTER TABLE study_lifecycle_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE study_lifecycle_requests FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON study_lifecycle_requests
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));
ALTER TABLE study_lifecycle_approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE study_lifecycle_approvals FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON study_lifecycle_approvals
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));
ALTER TABLE study_archives ENABLE ROW LEVEL SECURITY;
ALTER TABLE study_archives FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON study_archives
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));
-- 全体のアーカイブの管理・承認（archive.manage・archive.approve）を持つ人は、試験スコープの外でもアーカイブの記録を読める（2026-12-18、
-- Rails の段階 16 の 16-5。全体のアーカイブの画面の一覧と、その人の試験スコープ（DS-01 5.4。アーカイブのある試験を含める）を求めるため。
-- DB から削除した後は試験のロールと付与が残らない（9.6））。読むだけ（書くのは関数だけ）
CREATE POLICY archive_global_read ON study_archives FOR SELECT
  USING (edc_has_global_permission('archive.manage') OR edc_has_global_permission('archive.approve'));
ALTER TABLE unblinded.archive_parts ENABLE ROW LEVEL SECURITY;
ALTER TABLE unblinded.archive_parts FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON unblinded.archive_parts
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

-- ---------------------------------------------------------------------
-- 11. 権限。書くのは関数だけ。DB からの削除（archive_purge_*）はどのアプリのロールにも与えない（管理タスクが所有者で行う）
-- ---------------------------------------------------------------------
GRANT SELECT ON study_lifecycle_requests, study_lifecycle_approvals, study_archives, edc_archive_tables TO edc_app;
GRANT SELECT ON unblinded.archive_parts TO edc_unblinded;
GRANT EXECUTE ON FUNCTION study_close_preconditions(bigint), archive_registry_problems(),
                          study_lifecycle_request(bigint, text, text, text, date), study_lifecycle_approve(bigint, bigint, bigint, text),
                          study_lifecycle_reject(bigint, bigint, text), study_lifecycle_withdraw(bigint, bigint),
                          archive_retry(bigint, text), archive_start(bigint), archive_table_rows(bigint, text, jsonb),
                          edc_archive_data(bigint, text), archive_data_subject_rows(bigint), archive_data_item_rows(bigint, text),
                          archive_data_key_open_rows(bigint), archive_casebook_audit_rows(bigint), archive_casebook_query_rows(bigint),
                          archive_casebook_signature_rows(bigint),
                          archive_finish(bigint, jsonb, jsonb, text, jsonb), archive_fail(bigint, text),
                          archive_record_verification(bigint, boolean, jsonb), archive_record_object_lock(bigint, date, integer, integer),
                          archive_object_lock_due(),
                          archive_download(bigint, text), archive_due_notices(date), archive_record_notice(bigint, text),
                          archive_record_disposal(bigint, integer, integer, text) TO edc_app;
GRANT EXECUTE ON FUNCTION unblinded.archive_unblinded_rows(bigint, text),
                          unblinded.archive_unblinded_finish(bigint, jsonb, text, jsonb) TO edc_unblinded;

COMMIT;
RESET ROLE;
