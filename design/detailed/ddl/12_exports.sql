-- =====================================================================
-- 12_exports.sql  出力（エクスポート・監査証跡の検索・KRI）（DS-12）
--
-- 実行: 11_release.sql の後に、edc_migrator で接続し SET ROLE edc_owner の下で。
-- 対象: PostgreSQL 17
-- 出力の依頼（export_jobs）は関数（SECURITY DEFINER）だけが書く。アプリには読み取りと関数の実行を与える。
-- ファイルを作るのはアプリのワーカー（Exports::Build）。1 件の依頼を 1 つのトランザクション（REPEATABLE READ）で処理し、
--   export_start → 行の関数（export_*_rows）→ export_finish の順に呼ぶ。export_start の文の開始時刻がデータ抽出時点（URS-EXP-005）。
--   running の状態はそのトランザクションの外には出ない（コミット時に running が残っていればコミットを拒否する）。
--   完了の監査証跡は、コミットの後に READ COMMITTED の別のトランザクションで export_record_complete が書く
--   （REPEATABLE READ の中で監査証跡の連鎖の先頭を更新すると、抽出時点の後の書き込みと衝突して直列化の失敗になるため）。
--   行の関数は running の依頼でだけ行を返すため、ファイルの中身はすべて同じ抽出時点のものになる。
-- 盲検（URS-EXP-006）: edc_app の関数は割付群を読めない（unblinded スキーマの権限がない）。
--   割付群の出力は unblinded スキーマの関数だけ（edc_unblinded の接続。rand.unblinded_view と export.blinded の両方が要る）。
--   キーオープン（DS-09 決定 21・8.1）の承認の後は、データの出力の開始がそのキーオープンを key_open_id に結び、
--   その依頼でだけ export_key_open_rows（所有者の権限）が全症例の群・割付番号・因子の水準を返す。
-- identifiable 項目（決定 4）: 既定では値を空にして masked の印を付ける。export.identifiable の権限で値を含められる。
-- エラーの SQLSTATE: 23514 = 規則違反（入力の形・内容）、42501 = 権限・経路、55000 = 状態が合わない
--   メッセージの先頭が DS-12 15 章のコード（EXPORT_KIND など）。画面はこれで文言を選ぶ。
-- =====================================================================
\set ON_ERROR_STOP on
SET ROLE edc_owner;
SET client_min_messages = warning;
BEGIN;

-- ---------------------------------------------------------------------
-- 1. 出力の構造（6 章）。spec だけから決まる（IMMUTABLE）。CSV と SAS の読込プログラムは同じ名前を使う（ODM-XML は 2026-12-14 にやめた）
-- ---------------------------------------------------------------------
-- 表示名（LocalizedText: 文字列は日本語だけ、又は {ja, en}）
CREATE FUNCTION edc_export_text(p jsonb, p_lang text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE jsonb_typeof(p) WHEN 'string' THEN CASE WHEN p_lang = 'ja' THEN p #>> '{}' END
                              WHEN 'object' THEN p ->> p_lang END
$$;

-- 文字のバイト数（SAS の長さ）。cp932 は ASCII を 1、それ以外を 2 と数える
CREATE FUNCTION edc_export_bytes(p_text text, p_encoding text) RETURNS integer
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN p_encoding = 'cp932' THEN char_length(p_text) + char_length(regexp_replace(p_text, '[[:ascii:]]', '', 'g'))
              ELSE octet_length(p_text) END
$$;

-- 固定の列とデータセットの予約名（6.2）。spec_lint も同じ一覧で項目 OID・データセット名を検査する。
-- CUTONGO・CUTITEMS はカットオフを付けた出力でワーカーが足す列（2026-12-14、決定 24）。FORMSTAT は入力中も含めた出力で足す
-- 入力の状態の列（2026-12-15、決定 28）
CREATE FUNCTION edc_export_reserved_names() RETURNS text[]
LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['STUDYID', 'SITEID', 'SUBJID', 'EXCLFL', 'VISIT', 'VISITNUM', 'VISITREP', 'IGSEQ', 'NOTDONE', 'CUTONGO', 'CUTITEMS', 'FORMSTAT',
               'SUBJECTS']
$$;

-- コードリストの SAS フォーマット名（6.4）: CL. を CL に。数字で終われば F を足す。文字のコードリストは呼ぶ側で $ を付ける
CREATE FUNCTION edc_export_format_name(p_codelist text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT 'CL' || x || CASE WHEN x ~ '[0-9]$' THEN 'F' ELSE '' END FROM (SELECT substr(p_codelist, 4) AS x) s
$$;

-- 項目の一覧（フォーム・グループ・項目の順）
CREATE FUNCTION edc_export_items(p_spec jsonb)
RETURNS TABLE (form_oid text, group_oid text, item_oid text, go integer, io integer, data_type text, length integer,
               codelist text, identifiable boolean, label_ja text, label_en text, unit_ja text, unit_en text)
LANGUAGE sql IMMUTABLE AS $$
  SELECT f.value ->> 'oid', g.value ->> 'oid', i.value ->> 'oid', g.ordinality::integer, i.ordinality::integer,
         i.value ->> 'data_type', (i.value ->> 'length')::integer, i.value ->> 'codelist',
         coalesce((i.value ->> 'identifiable')::boolean, false),
         edc_export_text(i.value -> 'label', 'ja'), edc_export_text(i.value -> 'label', 'en'),
         edc_export_text(i.value -> 'unit', 'ja'), edc_export_text(i.value -> 'unit', 'en')
    FROM jsonb_array_elements(coalesce(p_spec -> 'forms', '[]')) WITH ORDINALITY f
   CROSS JOIN LATERAL jsonb_array_elements(coalesce(f.value -> 'item_groups', '[]')) WITH ORDINALITY g
   CROSS JOIN LATERAL jsonb_array_elements(coalesce(g.value -> 'items', '[]')) WITH ORDINALITY i
$$;

-- データセット（横持ち 1 ファイル = 1 データセット。6.1）
--   フォームの繰り返さないグループはまとめて 1 つ（名前 = フォーム OID、1 行 = 症例 × Visit × 回）
--   繰り返すグループは 1 グループ 1 つ（名前 = フォーム OID の先頭 6 文字 + R + フォーム内の繰り返しグループの順番）。
--   ただし繰り返すグループが 1 つだけで、繰り返さないグループがないフォームはフォーム OID
CREATE FUNCTION export_datasets(p_spec jsonb)
RETURNS TABLE (dataset text, seq integer, form_oid text, group_oids text[], repeating boolean, label_ja text, label_en text)
LANGUAGE sql IMMUTABLE AS $$
  WITH g AS (
    SELECT f.value ->> 'oid' AS form_oid, f.ordinality AS fo, f.value -> 'name' AS fname,
           x.value ->> 'oid' AS group_oid, x.ordinality AS go, coalesce((x.value ->> 'repeating')::boolean, false) AS rep,
           x.value -> 'label' AS glabel
      FROM jsonb_array_elements(coalesce(p_spec -> 'forms', '[]')) WITH ORDINALITY f
     CROSS JOIN LATERAL jsonb_array_elements(coalesce(f.value -> 'item_groups', '[]')) WITH ORDINALITY x
  ), r AS (
    SELECT g.*, row_number() OVER (PARTITION BY g.form_oid, g.rep ORDER BY g.go) AS rn,
           count(*) FILTER (WHERE NOT g.rep) OVER (PARTITION BY g.form_oid) AS n_flat,
           count(*) FILTER (WHERE g.rep) OVER (PARTITION BY g.form_oid) AS n_rep
      FROM g
  ), d AS (
    SELECT r.form_oid, r.fo, min(r.go) AS go, array_agg(r.group_oid ORDER BY r.go) AS groups, false AS rep,
           r.form_oid AS dataset, (array_agg(r.fname))[1] AS label
      FROM r WHERE NOT r.rep GROUP BY r.form_oid, r.fo
    UNION ALL
    SELECT r.form_oid, r.fo, r.go, ARRAY[r.group_oid], true,
           CASE WHEN r.n_flat = 0 AND r.n_rep = 1 THEN r.form_oid ELSE left(r.form_oid, 6) || 'R' || r.rn END,
           coalesce(r.glabel, r.fname)
      FROM r WHERE r.rep
  )
  SELECT d.dataset, (row_number() OVER (ORDER BY d.fo, d.go))::integer, d.form_oid, d.groups, d.rep,
         edc_export_text(d.label, 'ja'), edc_export_text(d.label, 'en')
    FROM d
$$;

-- データセットの列（6.2〜6.4）。p_encoding は SAS の文字コード（utf8 / cp932）。文字の長さは SAS の上限 32767 バイトで切る
--   （2026-12-14 に SAS XPORT をやめ（DS-12 決定 3）、XPORT に入れるかの列 xpt を外した）
CREATE FUNCTION export_columns(p_spec jsonb, p_encoding text DEFAULT 'utf8')
RETURNS TABLE (dataset text, seq integer, name text, item_oid text, group_oid text, data_type text, label_ja text, label_en text,
               sas_type text, sas_length integer, codelist text, sas_format text, identifiable boolean)
LANGUAGE sql IMMUTABLE AS $$
  WITH ds AS (SELECT * FROM export_datasets(p_spec)),
  cl AS (
    SELECT c.value ->> 'oid' AS oid, coalesce(c.value ->> 'data_type', 'text') AS cl_type,
           max(edc_export_bytes(x.value ->> 'code', p_encoding)) AS maxb,
           sum(edc_export_bytes(x.value ->> 'code', p_encoding)) + count(*) - 1 AS allb
      FROM jsonb_array_elements(coalesce(p_spec -> 'codelists', '[]')) c
     CROSS JOIN LATERAL jsonb_array_elements(coalesce(c.value -> 'items', '[]')) x
     GROUP BY 1, 2
  ), it AS (
    SELECT ds.dataset, i.*, cl.cl_type, cl.maxb, cl.allb,
           i.data_type IN ('integer', 'float') OR (i.data_type = 'single_choice' AND cl.cl_type = 'integer') AS is_num
      FROM ds JOIN edc_export_items(p_spec) i ON i.form_oid = ds.form_oid AND i.group_oid = ANY (ds.group_oids)
      LEFT JOIN cl ON cl.oid = i.codelist
  ), items AS (
    SELECT it.dataset, 1000 + (row_number() OVER (PARTITION BY it.dataset ORDER BY it.go, it.io))::integer AS seq,
           it.item_oid AS name, it.item_oid, it.group_oid, it.data_type,
           it.label_ja || coalesce(' (' || it.unit_ja || ')', ''), it.label_en || coalesce(' (' || it.unit_en || ')', ''),
           CASE WHEN it.is_num THEN 'num' ELSE 'char' END AS sas_type,
           CASE WHEN it.is_num THEN 8
                WHEN it.data_type = 'text' THEN least(it.length * CASE WHEN p_encoding = 'cp932' THEN 2 ELSE 3 END, 32767)
                WHEN it.data_type IN ('date', 'partial_date') THEN 10
                WHEN it.data_type = 'datetime' THEN 16
                WHEN it.data_type = 'time' THEN 5
                WHEN it.data_type = 'single_choice' THEN greatest(coalesce(it.maxb, 1), 1)
                WHEN it.data_type = 'multi_choice' THEN least(greatest(coalesce(it.allb, 1), 1), 32767)
                ELSE 200 END::integer AS sas_length,
           it.codelist,
           CASE WHEN it.codelist IS NOT NULL AND it.data_type = 'single_choice'
                THEN CASE WHEN it.is_num THEN '' ELSE '$' END || edc_export_format_name(it.codelist) END AS sas_format,
           it.identifiable
      FROM it
  ), fixed AS (
    SELECT ds.dataset, f.seq, f.name, NULL::text, NULL::text, NULL::text, f.ja, f.en, f.t, f.len, NULL::text, NULL::text, false
      FROM ds CROSS JOIN LATERAL (VALUES
        (1, 'STUDYID', '試験 ID', 'Study Identifier', 'char', greatest(octet_length(p_spec #>> '{study,oid}'), 1)),
        (2, 'SITEID', '施設番号', 'Site Identifier', 'char', 20),
        (3, 'SUBJID', '症例番号', 'Subject Identifier', 'char', 20),
        (4, 'EXCLFL', '同意撤回による除外', 'Excluded by Consent Withdrawal', 'char', 1),
        (5, 'VISIT', 'Visit', 'Visit', 'char', 20),
        (6, 'VISITNUM', 'Visit 番号', 'Visit Number', 'num', 8),
        (7, 'VISITREP', 'Visit の回', 'Visit Repeat Number', 'num', 8),
        (8, 'IGSEQ', '行番号', 'Row Number', 'num', 8)) f(seq, name, ja, en, t, len)
     WHERE f.name <> 'IGSEQ' OR ds.repeating
  ), nd AS (
    SELECT items.dataset, 9999, 'NOTDONE', NULL::text, NULL::text, NULL::text, '未実施の項目', 'Items Not Done', 'char',
           greatest((sum(octet_length(items.name)) + count(*) - 1)::integer, 1), NULL::text, NULL::text, false
      FROM items GROUP BY items.dataset
  ), u AS (
    SELECT * FROM fixed UNION ALL SELECT * FROM items UNION ALL SELECT * FROM nd
  )
  SELECT v.dataset, (row_number() OVER (PARTITION BY v.dataset ORDER BY v.seq))::integer, v.name, v.item_oid, v.group_oid, v.data_type,
         v.ja, v.en, v.t, v.len, v.codelist, v.sas_format, v.identifiable
    FROM u AS v(dataset, seq, name, item_oid, group_oid, data_type, ja, en, t, len, codelist, sas_format, identifiable)
$$;

-- ---------------------------------------------------------------------
-- 2. 出力の依頼（7 章）
-- ---------------------------------------------------------------------
CREATE TABLE export_jobs (
  id                   bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id             bigint NOT NULL,                   -- 0 = 全体（全体の監査証跡・アクセスログ）
  number               text NOT NULL,                     -- exp_ + ULID（アプリが付ける）
  kind                 text NOT NULL,
  formats              text[] NOT NULL,
  options              jsonb NOT NULL DEFAULT '{}',
  include_identifiable boolean NOT NULL DEFAULT false,
  unblinded            boolean NOT NULL DEFAULT false,
  site_ids             bigint[],                          -- 行を出す施設（study_sites.id）。null = 全施設
  status               text NOT NULL DEFAULT 'queued',
  requested_by         bigint NOT NULL REFERENCES users (id),
  requested_at         timestamptz NOT NULL DEFAULT clock_timestamp(),
  channel              text NOT NULL,
  request_id           text NOT NULL,
  -- ワーカーが書く（開始と完了は同じトランザクション）
  study_version_id     bigint,                            -- 出力に使った版（開始のときの入力に使う版）
  started_at           timestamptz,
  snapshot_at          timestamptz,                       -- データ抽出時点
  object_prefix        text,                              -- exports/<試験>/<番号>
  key_open_id          bigint,                            -- データの出力で、開始のときに承認済みのキーオープン（DS-09 8.1。群を足す）
  finished_at          timestamptz,
  expires_at           timestamptz,                       -- ダウンロードの期限（完了から 7 日）
  files                jsonb,                             -- [{name, rows, bytes, sha256}]
  manifest_sha256      text,
  warnings             jsonb,
  error                text,
  audited_at           timestamptz,                       -- 完了の監査証跡を書いた時刻（コミットの後。7.3）
  CONSTRAINT ej_number_unique UNIQUE (number),
  CONSTRAINT ej_study_nonneg CHECK (study_id >= 0),
  CONSTRAINT ej_number CHECK (number ~ '^exp_[0-9A-Z]{26}$'),
  CONSTRAINT ej_kind CHECK (kind IN ('data', 'audit_trail', 'access_log', 'queries', 'deviations', 'signatures', 'kri',
                                     'release_history', 'crf_blank', 'acrf', 'rand_assignments', 'dummy')),
  CONSTRAINT ej_formats CHECK (cardinality(formats) >= 1 AND formats <@ ARRAY['csv', 'sas', 'pdf']),
  CONSTRAINT ej_options CHECK (jsonb_typeof(options) = 'object' AND octet_length(options::text) <= 8192),
  CONSTRAINT ej_unblinded CHECK (unblinded = (kind = 'rand_assignments')),
  CONSTRAINT ej_identifiable CHECK (NOT include_identifiable OR kind IN ('data', 'audit_trail')),
  CONSTRAINT ej_global CHECK (study_id > 0 OR kind IN ('audit_trail', 'access_log')),
  CONSTRAINT ej_status CHECK (status IN ('queued', 'running', 'done', 'failed')),
  CONSTRAINT ej_channel CHECK (channel = 'web'),
  CONSTRAINT ej_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$'),
  CONSTRAINT ej_started CHECK ((status = 'queued') = (started_at IS NULL) OR status = 'failed'),
  CONSTRAINT ej_done CHECK ((status = 'done') = (finished_at IS NOT NULL AND files IS NOT NULL AND manifest_sha256 IS NOT NULL
                                                AND expires_at IS NOT NULL AND snapshot_at IS NOT NULL)
                            AND coalesce(manifest_sha256 ~ '^[0-9a-f]{64}$', true)),
  CONSTRAINT ej_failed CHECK ((status = 'failed') = (error IS NOT NULL) AND coalesce(char_length(error) <= 2000, true)),
  CONSTRAINT ej_audited CHECK (audited_at IS NULL OR status = 'done'),
  CONSTRAINT ej_key_open CHECK (key_open_id IS NULL OR kind = 'data'),
  CONSTRAINT ej_key_open_fk FOREIGN KEY (study_id, key_open_id) REFERENCES key_opens (study_id, id)
);
CREATE INDEX export_jobs_study ON export_jobs (study_id, requested_at);
CREATE INDEX export_jobs_queued ON export_jobs (requested_at) WHERE status = 'queued';
COMMENT ON TABLE export_jobs IS '出力の依頼（DS-12 7 章）。依頼は export_request、開始・完了・失敗はワーカーの関数だけが書く';

-- 出力の zip のパスワード（7.7。決定 36、2026-12-22）。zip は AES-256 で暗号化し、パスワードは出力ごとに EDC が作る（ダミーデータは
-- 作った値なので付けない）。持つのはアプリが暗号化した値（Active Record Encryption）だけで、期限（expires_at）を過ぎたら消す。
-- export_jobs に置かないのは、アーカイブ（export_jobs は data）に入れないためと、アプリの接続から読めなくするため（関数だけが読み書きする。
-- RLS なし・表の権限なし。protocol_download_tokens と同じ）
CREATE TABLE export_passwords (
  job_id     bigint PRIMARY KEY REFERENCES export_jobs (id),
  study_id   bigint NOT NULL,                             -- 0 = 全体
  ciphertext text NOT NULL,
  expires_at timestamptz NOT NULL,                        -- export_jobs.expires_at と同じ
  CONSTRAINT ep_ciphertext CHECK (ciphertext ~ '^\{"p":"' AND octet_length(ciphertext) <= 2000)  -- 暗号化していない値を入れさせない
);
CREATE INDEX export_passwords_expires ON export_passwords (expires_at);
COMMENT ON TABLE export_passwords IS '出力の zip のパスワード（アプリが暗号化した値。DS-12 7.7）。期限を過ぎたら消す。書くのは export_finish、読むのは export_password・unblinded.export_password_assignments だけ';

-- パスワードの表示（アクセスログの出来事を足す）
ALTER TABLE access_logs DROP CONSTRAINT al_event;
ALTER TABLE access_logs ADD CONSTRAINT al_event CHECK (event IN (
  'login_success', 'login_failure', 'logout', 'session_timeout', 'mfa_failure', 'account_locked', 'reauth_failure', 'permission_change',
  'data_read', 'export_download', 'unblinded_view', 'emergency_unblind', 'audit_view', 'session_superseded', 'recovery_code_used',
  'password_reset_requested', 'oauth_authorized', 'oauth_denied', 'token_reuse_detected', 'token_revoked', 'mcp_read_warning',
  'protocol_download', 'export_password'));

-- 状態の移り方（queued → running → done、queued → failed）と、書ける列。done の後は完了の記録の時刻を 1 回だけ
CREATE FUNCTION export_jobs_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c_run  CONSTANT text[] := ARRAY['status', 'study_version_id', 'started_at', 'snapshot_at', 'object_prefix', 'key_open_id'];
  c_done CONSTANT text[] := ARRAY['status', 'finished_at', 'expires_at', 'files', 'manifest_sha256', 'warnings', 'error'];
BEGIN
  IF (OLD.status, NEW.status) = ('queued', 'running') THEN
    IF (to_jsonb(NEW) - c_run) IS DISTINCT FROM (to_jsonb(OLD) - c_run) THEN
      RAISE EXCEPTION 'export_jobs: 開始で変えられるのは開始の列だけです' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF (OLD.status, NEW.status) IN (('running', 'done'), ('queued', 'failed')) THEN
    IF (to_jsonb(NEW) - c_done) IS DISTINCT FROM (to_jsonb(OLD) - c_done) THEN
      RAISE EXCEPTION 'export_jobs: 完了・失敗で変えられるのは結果の列だけです' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF (OLD.status, NEW.status) = ('done', 'done') THEN
    IF OLD.audited_at IS NOT NULL OR NEW.audited_at IS NULL OR (to_jsonb(NEW) - 'audited_at') IS DISTINCT FROM (to_jsonb(OLD) - 'audited_at') THEN
      RAISE EXCEPTION 'export_jobs: 完了の後に変えられるのは完了の記録の時刻（1 回）だけです' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSE
    RAISE EXCEPTION 'export_jobs: % から % には変えられません', OLD.status, NEW.status USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER export_jobs_before_update BEFORE UPDATE ON export_jobs
  FOR EACH ROW EXECUTE FUNCTION export_jobs_before_update();
CREATE TRIGGER export_jobs_no_delete BEFORE DELETE ON export_jobs
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER export_jobs_no_truncate BEFORE TRUNCATE ON export_jobs
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- running のままコミットさせない（開始と完了を同じトランザクションにし、抽出時点と中身を一致させる。7.3）
CREATE FUNCTION export_jobs_not_running() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM export_jobs WHERE id = NEW.id AND status = 'running') THEN
    RAISE EXCEPTION 'EXPORT_NOT_FINISHED: 出力 % を開始したトランザクションで完了していません（export_finish を呼ぶか取り消します）', NEW.number
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN NULL;
END $$;
CREATE CONSTRAINT TRIGGER export_jobs_not_running AFTER UPDATE ON export_jobs
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION export_jobs_not_running();

-- ---------------------------------------------------------------------
-- 3. 依頼・権限の部品（7.1、9 章）
-- ---------------------------------------------------------------------
-- 文脈: 利用者・要求 ID・試験スコープ（全体 0 は全体の読み取りの文脈）・経路
CREATE FUNCTION edc_export_context(p_study_id bigint, p_fn text, p_channels text[]) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL THEN
    RAISE EXCEPTION '%: 利用者と要求 ID の文脈が要ります', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_study_id = 0 THEN
    IF NOT edc_global_read() THEN
      RAISE EXCEPTION '%: 全体（試験 0）は全体の読み取りの文脈でだけ扱えます', p_fn USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION '%: 試験 % は現在の試験スコープにありません', p_fn, p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT coalesce(edc_ctx('channel'), '-') = ANY (p_channels) THEN
    RAISE EXCEPTION 'EXPORT_CHANNEL: %: 経路 % では行えません（%）', p_fn, coalesce(edc_ctx('channel'), '-'), array_to_string(p_channels, '・')
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') = 'web' AND edc_ctx('origin') IS DISTINCT FROM 'human' THEN
    RAISE EXCEPTION '%: 画面の操作は人が行います', p_fn USING ERRCODE = 'insufficient_privilege';
  END IF;
END $$;

-- 種類ごとに要る権限（9 章）
CREATE FUNCTION edc_export_permission(p_kind text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_kind WHEN 'data' THEN 'export.blinded' WHEN 'dummy' THEN 'export.blinded' WHEN 'audit_trail' THEN 'audit.read' WHEN 'access_log' THEN 'audit.read'
                     WHEN 'queries' THEN 'query.read' WHEN 'deviations' THEN 'query.read' WHEN 'signatures' THEN 'data.view'
                     WHEN 'kri' THEN 'kri.read' WHEN 'rand_assignments' THEN 'rand.unblinded_view' ELSE 'study.read' END
$$;

-- 権限を確かめ、行を出せる施設を返す（null = 全施設）。権限がなければ例外
--   クエリ・逸脱・署名の一覧は施設を限った付与でも出せる（その施設の行だけ）。
--   版の履歴・CRF 見本・aCRF は施設のデータを含まないため、施設を限った study.read の付与でも全体を出せる（DS-01 5.1）。
--   ほかは試験全体の付与が要る
CREATE FUNCTION edc_export_permitted_sites(p_study_id bigint, p_kind text) RETURNS bigint[]
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_perm  text := edc_export_permission(p_kind);
  v_sites bigint[];
BEGIN
  IF p_study_id = 0 THEN
    IF edc_has_global_permission('audit.read_global') THEN
      RETURN NULL;
    END IF;
    RAISE EXCEPTION 'EXPORT_PERMISSION: 全体の監査証跡・アクセスログの出力には audit.read_global の権限が要ります'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_kind = 'rand_assignments' THEN
    IF edc_has_study_permission(p_study_id, 'rand.unblinded_view') AND edc_has_study_permission(p_study_id, 'export.blinded') THEN
      RETURN NULL;
    END IF;
    RAISE EXCEPTION 'EXPORT_PERMISSION: 割付群の出力には rand.unblinded_view と export.blinded の権限が要ります'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_has_study_permission(p_study_id, v_perm) THEN
    RETURN NULL;
  END IF;
  IF p_kind IN ('release_history', 'crf_blank', 'acrf')
     AND EXISTS (SELECT 1 FROM access_effective_permissions e
                  WHERE e.user_id = edc_current_user_id() AND e.study_id = p_study_id AND e.permission = v_perm) THEN
    RETURN NULL;
  END IF;
  IF p_kind IN ('queries', 'deviations', 'signatures') THEN
    SELECT coalesce(array_agg(ss.id ORDER BY ss.id), '{}') INTO v_sites
      FROM study_sites ss WHERE ss.study_id = p_study_id AND edc_has_site_permission(p_study_id, ss.id, v_perm);
    IF cardinality(v_sites) > 0 THEN
      RETURN v_sites;
    END IF;
  END IF;
  RAISE EXCEPTION 'EXPORT_PERMISSION: % の出力には % の権限が要ります', p_kind, v_perm USING ERRCODE = 'insufficient_privilege';
END $$;

-- 形式（7.1）。sas は CSV を読むプログラムを含むため csv を足す
CREATE FUNCTION edc_export_formats(p_kind text, p_formats text[]) RETURNS text[]
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  v_allowed text[] := CASE p_kind WHEN 'data' THEN ARRAY['csv', 'sas'] WHEN 'dummy' THEN ARRAY['csv', 'sas'] WHEN 'crf_blank' THEN ARRAY['pdf']
                                  WHEN 'acrf' THEN ARRAY['pdf'] WHEN 'kri' THEN ARRAY['csv']
                                  WHEN 'rand_assignments' THEN ARRAY['csv', 'sas'] ELSE ARRAY['csv', 'pdf'] END;
BEGIN
  IF p_formats IS NULL OR cardinality(p_formats) = 0
     OR EXISTS (SELECT 1 FROM unnest(p_formats) f WHERE f IS NULL OR NOT f = ANY (v_allowed))
     OR cardinality(p_formats) <> (SELECT count(DISTINCT f) FROM unnest(p_formats) f) THEN
    RAISE EXCEPTION 'EXPORT_FORMAT: % の形式は %（重複なし、1 つ以上）', p_kind, array_to_string(v_allowed, '・')
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN ARRAY(SELECT DISTINCT f FROM unnest(p_formats || CASE WHEN 'sas' = ANY (p_formats) THEN ARRAY['csv'] ELSE '{}'::text[] END) f
                ORDER BY f);
END $$;

-- 条件（7.1 の表）。知らないキーはエラー。encoding は CSV・SAS の文字コード（2026-12-14 のユーザーの決定で CSV にも。決定 21）。
-- データの出力に記録（監査証跡・クエリ・逸脱・署名）は入れない（同日のユーザーの決定。記録は単独の出力。決定 20）。
-- dummy（ダミーデータ。同日のユーザーの決定。決定 23）は入力に使う版の spec から値を作る出力で、DB の臨床データを読まない。
-- 症例数 1〜1000・施設数 1〜20・シード値・欠測の割合 0〜50（パーセント）。
-- cutoff（データのカットオフ日。同日のユーザーの決定。決定 24）は臨床の日付で切る日（YYYY-MM-DD）。どの日付で切るかは spec に持たせ、ワーカーが行を選ぶ
CREATE FUNCTION edc_export_options_check(p_kind text, p_options jsonb) RETURNS void
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_allowed text[] := CASE p_kind
    WHEN 'data'             THEN ARRAY['label_lang', 'sites', 'encoding', 'cutoff', 'include_in_progress']
    WHEN 'audit_trail'      THEN ARRAY['label_lang', 'encoding', 'subject', 'form', 'item', 'user', 'from', 'to']
    WHEN 'access_log'       THEN ARRAY['label_lang', 'encoding', 'subject', 'user', 'event', 'from', 'to']
    WHEN 'queries'          THEN ARRAY['label_lang', 'encoding', 'sites']
    WHEN 'deviations'       THEN ARRAY['label_lang', 'encoding', 'sites']
    WHEN 'signatures'       THEN ARRAY['label_lang', 'encoding', 'sites']
    WHEN 'kri'              THEN ARRAY['label_lang', 'encoding', 'sites']
    WHEN 'release_history'  THEN ARRAY['label_lang', 'encoding']
    WHEN 'crf_blank'        THEN ARRAY['label_lang', 'forms']
    WHEN 'acrf'             THEN ARRAY['label_lang']
    WHEN 'rand_assignments' THEN ARRAY['encoding']
    WHEN 'dummy'            THEN ARRAY['label_lang', 'encoding', 'subjects', 'site_count', 'seed', 'missing_rate'] END;
  k text;
BEGIN
  IF jsonb_typeof(p_options) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: 条件はオブジェクトで渡します' USING ERRCODE = 'check_violation';
  END IF;
  FOR k IN SELECT jsonb_object_keys(p_options) LOOP
    IF NOT k = ANY (coalesce(v_allowed, '{}')) THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: % の出力には条件 % を指定できません', p_kind, k USING ERRCODE = 'check_violation';
    END IF;
    IF k IN ('label_lang', 'encoding', 'subject', 'form', 'item', 'user', 'event', 'from', 'to', 'cutoff')
       AND (jsonb_typeof(p_options -> k) <> 'string' OR char_length(p_options ->> k) NOT BETWEEN 1 AND 100) THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: 条件 % は 1〜100 文字の文字列です', k USING ERRCODE = 'check_violation';
    END IF;
    IF k IN ('sites', 'forms') AND (jsonb_typeof(p_options -> k) <> 'array' OR jsonb_array_length(p_options -> k) NOT BETWEEN 1 AND 300
                                    OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_options -> k) e WHERE jsonb_typeof(e) <> 'string')) THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: 条件 % は文字列の配列（1〜300 件）です', k USING ERRCODE = 'check_violation';
    END IF;
    IF k = 'include_in_progress' AND jsonb_typeof(p_options -> k) <> 'boolean' THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: 条件 % は true か false です', k USING ERRCODE = 'check_violation';
    END IF;
    IF k IN ('subjects', 'site_count', 'seed', 'missing_rate')
       AND (jsonb_typeof(p_options -> k) <> 'number' OR (p_options ->> k)::numeric <> trunc((p_options ->> k)::numeric)
            OR (p_options ->> k)::numeric NOT BETWEEN 0 AND 2147483647) THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: 条件 % は 0 以上の整数です', k USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  IF (p_options ->> 'subjects')::numeric NOT BETWEEN 1 AND 1000 OR (p_options ->> 'site_count')::numeric NOT BETWEEN 1 AND 20
     OR (p_options ->> 'missing_rate')::numeric NOT BETWEEN 0 AND 50 THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: ダミーデータの症例数は 1〜1000、施設数は 1〜20、欠測の割合は 0〜50（パーセント）です' USING ERRCODE = 'check_violation';
  END IF;
  IF p_options ->> 'label_lang' NOT IN ('ja', 'en') THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: label_lang は ja か en です' USING ERRCODE = 'check_violation';
  END IF;
  IF p_options ->> 'encoding' NOT IN ('utf8', 'cp932') THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: encoding は utf8 か cp932 です' USING ERRCODE = 'check_violation';
  END IF;
  IF (p_options ? 'from' AND NOT pg_input_is_valid(p_options ->> 'from', 'date'))
     OR (p_options ? 'to' AND NOT pg_input_is_valid(p_options ->> 'to', 'date'))
     OR (p_options ? 'cutoff' AND (p_options ->> 'cutoff' !~ '^\d{4}-\d{2}-\d{2}$' OR NOT pg_input_is_valid(p_options ->> 'cutoff', 'date'))) THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: from・to・cutoff は日付（YYYY-MM-DD）です' USING ERRCODE = 'check_violation';
  END IF;
  IF (p_options ->> 'from')::date > (p_options ->> 'to')::date THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: from が to より後です' USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- 依頼を記録する（export_request と割付群の依頼の共通部分）
CREATE FUNCTION edc_export_insert(p_study_id bigint, p_number text, p_kind text, p_formats text[], p_options jsonb,
                                  p_identifiable boolean) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  v_user  bigint := edc_current_user_id();
  v_opt   jsonb  := coalesce(p_options, '{}');
  v_fmt   text[];
  v_sites bigint[];
  v_req   bigint[];
  v_id    bigint;
BEGIN
  v_fmt := edc_export_formats(p_kind, p_formats);
  PERFORM edc_export_options_check(p_kind, v_opt);
  IF v_opt ? 'encoding' AND NOT 'csv' = ANY (v_fmt) THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: encoding は CSV・SAS の出力でだけ指定できます' USING ERRCODE = 'check_violation';
  END IF;
  v_sites := edc_export_permitted_sites(p_study_id, p_kind);
  IF coalesce(p_identifiable, false) THEN
    IF p_kind NOT IN ('data', 'audit_trail') OR p_study_id = 0 THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: identifiable 項目の値を含められるのはデータと試験の監査証跡の出力だけです' USING ERRCODE = 'check_violation';
    END IF;
    IF NOT edc_has_study_permission(p_study_id, 'export.identifiable') THEN
      RAISE EXCEPTION 'EXPORT_PERMISSION: identifiable 項目の値を含めるには export.identifiable の権限が要ります'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  IF v_opt ? 'sites' THEN
    SELECT coalesce(array_agg(ss.id ORDER BY ss.id), '{}') INTO v_req
      FROM study_sites ss WHERE ss.study_id = p_study_id AND ss.site_code IN (SELECT jsonb_array_elements_text(v_opt -> 'sites'));
    IF cardinality(v_req) <> (SELECT count(DISTINCT x) FROM jsonb_array_elements_text(v_opt -> 'sites') x) THEN
      RAISE EXCEPTION 'EXPORT_OPTIONS: 試験にない施設番号があります' USING ERRCODE = 'check_violation';
    END IF;
    IF v_sites IS NOT NULL AND NOT (v_req <@ v_sites) THEN
      RAISE EXCEPTION 'EXPORT_PERMISSION: % の権限のない施設が含まれています', edc_export_permission(p_kind) USING ERRCODE = 'insufficient_privilege';
    END IF;
    v_sites := v_req;
  END IF;
  IF p_study_id <> 0 AND edc_study_version_id(p_study_id) IS NULL THEN
    RAISE EXCEPTION 'EXPORT_NO_VERSION: 入力に使う版がないため出力できません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF (SELECT count(*) FROM export_jobs x WHERE x.study_id = p_study_id AND x.requested_by = v_user AND x.status = 'queued') >= 3 THEN
    RAISE EXCEPTION 'EXPORT_BUSY: 処理待ちの出力が 3 件あります。終わってから依頼します' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  INSERT INTO export_jobs (study_id, number, kind, formats, options, include_identifiable, unblinded, site_ids,
                           requested_by, channel, request_id)
  VALUES (p_study_id, p_number, p_kind, v_fmt, v_opt, coalesce(p_identifiable, false), p_kind = 'rand_assignments', v_sites,
          v_user, edc_ctx('channel'), edc_ctx('request_id'))
  RETURNING id INTO v_id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'export.request', 'target_type', 'export_job', 'target_id', v_id, 'target_ref', p_number,
    'new_value', jsonb_build_object('kind', p_kind, 'formats', to_jsonb(v_fmt), 'options', v_opt,
                                    'include_identifiable', coalesce(p_identifiable, false), 'unblinded', p_kind = 'rand_assignments',
                                    'sites', (SELECT jsonb_agg(ss.site_code ORDER BY ss.site_code) FROM study_sites ss
                                               WHERE ss.study_id = p_study_id AND ss.id = ANY (v_sites))))));
  RETURN v_id;
END $$;

-- ---------------------------------------------------------------------
-- 4. 依頼・開始・完了・失敗・ダウンロード（7 章）
-- ---------------------------------------------------------------------
-- 依頼（画面だけ。MCP の出力ツールはない）。割付群の出力（rand_assignments）は unblinded.export_request_assignments
CREATE FUNCTION export_request(p_study_id bigint, p_number text, p_kind text, p_formats text[], p_options jsonb DEFAULT '{}',
                               p_include_identifiable boolean DEFAULT false) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  PERFORM edc_export_context(p_study_id, 'export_request', ARRAY['web']);
  IF p_kind IS NULL OR p_kind NOT IN ('data', 'audit_trail', 'access_log', 'queries', 'deviations', 'signatures', 'kri',
                                      'release_history', 'crf_blank', 'acrf', 'dummy') THEN
    RAISE EXCEPTION 'EXPORT_KIND: 出力の種類 % はありません（割付群は非盲検の画面から依頼します）', coalesce(p_kind, '-')
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_study_id = 0 AND p_kind NOT IN ('audit_trail', 'access_log') THEN
    RAISE EXCEPTION 'EXPORT_KIND: 全体（試験 0）で出せるのは監査証跡とアクセスログだけです' USING ERRCODE = 'check_violation';
  END IF;
  RETURN edc_export_insert(p_study_id, p_number, p_kind, p_formats, p_options, p_include_identifiable);
END $$;

-- 開始（ワーカー。REPEATABLE READ のトランザクションの最初の文で呼ぶ）。抽出時点 = この文の開始時刻
CREATE FUNCTION export_start(p_job_id bigint) RETURNS export_jobs
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_start', ARRAY['system']);
  IF current_setting('transaction_isolation') NOT IN ('repeatable read', 'serializable') THEN
    RAISE EXCEPTION 'EXPORT_SNAPSHOT: 出力は REPEATABLE READ のトランザクションで行います（全ファイルを同じ抽出時点にするため）'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF j.status <> 'queued' THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % は % です', j.number, j.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  UPDATE export_jobs
     SET status = 'running', started_at = clock_timestamp(), snapshot_at = statement_timestamp(),
         study_version_id = CASE WHEN j.study_id = 0 THEN NULL ELSE edc_study_version_id(j.study_id) END,
         object_prefix = format('exports/%s/%s', j.study_id, j.number),
         -- キーオープンの後のデータの出力（抽出時点の承認済みのキーオープン）
         key_open_id = CASE WHEN j.kind = 'data' THEN edc_key_open_approved(j.study_id) END
   WHERE id = j.id
  RETURNING * INTO j;
  RETURN j;
END $$;

-- 完了（ワーカー。開始と同じトランザクション）。ファイルの一覧と manifest のハッシュを記録する（監査証跡は export_record_complete）。
-- p_password: zip のパスワード（アプリが暗号化した値）。ダミーデータのほかは要る（7.7）
CREATE FUNCTION export_finish(p_job_id bigint, p_files jsonb, p_manifest_sha256 text, p_warnings jsonb DEFAULT '[]', p_password text DEFAULT NULL)
RETURNS export_jobs
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j     export_jobs;
  v_now timestamptz;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_finish', ARRAY['system']);
  IF j.status <> 'running' THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % はこのトランザクションで開始していません（%）', j.number, j.status
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF jsonb_typeof(p_files) IS DISTINCT FROM 'array' OR jsonb_array_length(p_files) NOT BETWEEN 1 AND 1000
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_files) e
                 WHERE CASE WHEN jsonb_typeof(e) <> 'object' THEN true
                            WHEN (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(e) k) <> ARRAY['bytes', 'name', 'rows', 'sha256'] THEN true
                            WHEN coalesce(e ->> 'name', '') !~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,199}$' THEN true
                            WHEN jsonb_typeof(e -> 'rows') <> 'number' OR jsonb_typeof(e -> 'bytes') <> 'number' THEN true
                            WHEN (e ->> 'rows')::numeric < 0 OR (e ->> 'bytes')::numeric < 0
                                 OR (e ->> 'rows')::numeric <> trunc((e ->> 'rows')::numeric)
                                 OR (e ->> 'bytes')::numeric <> trunc((e ->> 'bytes')::numeric) THEN true
                            ELSE coalesce(e ->> 'sha256', '') !~ '^[0-9a-f]{64}$' END)
     OR (SELECT count(DISTINCT e ->> 'name') FROM jsonb_array_elements(p_files) e) <> jsonb_array_length(p_files) THEN
    RAISE EXCEPTION 'EXPORT_FILES: ファイルの一覧は [{name, rows, bytes, sha256}]（1〜1000 件、名前は重複なし）です'
      USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(p_manifest_sha256, '') !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'EXPORT_FILES: manifest の SHA-256（16 進 64 桁）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  IF jsonb_typeof(coalesce(p_warnings, '[]')) <> 'array' OR jsonb_array_length(coalesce(p_warnings, '[]')) > 10000 THEN
    RAISE EXCEPTION 'EXPORT_FILES: 警告は配列（10000 件まで）です' USING ERRCODE = 'check_violation';
  END IF;
  IF (j.kind = 'dummy') <> (p_password IS NULL) THEN
    RAISE EXCEPTION 'EXPORT_PASSWORD: ダミーデータのほかの出力には zip のパスワードが要ります（ダミーデータには付けません）'
      USING ERRCODE = 'check_violation';
  END IF;
  v_now := clock_timestamp();
  -- 完了の時刻は 1 回だけ取る（clock_timestamp() を 2 回呼ぶと、期限が完了の 7 日後から 1 マイクロ秒ずれることがある。DS-14 13 章）
  UPDATE export_jobs
     SET status = 'done', finished_at = v_now, expires_at = v_now + interval '7 days',
         files = p_files, manifest_sha256 = p_manifest_sha256, warnings = coalesce(p_warnings, '[]')
   WHERE id = j.id
  RETURNING * INTO j;
  IF p_password IS NOT NULL THEN
    INSERT INTO export_passwords (job_id, study_id, ciphertext, expires_at) VALUES (j.id, j.study_id, p_password, j.expires_at);
  END IF;
  -- 監査証跡はここでは書かない。REPEATABLE READ の中で audit_heads を更新すると、抽出時点の後にほかの人がこの試験の
  -- 監査証跡を書いていた場合に「could not serialize access」で失敗するため。コミットの後に export_record_complete で書く（7.3）
  RETURN j;
END $$;

-- 完了の記録（ワーカー。export_finish のトランザクションをコミットした後に、READ COMMITTED の別のトランザクションで呼ぶ）。
-- 監査証跡 export.complete を書き、audited_at を付ける。記録済みなら何もせず false を返す。
-- ワーカーが記録の前に止まった場合は、定期処理が done で audited_at が null の依頼を探して呼び直す。ダウンロードは記録の後だけ（7.4）
CREATE FUNCTION export_record_complete(p_job_id bigint) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_record_complete', ARRAY['system']);
  IF j.status <> 'done' THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % は % です', j.number, j.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF j.audited_at IS NOT NULL THEN
    RETURN false;
  END IF;
  PERFORM audit_append(j.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'export.complete', 'target_type', 'export_job', 'target_id', j.id, 'target_ref', j.number,
    'new_value', jsonb_build_object('kind', j.kind, 'snapshot_at', j.snapshot_at, 'study_version_id', j.study_version_id,
                                    'files', (SELECT jsonb_agg(jsonb_build_object('name', e ->> 'name', 'rows', e -> 'rows', 'sha256', e ->> 'sha256'))
                                                FROM jsonb_array_elements(j.files) e),
                                    'manifest_sha256', j.manifest_sha256, 'include_identifiable', j.include_identifiable,
                                    'unblinded', j.unblinded, 'key_open_id', j.key_open_id,
                                    'warnings', jsonb_array_length(j.warnings)))));
  UPDATE export_jobs SET audited_at = clock_timestamp() WHERE id = j.id;
  RETURN true;
END $$;

-- 失敗（ワーカー。開始したトランザクションを取り消した後に、別のトランザクションで）
CREATE FUNCTION export_fail(p_job_id bigint, p_error text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_fail', ARRAY['system']);
  IF j.status <> 'queued' THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % は % です', j.number, j.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF char_length(btrim(coalesce(p_error, ''))) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'EXPORT_FILES: 失敗の内容（1〜2000 文字）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE export_jobs SET status = 'failed', finished_at = clock_timestamp(), error = p_error WHERE id = j.id;
  PERFORM audit_append(j.study_id, jsonb_build_array(jsonb_build_object(
    'action', 'export.fail', 'target_type', 'export_job', 'target_id', j.id, 'target_ref', j.number,
    'new_value', jsonb_build_object('kind', j.kind, 'error', p_error))));
END $$;

-- ダウンロードとパスワードの表示で同じ確かめ: 本人・状態・期限・権限（取り消されていないか）
CREATE FUNCTION edc_export_download_check(j export_jobs) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  v_sites bigint[];
BEGIN
  IF j.requested_by <> edc_current_user_id() THEN
    RAISE EXCEPTION 'EXPORT_PERMISSION: 出力をダウンロードできるのは依頼した本人だけです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF j.status <> 'done' THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % は % です', j.number, j.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF j.audited_at IS NULL THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % の完了の記録がまだです（記録の後にダウンロードできます）', j.number
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF clock_timestamp() >= j.expires_at THEN
    RAISE EXCEPTION 'EXPORT_EXPIRED: 出力 % のダウンロード期限（%）を過ぎています', j.number, j.expires_at
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  v_sites := edc_export_permitted_sites(j.study_id, j.kind);
  IF v_sites IS NOT NULL AND (j.site_ids IS NULL OR NOT (j.site_ids <@ v_sites)) THEN
    RAISE EXCEPTION 'EXPORT_PERMISSION: 出力に含まれる施設の権限がなくなっています' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF j.include_identifiable AND NOT edc_has_study_permission(j.study_id, 'export.identifiable') THEN
    RAISE EXCEPTION 'EXPORT_PERMISSION: identifiable 項目を含む出力には export.identifiable の権限が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
END $$;

-- ダウンロードの共通部分: 確かめて、アクセスログに残してキーを返す
CREATE FUNCTION edc_export_do_download(j export_jobs, p_file text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM edc_export_download_check(j);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(j.files) e WHERE e ->> 'name' = p_file) THEN
    RAISE EXCEPTION 'EXPORT_FILES: 出力 % にファイル % はありません', j.number, coalesce(p_file, '-') USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO access_logs (study_id, event, actor_id, channel, tool, filters, returned, request_id)
  VALUES (j.study_id, 'export_download', edc_current_user_id(), 'web', 'export_download',
          jsonb_build_object('job', j.number, 'kind', j.kind),
          jsonb_build_object('file', p_file, 'rows', (SELECT e -> 'rows' FROM jsonb_array_elements(j.files) e WHERE e ->> 'name' = p_file),
                             'snapshot_at', j.snapshot_at, 'include_identifiable', j.include_identifiable, 'unblinded', j.unblinded,
                             'key_open_id', j.key_open_id),
          edc_ctx('request_id'));
  IF j.unblinded THEN
    PERFORM audit_append(j.study_id, jsonb_build_array(jsonb_build_object(
      'action', 'export.download_unblinded', 'target_type', 'export_job', 'target_id', j.id, 'target_ref', j.number,
      'new_value', jsonb_build_object('file', p_file))));
  END IF;
  RETURN j.object_prefix || '/' || p_file;
END $$;

-- ダウンロード（画面）。返すのは S3 のキー。アプリが 5 分の署名付き URL にする
CREATE FUNCTION export_download(p_job_id bigint, p_file text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_download', ARRAY['web']);
  IF j.unblinded THEN
    RAISE EXCEPTION 'EXPORT_UNBLINDED: 割付群を含む出力は非盲検の画面からだけダウンロードできます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN edc_export_do_download(j, p_file);
END $$;

-- パスワードの表示の共通部分（7.7）: ダウンロードと同じ規則で確かめ、アクセスログ export_password に残して、暗号化した値を返す
-- （アプリが戻して画面に出す。パスワードそのものは記録しない）
CREATE FUNCTION edc_export_do_password(j export_jobs) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  v_ciphertext text;
BEGIN
  PERFORM edc_export_download_check(j);
  SELECT p.ciphertext INTO v_ciphertext FROM export_passwords p WHERE p.job_id = j.id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_PASSWORD: 出力 % にパスワードはありません', j.number USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO access_logs (study_id, event, actor_id, channel, tool, filters, returned, request_id)
  VALUES (j.study_id, 'export_password', edc_current_user_id(), 'web', 'export_password',
          jsonb_build_object('job', j.number, 'kind', j.kind),
          jsonb_build_object('include_identifiable', j.include_identifiable, 'unblinded', j.unblinded, 'key_open_id', j.key_open_id),
          edc_ctx('request_id'));
  RETURN v_ciphertext;
END $$;

-- パスワードの表示（画面）。割付群の出力は unblinded.export_password_assignments だけ
CREATE FUNCTION export_password(p_job_id bigint) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_password', ARRAY['web']);
  IF j.unblinded THEN
    RAISE EXCEPTION 'EXPORT_UNBLINDED: 割付群を含む出力のパスワードは非盲検の画面からだけ表示できます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN edc_export_do_password(j);
END $$;

-- 期限を過ぎたパスワードを消す（定期処理。edc:jobs:exports）。消した数を返す
CREATE FUNCTION export_passwords_purge() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_n integer;
BEGIN
  IF edc_ctx('channel') IS DISTINCT FROM 'system' THEN
    RAISE EXCEPTION 'EXPORT_CHANNEL: export_passwords_purge は定期処理だけが行います' USING ERRCODE = 'insufficient_privilege';
  END IF;
  DELETE FROM export_passwords WHERE expires_at <= clock_timestamp();
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END $$;

-- ---------------------------------------------------------------------
-- 5. 行を返す関数（ワーカー。running の依頼でだけ。6 章・8 章）
-- ---------------------------------------------------------------------
-- このトランザクションで開始した依頼か。p_kinds = この行を出す種類（データの出力は記録の行を読めない。決定 20）
CREATE FUNCTION edc_export_running(p_job_id bigint, p_kinds text[]) RETURNS export_jobs
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id;
  IF NOT FOUND OR j.status <> 'running' THEN
    RAISE EXCEPTION 'EXPORT_STATE: 出力 % はこのトランザクションで開始していません', coalesce(j.number, p_job_id::text)
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'system' THEN
    RAISE EXCEPTION 'EXPORT_CHANNEL: 出力の行はワーカー（system）だけが読みます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF current_setting('transaction_isolation') NOT IN ('repeatable read', 'serializable') THEN
    RAISE EXCEPTION 'EXPORT_SNAPSHOT: 出力は REPEATABLE READ のトランザクションで行います' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT j.kind = ANY (p_kinds) THEN
    RAISE EXCEPTION 'EXPORT_KIND: 出力 % の種類 % ではこの行は出しません', j.number, j.kind USING ERRCODE = 'check_violation';
  END IF;
  RETURN j;
END $$;

-- 症例（データセット SUBJECTS。6.5）。割付群は含めない。cohort は群ごとの割付（DS-09 決定 22）の群の項目の値（入力完了の記録だけ。
-- アプリが割付のない群の決まった群を引く。群ごとの割付でない試験は null）。rand_dates は 2 段目からの割付日（決定 23。{"2": 日付}）
-- 行はデータの出力とアーカイブの data/（DS-13 7.1 の 3）の共通（edc_data_subject_rows。p_site_ids が null ならすべての施設）
CREATE FUNCTION edc_data_subject_rows(p_study_id bigint, p_version_id bigint, p_site_ids bigint[])
RETURNS TABLE (site_code text, subject_no text, status text, is_test boolean, enrolled_on date, eligibility_confirmed_on date,
               randomized_on date, treatment_ended_on date, ended_on date, consent_withdrawn_on date, withdrawal_data_use text,
               excluded boolean, cohort text, rand_dates jsonb)
LANGUAGE plpgsql STABLE AS $$
#variable_conflict use_column
DECLARE
  v_item text := (SELECT sv.spec_json #>> '{randomizations,cohort_item}' FROM study_versions sv
                   WHERE sv.study_id = p_study_id AND sv.id = p_version_id);
BEGIN
  RETURN QUERY
  SELECT ss.site_code, s.subject_no, s.status, s.is_test, s.enrolled_on, s.eligibility_confirmed_on, s.randomized_on,
         s.treatment_ended_on, s.ended_on, s.consent_withdrawn_on, s.withdrawal_data_use,
         s.withdrawal_data_use IS NOT DISTINCT FROM 'exclude',
         CASE WHEN v_item IS NOT NULL THEN (SELECT c.value FROM edc_subject_cohort(s.study_id, s.id, v_item) c WHERE c.complete) END,
         s.rand_dates
    FROM subjects s JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
   WHERE s.study_id = p_study_id AND (p_site_ids IS NULL OR s.study_site_id = ANY (p_site_ids))
   ORDER BY ss.site_code, s.subject_no;
END $$;

CREATE FUNCTION export_subject_rows(p_job_id bigint)
RETURNS TABLE (site_code text, subject_no text, status text, is_test boolean, enrolled_on date, eligibility_confirmed_on date,
               randomized_on date, treatment_ended_on date, ended_on date, consent_withdrawn_on date, withdrawal_data_use text,
               excluded boolean, cohort text, rand_dates jsonb)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['data']);
BEGIN
  RETURN QUERY SELECT * FROM edc_data_subject_rows(j.study_id, j.study_version_id, j.site_ids);
END $$;

-- キーオープンの後のデータの出力の群（DS-09 8.1、決定 21）。開始で承認済みのキーオープンを結んだ依頼でだけ、
-- 割り付けた症例の割付番号・群・因子の水準（因子の順。本当の値）を段ごとに返す（再割付は 2 段目から。決定 23）。
-- 群を読むため所有者の権限（edc_app は unblinded スキーマを読めない）。行はアーカイブの data/ と共通（edc_data_key_open_rows。
-- 所有者の権限の関数だけが呼ぶ。アプリには与えない）
CREATE FUNCTION edc_data_key_open_rows(p_study_id bigint, p_site_ids bigint[])
RETURNS TABLE (site_code text, subject_no text, allocation_no text, arm text, levels text[], rand_id text, stage integer)
LANGUAGE sql STABLE AS $$
  SELECT ss.site_code, s.subject_no, a.allocation_no, x.arm, x.levels, a.rand_id, a.stage
    FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
    JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
   WHERE a.study_id = p_study_id AND (p_site_ids IS NULL OR s.study_site_id = ANY (p_site_ids))
   ORDER BY ss.site_code, s.subject_no, a.stage
$$;

CREATE FUNCTION export_key_open_rows(p_job_id bigint)
RETURNS TABLE (site_code text, subject_no text, allocation_no text, arm text, levels text[], rand_id text, stage integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['data']);
BEGIN
  IF j.key_open_id IS NULL
     OR NOT EXISTS (SELECT 1 FROM key_opens k WHERE k.study_id = j.study_id AND k.id = j.key_open_id AND k.status = 'approved') THEN
    RAISE EXCEPTION 'EXPORT_KEY_OPEN: 出力 % はキーオープンの後の出力ではありません（群は出しません）', j.number
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN QUERY SELECT * FROM edc_data_key_open_rows(j.study_id, j.site_ids);
END $$;

-- 値（縦持ち。1 行 = 1 値。6.6）。横持ちはアプリがこれを dataset ごとに並べ替えて作る（行を除いた行は横持ちに入れない）
--   identifiable 項目は、依頼が値を含めるものでなければ value を空にして masked。spec にない項目も伏せる
--   入力完了の値だけ（決定 28。2026-12-14 のユーザーの決定）: 依頼の include_in_progress が true でなければ、入力完了のフォーム
--   （行ごとに入力完了にするフォームは入力完了の行）の値だけを返す。form_status はその状態（行ごとのフォームは行の状態）
--   行はアーカイブの data/（DS-13 7.1 の 3。identifiable の値も入力中も含める）と共通（edc_data_item_rows）
CREATE FUNCTION edc_data_item_rows(p_study_id bigint, p_version_id bigint, p_site_ids bigint[], p_identifiable boolean,
                                   p_in_progress boolean, p_form_oid text)
RETURNS TABLE (dataset text, site_code text, subject_no text, excluded boolean, event_oid text, visitnum numeric, repeat_no integer,
               form_oid text, form_status text, group_oid text, row_no integer, row_removed boolean, item_oid text, data_type text,
               state text, value text, masked boolean, source text, version integer,
               entered_by text, entered_at timestamptz, updated_by text, updated_at timestamptz)
LANGUAGE plpgsql STABLE AS $$
#variable_conflict use_column
DECLARE
  v_spec jsonb;
BEGIN
  SELECT v.spec_json INTO v_spec FROM study_versions v WHERE v.study_id = p_study_id AND v.id = p_version_id;
  RETURN QUERY
  WITH it AS (SELECT * FROM edc_export_items(v_spec)),
       ds AS (SELECT d.dataset, d.form_oid, g.group_oid FROM export_datasets(v_spec) d CROSS JOIN LATERAL unnest(d.group_oids) g(group_oid)),
       evn AS (SELECT e ->> 'oid' AS event_oid, (e ->> 'visitnum')::numeric AS visitnum
                 FROM jsonb_array_elements(coalesce(v_spec -> 'events', '[]')) e)
  SELECT ds.dataset, ss.site_code, s.subject_no, s.withdrawal_data_use IS NOT DISTINCT FROM 'exclude',
         ei.event_oid, evn.visitnum, ei.repeat_no, fi.form_oid, coalesce(r.entry_status, fi.entry_status), d.group_oid, d.row_no,
         r.removed_at IS NOT NULL,
         d.item_oid, it.data_type, d.state,
         CASE WHEN coalesce(it.identifiable, true) AND NOT p_identifiable THEN NULL ELSE d.value END,
         coalesce(it.identifiable, true) AND NOT p_identifiable,
         d.source, d.version, ue.login, d.entered_at, uu.login, d.updated_at
    FROM item_data d
    JOIN form_instances fi ON fi.study_id = d.study_id AND fi.id = d.form_instance_id
    JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
    JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
    JOIN item_group_rows r ON r.study_id = d.study_id AND r.form_instance_id = d.form_instance_id
                          AND r.group_oid = d.group_oid AND r.row_no = d.row_no
    JOIN users ue ON ue.id = d.entered_by
    JOIN users uu ON uu.id = d.updated_by
    LEFT JOIN it ON it.form_oid = fi.form_oid AND it.group_oid = d.group_oid AND it.item_oid = d.item_oid
    LEFT JOIN ds ON ds.form_oid = fi.form_oid AND ds.group_oid = d.group_oid
    LEFT JOIN evn ON evn.event_oid = ei.event_oid
   WHERE d.study_id = p_study_id AND (p_site_ids IS NULL OR s.study_site_id = ANY (p_site_ids))
     AND (p_form_oid IS NULL OR fi.form_oid = p_form_oid)
     AND (p_in_progress OR coalesce(r.entry_status, fi.entry_status) = 'complete')
   ORDER BY ss.site_code, s.subject_no, evn.visitnum NULLS LAST, ei.event_oid, ei.repeat_no, fi.form_oid,
            d.group_oid, d.row_no, it.go, it.io, d.item_oid;
END $$;

CREATE FUNCTION export_item_rows(p_job_id bigint, p_form_oid text DEFAULT NULL)
RETURNS TABLE (dataset text, site_code text, subject_no text, excluded boolean, event_oid text, visitnum numeric, repeat_no integer,
               form_oid text, form_status text, group_oid text, row_no integer, row_removed boolean, item_oid text, data_type text,
               state text, value text, masked boolean, source text, version integer,
               entered_by text, entered_at timestamptz, updated_by text, updated_at timestamptz)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['data']);
BEGIN
  RETURN QUERY SELECT * FROM edc_data_item_rows(j.study_id, j.study_version_id, j.site_ids, j.include_identifiable,
                                                coalesce((j.options ->> 'include_in_progress')::boolean, false), p_form_oid);
END $$;

-- 監査証跡の行（8 章）。画面の検索と出力が同じ問い合わせを使う
CREATE TYPE export_audit_row AS (
  seq bigint, occurred_at timestamptz, tz text, actor_login text, actor_name text, channel text, origin text, action text,
  target_type text, target_ref text, subject_no text, event_oid text, form_oid text, item_oid text, row_no integer,
  old_value jsonb, new_value jsonb, masked boolean, reason text, request_id text, mcp_plan_id text, test_role text);

-- 条件に合う行。番号が p_lo より大きく p_hi より小さいもの（並べ方・件数・見せ方は edc_audit_rows が決める）
CREATE FUNCTION edc_audit_base(p_study_id bigint, p_filters jsonb, p_lo bigint, p_hi bigint)
RETURNS SETOF audit_events
LANGUAGE sql STABLE AS $$
  SELECT a.* FROM audit_events a
   WHERE a.study_id = p_study_id AND a.seq > p_lo AND a.seq < p_hi
     AND (p_filters ->> 'subject' IS NULL
          OR a.subject_id = (SELECT s.id FROM subjects s WHERE s.study_id = p_study_id AND s.subject_no = p_filters ->> 'subject'))
     AND (p_filters ->> 'form' IS NULL OR a.form_oid = p_filters ->> 'form')
     AND (p_filters ->> 'item' IS NULL OR a.item_oid = p_filters ->> 'item')
     AND (p_filters ->> 'user' IS NULL OR a.actor_login = p_filters ->> 'user'
          OR a.actor_id IN (SELECT edc_login_user_ids(p_filters ->> 'user')))   -- ログイン ID を変えた人の前の記録も（2026-12-19）
     AND (p_filters ->> 'from' IS NULL
          OR a.occurred_at >= ((p_filters ->> 'from')::date)::timestamp AT TIME ZONE coalesce(edc_ctx('tz'), 'Asia/Tokyo'))
     AND (p_filters ->> 'to' IS NULL
          OR a.occurred_at < ((p_filters ->> 'to')::date + 1)::timestamp AT TIME ZONE coalesce(edc_ctx('tz'), 'Asia/Tokyo'))
$$;

-- 古い順（p_desc = false）: 番号が p_after より大きい行を番号の昇順に。
-- 新しい順（p_desc = true。画面の既定。2026-12-13 のユーザーの決定）: 番号が p_after より小さい行（p_after が 0 なら最新から）を降順に。
-- p_limit が null なら全件（出力）。大きな試験でも画面が開くよう、先に p_limit 件に絞ってから名前・伏せ字を付ける（DS-14 11.1）
-- p_reveal: all = identifiable 項目の値も出す、site = 症例の施設の data.view があれば出す（画面）、none = 伏せる
CREATE FUNCTION edc_audit_rows(p_study_id bigint, p_filters jsonb, p_spec jsonb, p_reveal text, p_after bigint, p_limit integer,
                               p_desc boolean DEFAULT false)
RETURNS SETOF export_audit_row
LANGUAGE plpgsql STABLE AS $$
BEGIN
  RETURN QUERY
  WITH idf AS MATERIALIZED (SELECT i.form_oid, i.item_oid FROM edc_export_items(p_spec) i WHERE i.identifiable),
       page AS MATERIALIZED (
         (SELECT * FROM edc_audit_base(p_study_id, p_filters, 0, coalesce(nullif(p_after, 0), 9223372036854775807)) b
           WHERE p_desc ORDER BY b.seq DESC LIMIT p_limit)
         UNION ALL
         (SELECT * FROM edc_audit_base(p_study_id, p_filters, coalesce(p_after, 0), 9223372036854775807) b
           WHERE NOT p_desc ORDER BY b.seq LIMIT p_limit))
  SELECT a.seq, a.occurred_at, a.tz, a.actor_login, u.name_ja, a.channel, a.origin, a.action, a.target_type, a.target_ref,
         s.subject_no, a.event_oid, a.form_oid, a.item_oid, a.row_no,
         CASE WHEN m.hide THEN NULL ELSE a.old_value END, CASE WHEN m.hide THEN NULL ELSE a.new_value END, m.hide,
         a.reason, a.request_id, a.mcp_plan_id, a.test_role
    FROM page a
    JOIN users u ON u.id = a.actor_id
    LEFT JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
   CROSS JOIN LATERAL (
     SELECT (a.old_value IS NOT NULL OR a.new_value IS NOT NULL)
            AND EXISTS (SELECT 1 FROM idf WHERE idf.form_oid = a.form_oid AND idf.item_oid = a.item_oid)
            AND CASE p_reveal WHEN 'all' THEN false
                              WHEN 'site' THEN NOT coalesce(edc_has_site_permission(a.study_id, s.study_site_id, 'data.view'), false)
                              ELSE true END AS hide OFFSET 0) m
   ORDER BY CASE WHEN p_desc THEN -a.seq ELSE a.seq END;
END $$;

CREATE FUNCTION export_audit_rows(p_job_id bigint) RETURNS SETOF export_audit_row
LANGUAGE plpgsql STABLE AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['audit_trail']);
BEGIN
  RETURN QUERY
  SELECT * FROM edc_audit_rows(j.study_id, j.options - 'label_lang' - 'encoding',
                               (SELECT v.spec_json FROM study_versions v WHERE v.study_id = j.study_id AND v.id = j.study_version_id),
                               CASE WHEN j.include_identifiable THEN 'all' ELSE 'none' END, 0, NULL);
END $$;

-- アクセスログの行。subject_nos = 返した症例の番号（空白区切り。症例のない出来事は null）。画面での閲覧と MCP の読み取り（returned の
-- subject_ids）・緊急キーオープン（subject_id）から引く。症例での絞り込み（subject）も同じ（「この症例をだれが見たか」。DS-01 8 章）
CREATE TYPE export_access_row AS (
  id bigint, occurred_at timestamptz, event text, actor_login text, login_attempted text, channel text, tool text,
  filters jsonb, returned jsonb, request_id text, client_ip inet, user_agent text, subject_nos text);

-- 条件に合う行。id が p_lo より大きく p_hi より小さいもの（並べ方・件数・見せ方は edc_access_rows が決める）。
-- 症例の id は 1 回だけ引く。ない症例番号なら null になり 0 件
CREATE FUNCTION edc_access_base(p_study_id bigint, p_filters jsonb, p_lo bigint, p_hi bigint)
RETURNS SETOF access_logs
LANGUAGE sql STABLE AS $$
  SELECT l.* FROM access_logs l
   WHERE l.study_id = p_study_id AND l.id > p_lo AND l.id < p_hi
     AND (p_filters ->> 'user' IS NULL OR l.login_attempted = p_filters ->> 'user'
          OR l.actor_id IN (SELECT edc_login_user_ids(p_filters ->> 'user')))   -- 今の ID と前の ID（02_identity.sql）
     AND (p_filters ->> 'event' IS NULL OR l.event = p_filters ->> 'event')
     AND (p_filters ->> 'subject' IS NULL
          OR l.returned @> (SELECT jsonb_build_object('subject_ids', jsonb_build_array(s.id)) FROM subjects s
                             WHERE s.study_id = p_study_id AND s.subject_no = p_filters ->> 'subject')
          OR l.returned @> (SELECT jsonb_build_object('subject_id', s.id) FROM subjects s
                             WHERE s.study_id = p_study_id AND s.subject_no = p_filters ->> 'subject'))
     AND (p_filters ->> 'from' IS NULL
          OR l.occurred_at >= ((p_filters ->> 'from')::date)::timestamp AT TIME ZONE coalesce(edc_ctx('tz'), 'Asia/Tokyo'))
     AND (p_filters ->> 'to' IS NULL
          OR l.occurred_at < ((p_filters ->> 'to')::date + 1)::timestamp AT TIME ZONE coalesce(edc_ctx('tz'), 'Asia/Tokyo'))
$$;

-- 並べ方・続きの位置・件数は edc_audit_rows と同じ（番号の代わりに id）。先に p_limit 件に絞ってから、名前と症例番号を付ける（DS-14 11.1）
CREATE FUNCTION edc_access_rows(p_study_id bigint, p_filters jsonb, p_after bigint, p_limit integer, p_desc boolean DEFAULT false)
RETURNS SETOF export_access_row
LANGUAGE plpgsql STABLE AS $$
BEGIN
  RETURN QUERY
  WITH page AS MATERIALIZED (
         (SELECT * FROM edc_access_base(p_study_id, p_filters, 0, coalesce(nullif(p_after, 0), 9223372036854775807)) b
           WHERE p_desc ORDER BY b.id DESC LIMIT p_limit)
         UNION ALL
         (SELECT * FROM edc_access_base(p_study_id, p_filters, coalesce(p_after, 0), 9223372036854775807) b
           WHERE NOT p_desc ORDER BY b.id LIMIT p_limit))
  SELECT l.id, l.occurred_at, l.event, u.login, l.login_attempted, l.channel, l.tool, l.filters, l.returned, l.request_id,
         l.client_ip, l.user_agent,
         (SELECT string_agg(s.subject_no, ' ' ORDER BY s.subject_no) FROM subjects s
           WHERE s.study_id = l.study_id
             AND s.id IN (SELECT x::bigint FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(l.returned -> 'subject_ids') = 'array'
                                                                               THEN l.returned -> 'subject_ids' ELSE '[]' END) x
                          UNION ALL SELECT (l.returned ->> 'subject_id')::bigint))
    FROM page l LEFT JOIN users u ON u.id = l.actor_id
   ORDER BY CASE WHEN p_desc THEN -l.id ELSE l.id END;
END $$;

CREATE FUNCTION export_access_log_rows(p_job_id bigint) RETURNS SETOF export_access_row
LANGUAGE plpgsql STABLE AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['access_log']);
BEGIN
  RETURN QUERY SELECT * FROM edc_access_rows(j.study_id, j.options, 0, NULL);
END $$;

-- クエリの履歴（1 行 = 1 クエリ。やりとりは messages に時刻順）
-- 行はクエリの出力とアーカイブの症例 PDF（DS-13 7.2 の casebooks/）の共通（edc_query_rows。p_site_ids が null ならすべての施設）
CREATE FUNCTION edc_query_rows(p_study_id bigint, p_site_ids bigint[])
RETURNS TABLE (number text, site_code text, subject_no text, event_oid text, repeat_no integer, form_oid text, group_oid text,
               row_no integer, item_oid text, check_oid text, origin text, status text, text_ja text, text_en text,
               raised_by text, raised_at timestamptz, channel text, answer_count integer, reopen_count integer,
               closed_by text, closed_at timestamptz, close_kind text, messages jsonb)
LANGUAGE sql STABLE AS $$
  SELECT q.number, ss.site_code, s.subject_no, ei.event_oid, ei.repeat_no, fi.form_oid, q.group_oid, q.row_no, q.item_oid,
         q.check_oid, q.origin, q.status, q.text ->> 'ja', q.text ->> 'en', ur.login, q.raised_at, q.channel,
         q.answer_count, q.reopen_count, uc.login, q.closed_at, q.close_kind,
         coalesce((SELECT jsonb_agg(jsonb_build_object('kind', m.kind, 'close_kind', m.close_kind, 'body', m.body, 'author', um.login,
                                                       'created_at', m.created_at, 'channel', m.channel) ORDER BY m.created_at, m.id)
                     FROM query_messages m JOIN users um ON um.id = m.author_id
                    WHERE m.study_id = q.study_id AND m.query_id = q.id), '[]')
    FROM queries q
    JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
    JOIN event_instances ei ON ei.study_id = q.study_id AND ei.id = q.event_instance_id
    JOIN form_instances fi ON fi.study_id = q.study_id AND fi.id = q.form_instance_id
    JOIN users ur ON ur.id = q.raised_by
    LEFT JOIN users uc ON uc.id = q.closed_by
   WHERE q.study_id = p_study_id AND (p_site_ids IS NULL OR s.study_site_id = ANY (p_site_ids))
   ORDER BY q.raised_at, q.id
$$;

CREATE FUNCTION export_query_rows(p_job_id bigint)
RETURNS TABLE (number text, site_code text, subject_no text, event_oid text, repeat_no integer, form_oid text, group_oid text,
               row_no integer, item_oid text, check_oid text, origin text, status text, text_ja text, text_en text,
               raised_by text, raised_at timestamptz, channel text, answer_count integer, reopen_count integer,
               closed_by text, closed_at timestamptz, close_kind text, messages jsonb)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['queries']);
BEGIN
  RETURN QUERY SELECT * FROM edc_query_rows(j.study_id, j.site_ids);
END $$;

-- 逸脱の一覧（DS-07。チェックの文面は出力に使う版の spec から）。current_outcome = 評価単位の今の判定（pass なら解消済み）
CREATE FUNCTION export_deviation_rows(p_job_id bigint)
RETURNS TABLE (site_code text, subject_no text, event_oid text, repeat_no integer, form_oid text, row_no integer, check_oid text,
               message_ja text, message_en text, query_number text, recorded_by text, recorded_at timestamptz, current_outcome text)
LANGUAGE plpgsql STABLE AS $$
#variable_conflict use_column
DECLARE
  j      export_jobs := edc_export_running(p_job_id, ARRAY['deviations']);
  v_spec jsonb;
BEGIN
  SELECT v.spec_json INTO v_spec FROM study_versions v WHERE v.study_id = j.study_id AND v.id = j.study_version_id;
  RETURN QUERY
  SELECT ss.site_code, s.subject_no, ei.event_oid, ei.repeat_no, fi.form_oid, cr.row_no, d.check_oid,
         edc_export_text(c.value -> 'message', 'ja'), edc_export_text(c.value -> 'message', 'en'),
         q.number, u.login, d.recorded_at, cr.outcome
    FROM deviations d
    JOIN check_results cr ON cr.study_id = d.study_id AND cr.id = d.check_result_id
    JOIN form_instances fi ON fi.study_id = cr.study_id AND fi.id = cr.form_instance_id
    JOIN subjects s ON s.study_id = d.study_id AND s.id = d.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
    JOIN event_instances ei ON ei.study_id = d.study_id AND ei.id = d.event_instance_id
    JOIN queries q ON q.study_id = d.study_id AND q.id = d.query_id
    JOIN users u ON u.id = d.recorded_by
    LEFT JOIN LATERAL (SELECT x.value FROM jsonb_array_elements(coalesce(v_spec -> 'edit_checks', '[]')) x
                        WHERE x.value ->> 'oid' = d.check_oid LIMIT 1) c ON true
   WHERE d.study_id = j.study_id AND (j.site_ids IS NULL OR s.study_site_id = ANY (j.site_ids))
   ORDER BY ss.site_code, s.subject_no, d.recorded_at, d.id;
END $$;

-- 署名の記録（§11.50: 氏名・日時・意味。無効化も含める）。行は署名の出力とアーカイブの症例 PDF の共通（edc_signature_rows）。
-- フォームへの署名は Visit・回・フォームも返す（症例 PDF がフォームの欄に置く。出力の列には入れない）
CREATE FUNCTION edc_signature_rows(p_study_id bigint, p_site_ids bigint[])
RETURNS TABLE (site_code text, subject_no text, target_type text, target_ref text, meaning text, signer_login text, signer_name text,
               signed_at timestamptz, content_sha256 text, invalidated_at timestamptz, invalidated_reason text,
               event_oid text, repeat_no integer, form_oid text)
LANGUAGE sql STABLE AS $$
  SELECT ss.site_code, s.subject_no, g.target_type, g.target_ref, g.meaning, g.signer_login, g.signer_name, g.signed_at,
         encode(g.content_sha256, 'hex'), g.invalidated_at, g.invalidated_reason, ei.event_oid, ei.repeat_no, fi.form_oid
    FROM signatures g
    JOIN subjects s ON s.study_id = g.study_id AND s.id = g.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
    LEFT JOIN form_instances fi ON g.target_type = 'form_instance' AND fi.study_id = g.study_id AND fi.id = g.target_id
    LEFT JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE g.study_id = p_study_id AND (p_site_ids IS NULL OR s.study_site_id = ANY (p_site_ids))
   ORDER BY g.signed_at, g.id
$$;

CREATE FUNCTION export_signature_rows(p_job_id bigint)
RETURNS TABLE (site_code text, subject_no text, target_type text, target_ref text, meaning text, signer_login text, signer_name text,
               signed_at timestamptz, content_sha256 text, invalidated_at timestamptz, invalidated_reason text)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['signatures']);
BEGIN
  RETURN QUERY SELECT g.site_code, g.subject_no, g.target_type, g.target_ref, g.meaning, g.signer_login, g.signer_name, g.signed_at,
                      g.content_sha256, g.invalidated_at, g.invalidated_reason
                 FROM edc_signature_rows(j.study_id, j.site_ids) g;
END $$;

-- ---------------------------------------------------------------------
-- 6. 監査証跡・アクセスログの画面の検索（8 章）。呼ぶたびにアクセスログ audit_view に条件を残す
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_audit_access(p_study_id bigint, p_fn text, p_filters jsonb, p_kind text, p_limit integer) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM edc_export_context(p_study_id, p_fn, ARRAY['web']);
  IF p_study_id = 0 THEN
    IF NOT edc_has_global_permission('audit.read_global') THEN
      RAISE EXCEPTION 'EXPORT_PERMISSION: 全体の監査証跡・アクセスログの閲覧には audit.read_global の権限が要ります'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NOT edc_has_study_permission(p_study_id, 'audit.read') THEN
    RAISE EXCEPTION 'EXPORT_PERMISSION: 監査証跡・アクセスログの閲覧には audit.read の権限が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM edc_export_options_check(p_kind, coalesce(p_filters, '{}'));
  IF p_filters ? 'label_lang' THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: 画面の検索に label_lang は指定できません' USING ERRCODE = 'check_violation';
  END IF;
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: 1 回に返す件数は 1〜500 です' USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- p_desc: 新しい順（続きの位置 p_after_seq より前の行。0 なら最新から）。既定は古い順（続きの位置より後の行）
CREATE FUNCTION audit_search(p_study_id bigint, p_filters jsonb DEFAULT '{}', p_after_seq bigint DEFAULT 0, p_limit integer DEFAULT 100,
                             p_desc boolean DEFAULT false)
RETURNS SETOF export_audit_row
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM edc_audit_access(p_study_id, 'audit_search', p_filters, 'audit_trail', p_limit);
  INSERT INTO access_logs (study_id, event, actor_id, channel, tool, filters, request_id)
  VALUES (p_study_id, 'audit_view', edc_current_user_id(), 'web', 'audit_search',
          coalesce(p_filters, '{}') || jsonb_build_object('after_seq', coalesce(p_after_seq, 0), 'limit', p_limit,
                                                          'order', CASE WHEN p_desc THEN 'desc' ELSE 'asc' END),
          edc_ctx('request_id'));
  RETURN QUERY
  SELECT * FROM edc_audit_rows(p_study_id, coalesce(p_filters, '{}'), CASE WHEN p_study_id = 0 THEN NULL ELSE edc_study_spec(p_study_id) END,
                               'site', p_after_seq, p_limit, coalesce(p_desc, false));
END $$;

CREATE FUNCTION access_log_search(p_study_id bigint, p_filters jsonb DEFAULT '{}', p_after_id bigint DEFAULT 0, p_limit integer DEFAULT 100,
                                  p_desc boolean DEFAULT false)
RETURNS SETOF export_access_row
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM edc_audit_access(p_study_id, 'access_log_search', p_filters, 'access_log', p_limit);
  INSERT INTO access_logs (study_id, event, actor_id, channel, tool, filters, request_id)
  VALUES (p_study_id, 'audit_view', edc_current_user_id(), 'web', 'access_log_search',
          coalesce(p_filters, '{}') || jsonb_build_object('after_id', coalesce(p_after_id, 0), 'limit', p_limit,
                                                          'order', CASE WHEN p_desc THEN 'desc' ELSE 'asc' END),
          edc_ctx('request_id'));
  RETURN QUERY SELECT * FROM edc_access_rows(p_study_id, coalesce(p_filters, '{}'), p_after_id, p_limit, coalesce(p_desc, false));
END $$;

-- ---------------------------------------------------------------------
-- 7. KRI（10 章）。施設ごとの集計値だけ（症例単位の値・日付は返さない。URS-AI-007）
--    画面・CSV・MCP の kri_get が同じ関数を使う
-- ---------------------------------------------------------------------
CREATE FUNCTION kri_site_stats(p_study_id bigint, p_today date DEFAULT NULL, p_grace_days integer DEFAULT 7)
RETURNS TABLE (study_site_id bigint, site_code text, subjects integer, expected_forms integer, missing_forms integer,
               missing_form_rate numeric, data_points bigint, queries integer, queries_per_100 numeric,
               answered_queries integer, median_answer_days numeric, deviations integer, overdue_visits integer)
LANGUAGE plpgsql STABLE AS $$
#variable_conflict use_column
DECLARE
  v_tz    text := coalesce(edc_ctx('tz'), 'Asia/Tokyo');
  v_today date := coalesce(p_today, (now() AT TIME ZONE coalesce(edc_ctx('tz'), 'Asia/Tokyo'))::date);
  v_spec  jsonb;
BEGIN
  IF p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'kri_site_stats: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'system' AND NOT edc_has_study_permission(p_study_id, 'kri.read') THEN
    RAISE EXCEPTION 'EXPORT_PERMISSION: KRI の閲覧には kri.read の権限が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_grace_days IS NULL OR p_grace_days NOT BETWEEN 0 AND 90 THEN
    RAISE EXCEPTION 'EXPORT_OPTIONS: 入力の猶予日数は 0〜90 日です' USING ERRCODE = 'check_violation';
  END IF;
  v_spec := edc_study_spec(p_study_id);
  RETURN QUERY
  WITH ev AS (
    SELECT e ->> 'oid' AS event_oid, e ->> 'type' AS type, e -> 'forms' AS forms, e -> 'window' AS w, e ? 'retired' AS retired,
           coalesce((e ->> 'repeating')::boolean, false) AS rep, (e ->> 'max_repeats')::integer AS maxr
      FROM jsonb_array_elements(coalesce(v_spec -> 'events', '[]')) e
  ), retired_forms AS (
    SELECT f ->> 'oid' AS form_oid FROM jsonb_array_elements(coalesce(v_spec -> 'forms', '[]')) f WHERE f ? 'retired'
  ), su AS (
    SELECT s.id, s.study_site_id, s.status, s.ended_on, s.randomized_on, s.rand_dates, s.enrolled_on
      FROM subjects s WHERE s.study_id = p_study_id
  ), fc AS (
    -- フォームと値の数を、施設・Visit・フォームごとに 1 回だけ数える（大きな試験で時間がかかるのはここ。値は先にフォームごとに数える。DS-14 11.1）
    SELECT su.study_site_id, ei.event_oid, fi.form_oid,
           count(*) FILTER (WHERE fi.entry_status = 'complete' AND (ei.opened_at AT TIME ZONE v_tz)::date <= v_today - p_grace_days) AS complete,
           sum(d.n) AS n
      FROM form_instances fi
      JOIN event_instances ei ON ei.study_id = p_study_id AND ei.id = fi.event_instance_id
      JOIN su ON su.id = ei.subject_id
      LEFT JOIN (SELECT i.form_instance_id, count(*) AS n FROM item_data i WHERE i.study_id = p_study_id GROUP BY i.form_instance_id) d
             ON d.form_instance_id = fi.id
     WHERE fi.study_id = p_study_id
     GROUP BY su.study_site_id, ei.event_oid, fi.form_oid
  ), evc AS (
    SELECT su.study_site_id, ei.event_oid, count(*) AS n
      FROM event_instances ei JOIN su ON su.id = ei.subject_id
     WHERE ei.study_id = p_study_id AND (ei.opened_at AT TIME ZONE v_tz)::date <= v_today - p_grace_days
     GROUP BY su.study_site_id, ei.event_oid
  ), miss AS (
    -- 期待するフォーム: 開いてから猶予日数を過ぎたイベントの、spec のフォーム（使用終了と、その Visit での使用終了を除く。DS-03 6.2）
    -- 未入力 = 期待するフォーム − 入力完了（1 つの Visit に同じフォームは 1 つだけ。fi_unique）
    SELECT evc.study_site_id, sum(evc.n)::integer AS expected, sum(evc.n - coalesce(fc.complete, 0))::integer AS missing
      FROM evc
      JOIN ev ON ev.event_oid = evc.event_oid
     CROSS JOIN LATERAL jsonb_array_elements(ev.forms) fx
     CROSS JOIN LATERAL (SELECT coalesce(fx ->> 'form', fx #>> '{}') AS form_oid) f
      LEFT JOIN fc ON fc.study_site_id = evc.study_site_id AND fc.event_oid = evc.event_oid AND fc.form_oid = f.form_oid
     WHERE NOT (jsonb_typeof(fx) = 'object' AND fx ? 'retired')
       AND f.form_oid NOT IN (SELECT rf.form_oid FROM retired_forms rf)
     GROUP BY evc.study_site_id
  ), refs AS MATERIALIZED (
    -- フォームと項目はここで分ける（item_data の条件に split_part を書くと、RLS のため項目の索引が使われない）
    SELECT DISTINCT ev.w ->> 'anchor' AS ref, split_part(ev.w ->> 'anchor', '.', 1) AS form_oid, split_part(ev.w ->> 'anchor', '.', 2) AS item_oid
      FROM ev
     WHERE ev.type = 'scheduled' AND ev.w IS NOT NULL AND NOT ev.retired AND ev.w ->> 'anchor' NOT LIKE 'SYS.%'
  ), anc AS MATERIALIZED (
    -- 起点が CRF の項目のときの値。選び方は edc_subject_item_value（p_complete_only = false）と同じで、全症例をまとめて引く
    SELECT DISTINCT ON (refs.ref, ei.subject_id) refs.ref, ei.subject_id,
           CASE WHEN d.value_date_lo = d.value_date_hi THEN d.value_date_lo END AS value_date
      FROM refs
     CROSS JOIN LATERAL (SELECT i.form_instance_id, i.row_no, i.value_date_lo, i.value_date_hi FROM item_data i   -- OFFSET 0: 項目の索引で先に絞る
                          WHERE i.study_id = p_study_id AND i.item_oid = refs.item_oid
                            AND i.state = 'value' AND i.value IS NOT NULL OFFSET 0) d
      JOIN form_instances fi ON fi.study_id = p_study_id AND fi.id = d.form_instance_id AND fi.form_oid = refs.form_oid
      JOIN event_instances ei ON ei.study_id = p_study_id AND ei.id = fi.event_instance_id
     ORDER BY refs.ref, ei.subject_id, ei.id DESC, d.row_no
  ), due AS (
    -- 予定の Visit（scheduled・ウィンドウあり・使用終了でない）の n 回目の窓の終わり。Day 1 はその Visit の起点（window.anchor:
    -- 割付日・登録日・日付の項目の値（一時保存の値も）。DS-05 7.2）。起点の日がない症例は数えない
    SELECT su.study_site_id, su.id AS subject_id, ev.event_oid, r.n, su.ended_on,
           (ev.w ->> 'target_day')::integer + (r.n - 1) * coalesce((ev.w ->> 'interval_days')::integer, 0)
             + coalesce((ev.w ->> 'plus')::integer, 0) AS end_day,
           a.day1
      FROM su
      JOIN ev ON ev.type = 'scheduled' AND ev.w IS NOT NULL AND NOT ev.retired
      LEFT JOIN anc ON anc.ref = ev.w ->> 'anchor' AND anc.subject_id = su.id
     CROSS JOIN LATERAL (SELECT CASE WHEN ev.w ->> 'anchor' ~ '^SYS\.RANDDT[2-5]$'   -- 2 段目からの割付日（決定 23）
                                  THEN (su.rand_dates ->> substr(ev.w ->> 'anchor', 11))::date
                                  ELSE CASE ev.w ->> 'anchor'
                                  WHEN 'SYS.RANDDT' THEN su.randomized_on
                                  WHEN 'SYS.ENRLDT' THEN su.enrolled_on
                                  ELSE anc.value_date
                                END END AS day1) a
     CROSS JOIN LATERAL generate_series(1,
                          CASE WHEN ev.rep AND ev.w ? 'interval_days'
                               THEN least(coalesce(ev.maxr, 1000),
                                          greatest(1, (v_today - a.day1 - (ev.w ->> 'target_day')::integer) / (ev.w ->> 'interval_days')::integer + 2))
                               ELSE 1 END) r(n)
     WHERE a.day1 IS NOT NULL AND su.status NOT IN ('screening', 'screen_failed')
  ), overdue AS (
    SELECT x.study_site_id, count(*)::integer AS n
      FROM (SELECT due.*, CASE WHEN due.end_day >= 1 THEN due.day1 + due.end_day - 1 ELSE due.day1 + due.end_day END AS end_date FROM due) x
     WHERE x.end_date < v_today AND (x.ended_on IS NULL OR x.ended_on >= x.end_date)
       AND NOT EXISTS (SELECT 1 FROM event_instances ei
                        WHERE ei.study_id = p_study_id AND ei.subject_id = x.subject_id AND ei.event_oid = x.event_oid AND ei.repeat_no = x.n)
     GROUP BY x.study_site_id
  ), dp AS (
    SELECT fc.study_site_id, sum(fc.n)::bigint AS n FROM fc GROUP BY fc.study_site_id
  ), q AS (
    SELECT s.study_site_id, count(*)::integer AS n, count(qa.first_answer)::integer AS answered,
           round((percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM qa.first_answer - qq.raised_at) / 86400))::numeric, 1) AS med
      FROM queries qq
      JOIN subjects s ON s.study_id = qq.study_id AND s.id = qq.subject_id
     CROSS JOIN LATERAL (SELECT min(m.created_at) AS first_answer FROM query_messages m
                          WHERE m.study_id = qq.study_id AND m.query_id = qq.id AND m.kind = 'answer') qa
     WHERE qq.study_id = p_study_id AND qq.close_kind IS DISTINCT FROM 'cancelled'
     GROUP BY s.study_site_id
  ), dv AS (
    SELECT s.study_site_id, count(*)::integer AS n
      FROM deviations d JOIN subjects s ON s.study_id = d.study_id AND s.id = d.subject_id
     WHERE d.study_id = p_study_id GROUP BY s.study_site_id
  ), sc AS (
    SELECT su.study_site_id, count(*)::integer AS n FROM su GROUP BY su.study_site_id
  )
  SELECT ss.id, ss.site_code, coalesce(sc.n, 0), coalesce(miss.expected, 0), coalesce(miss.missing, 0),
         round(miss.missing::numeric / nullif(miss.expected, 0), 3),
         coalesce(dp.n, 0), coalesce(q.n, 0), round(100.0 * coalesce(q.n, 0) / nullif(dp.n, 0), 2),
         coalesce(q.answered, 0), q.med, coalesce(dv.n, 0), coalesce(overdue.n, 0)
    FROM study_sites ss
    LEFT JOIN sc ON sc.study_site_id = ss.id
    LEFT JOIN miss ON miss.study_site_id = ss.id
    LEFT JOIN dp ON dp.study_site_id = ss.id
    LEFT JOIN q ON q.study_site_id = ss.id
    LEFT JOIN dv ON dv.study_site_id = ss.id
    LEFT JOIN overdue ON overdue.study_site_id = ss.id
   WHERE ss.study_id = p_study_id
   ORDER BY ss.site_code;
END $$;

-- 施設ごとの行（sites。kri_site_stats の行の配列）と試験の中央値（median）を、1 回の集計から返す（画面・CSV・MCP が使う。DS-14 11.1）。
-- 中央値は、症例のいる施設の値の中央値（値のない施設は除く）。MCP の kri_get の study_median
CREATE FUNCTION kri_study_report(p_study_id bigint, p_today date DEFAULT NULL, p_grace_days integer DEFAULT 7)
RETURNS TABLE (sites jsonb, median jsonb)
LANGUAGE sql STABLE AS $$
  WITH st AS MATERIALIZED (SELECT * FROM kri_site_stats(p_study_id, p_today, p_grace_days))
  SELECT (SELECT coalesce(jsonb_agg(to_jsonb(st) ORDER BY st.site_code), '[]') FROM st),
         jsonb_strip_nulls(jsonb_build_object(
           'missing_form_rate', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY k.missing_form_rate))::numeric, 3),
           'queries_per_100', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY k.queries_per_100))::numeric, 2),
           'median_answer_days', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY k.median_answer_days))::numeric, 1),
           'deviations', percentile_cont(0.5) WITHIN GROUP (ORDER BY k.deviations),
           'overdue_visits', percentile_cont(0.5) WITHIN GROUP (ORDER BY k.overdue_visits)))
    FROM st k
   WHERE k.subjects > 0
$$;

-- 中央値だけ
CREATE FUNCTION kri_study_median(p_study_id bigint, p_today date DEFAULT NULL, p_grace_days integer DEFAULT 7) RETURNS jsonb
LANGUAGE sql STABLE AS $$ SELECT r.median FROM kri_study_report(p_study_id, p_today, p_grace_days) r $$;

-- ---------------------------------------------------------------------
-- 8. 割付群の出力（非盲検。unblinded スキーマ。edc_unblinded にだけ与える。7.5）
-- ---------------------------------------------------------------------
CREATE FUNCTION unblinded.export_request_assignments(p_study_id bigint, p_number text, p_formats text[], p_options jsonb DEFAULT '{}')
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  PERFORM edc_export_context(p_study_id, 'export_request_assignments', ARRAY['web']);
  IF p_study_id = 0 THEN
    RAISE EXCEPTION 'EXPORT_KIND: 割付群は試験ごとに出力します' USING ERRCODE = 'check_violation';
  END IF;
  RETURN edc_export_insert(p_study_id, p_number, 'rand_assignments', p_formats, p_options, false);
END $$;

CREATE FUNCTION unblinded.export_download_assignments(p_job_id bigint, p_file text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id;
  IF NOT FOUND OR NOT j.unblinded THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 割付群の出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_download_assignments', ARRAY['web']);
  RETURN edc_export_do_download(j, p_file);
END $$;

CREATE FUNCTION unblinded.export_password_assignments(p_job_id bigint) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  j export_jobs;
BEGIN
  SELECT * INTO j FROM export_jobs x WHERE x.id = p_job_id;
  IF NOT FOUND OR NOT j.unblinded THEN
    RAISE EXCEPTION 'EXPORT_NOT_FOUND: 割付群の出力 % がありません', p_job_id USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edc_export_context(j.study_id, 'export_password_assignments', ARRAY['web']);
  RETURN edc_export_do_password(j);
END $$;

-- 割付の行（ワーカーが edc_unblinded で読む）。層と水準は本当の値。再割付（決定 23）は段ごとに 1 行
CREATE FUNCTION unblinded.export_assignment_rows(p_job_id bigint)
RETURNS TABLE (site_code text, subject_no text, allocation_no text, allocated_on date, stratum text, levels text[], arm text,
               rand_id text, cohort text, stage integer)
LANGUAGE plpgsql STABLE AS $$
#variable_conflict use_column
DECLARE
  j export_jobs := edc_export_running(p_job_id, ARRAY['rand_assignments']);
BEGIN
  RETURN QUERY
  SELECT ss.site_code, s.subject_no, a.allocation_no, a.allocated_on, x.stratum, x.levels, x.arm, a.rand_id, a.cohort ->> 'value', a.stage
    FROM allocations a
    JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
    JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
   WHERE a.study_id = j.study_id
   ORDER BY a.seq;
END $$;

-- ---------------------------------------------------------------------
-- 9. RLS（試験ごと。全体 0 は全体の読み取りの文脈）
-- ---------------------------------------------------------------------
ALTER TABLE export_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE export_jobs FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON export_jobs
  USING (study_id = ANY (edc_current_study_ids()) OR (study_id = 0 AND edc_global_read()))
  WITH CHECK (study_id = ANY (edc_current_study_ids()) OR (study_id = 0 AND edc_global_read()));

-- ---------------------------------------------------------------------
-- 10. 権限。書くのは関数だけ。所有者の権限で書く部品（edc_export_insert・edc_export_do_download・edc_export_do_password）は与えない。
--     呼び出し元の権限で読む部品（edc_audit_rows など）は与える（アプリは audit_events・access_logs を RLS の下で読めるため、
--     読み取りを広げない。画面が audit_search を通ることはアプリの規則と RSpec で守る。DS-12 8.3）
-- ---------------------------------------------------------------------
GRANT SELECT ON export_jobs TO edc_app, edc_unblinded;
GRANT EXECUTE ON FUNCTION edc_export_text(jsonb, text), edc_export_bytes(text, text), edc_export_reserved_names(),
                          edc_export_format_name(text), edc_export_items(jsonb), export_datasets(jsonb), export_columns(jsonb, text),
                          export_request(bigint, text, text, text[], jsonb, boolean), export_start(bigint),
                          export_finish(bigint, jsonb, text, jsonb, text), export_record_complete(bigint), export_fail(bigint, text),
                          export_download(bigint, text), export_password(bigint), export_passwords_purge(),
                          export_subject_rows(bigint), export_key_open_rows(bigint), export_item_rows(bigint, text), export_audit_rows(bigint),
                          export_access_log_rows(bigint), export_query_rows(bigint), export_deviation_rows(bigint),
                          export_signature_rows(bigint), audit_search(bigint, jsonb, bigint, integer, boolean),
                          access_log_search(bigint, jsonb, bigint, integer, boolean),
                          kri_site_stats(bigint, date, integer), kri_study_median(bigint, date, integer),
                          kri_study_report(bigint, date, integer) TO edc_app;
GRANT EXECUTE ON FUNCTION export_start(bigint), export_finish(bigint, jsonb, text, jsonb, text), export_record_complete(bigint),
                          export_fail(bigint, text),
                          edc_export_running(bigint, text[]),
                          unblinded.export_request_assignments(bigint, text, text[], jsonb),
                          unblinded.export_download_assignments(bigint, text), unblinded.export_password_assignments(bigint),
                          unblinded.export_assignment_rows(bigint) TO edc_unblinded;
-- 行の関数は呼び出し元の権限で読む（edc_export_running は所有者の権限で依頼を確かめる）
GRANT EXECUTE ON FUNCTION edc_export_running(bigint, text[]), edc_audit_rows(bigint, jsonb, jsonb, text, bigint, integer, boolean),
                          edc_audit_base(bigint, jsonb, bigint, bigint),
                          edc_access_rows(bigint, jsonb, bigint, integer, boolean), edc_access_base(bigint, jsonb, bigint, bigint),
                          edc_audit_access(bigint, text, jsonb, text, integer),
                          edc_export_context(bigint, text, text[]), edc_export_options_check(text, jsonb),
                          edc_data_subject_rows(bigint, bigint, bigint[]),
                          edc_data_item_rows(bigint, bigint, bigint[], boolean, boolean, text),
                          edc_query_rows(bigint, bigint[]), edc_signature_rows(bigint, bigint[]) TO edc_app;
-- edc_data_key_open_rows（群を読む）は与えない。所有者の権限の関数（export_key_open_rows・archive_data_key_open_rows）だけが呼ぶ

COMMIT;
RESET ROLE;
