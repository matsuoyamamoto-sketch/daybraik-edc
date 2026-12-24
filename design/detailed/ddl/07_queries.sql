-- =====================================================================
-- 07_queries.sql  クエリ（DS-07）: クエリ・やりとり・AI の下書き・逸脱
--
-- 実行: 06_edit_checks.sql の後に、edc_migrator で接続し SET ROLE edc_owner の下で。
-- 対象: PostgreSQL 17
-- 操作（回答・再質問・クローズ・取り消し）は query_messages への追記で行い、
-- クエリの状態はそのトリガ（所有者の権限で動く）が更新する。アプリに queries の UPDATE 権限はない（DS-07 決定 5）。
-- 記録者・日時・経路はトリガがセッションの文脈（DS-01 4.2 の app.*）から入れる。
-- エラーの SQLSTATE: 23514 = 規則違反（INVALID_INPUT）、23505 = 一意の重複、
--                    42501 = 権限（PERMISSION_DENIED）、55000 = 状態が合わない（STATE_CONFLICT）
-- =====================================================================
\set ON_ERROR_STOP on
SET ROLE edc_owner;
SET client_min_messages = warning;
BEGIN;

-- ---------------------------------------------------------------------
-- 0. 共通の関数
-- ---------------------------------------------------------------------
-- 日本語・英語の組（{"ja": …, "en": …}、どちらか一方でよい。DS-07 決定 10）
CREATE FUNCTION edc_localized_ok(p jsonb, p_max integer) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN jsonb_typeof(p) = 'object' AND (p ? 'ja' OR p ? 'en') THEN
           NOT EXISTS (SELECT 1 FROM jsonb_each(p) e
                        WHERE e.key NOT IN ('ja', 'en') OR jsonb_typeof(e.value) <> 'string'
                           OR char_length(btrim(e.value #>> '{}')) NOT BETWEEN 1 AND p_max)
         ELSE false END
$$;

-- 下書きの根拠の版の形: [{"fi": フォームの記録, "g": 項目グループ, "r": 行, "i": 項目, "v": 値の版（値がなければ 0）}]
CREATE FUNCTION edc_evidence_refs_ok(p jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN jsonb_typeof(p) = 'array' THEN
           NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p) e
                        WHERE jsonb_typeof(e) <> 'object'
                           OR jsonb_typeof(e -> 'fi') IS DISTINCT FROM 'number'
                           OR jsonb_typeof(e -> 'r') IS DISTINCT FROM 'number'
                           OR jsonb_typeof(e -> 'v') IS DISTINCT FROM 'number'
                           OR coalesce(e ->> 'g', '') !~ '^[A-Z][A-Z0-9_]{0,19}$'
                           OR coalesce(e ->> 'i', '') !~ '^[A-Z][A-Z0-9_]{0,31}$'
                           OR (e ->> 'fi') !~ '^[1-9][0-9]{0,17}$' OR (e ->> 'r') !~ '^[1-9][0-9]{0,8}$'
                           OR (e ->> 'v') !~ '^[0-9]{1,9}$')
         ELSE false END
$$;

-- 根拠の値の版が今も同じか（DS-07 決定 3、7）。行が削除されていれば「変わった」とする
CREATE FUNCTION edc_evidence_unchanged(p_study_id bigint, p_refs jsonb) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN edc_evidence_refs_ok(p_refs) THEN
           NOT EXISTS (
             SELECT 1 FROM jsonb_array_elements(p_refs) e
               LEFT JOIN item_group_rows ro
                      ON ro.study_id = p_study_id AND ro.form_instance_id = (e ->> 'fi')::bigint
                     AND ro.group_oid = e ->> 'g' AND ro.row_no = (e ->> 'r')::integer
               LEFT JOIN item_data d
                      ON d.study_id = p_study_id AND d.form_instance_id = (e ->> 'fi')::bigint
                     AND d.group_oid = e ->> 'g' AND d.row_no = (e ->> 'r')::integer AND d.item_oid = e ->> 'i'
              WHERE coalesce(d.version, 0) <> (e ->> 'v')::integer OR ro.removed_at IS NOT NULL)
         ELSE false END
$$;

-- クエリ・下書きの対象（DS-07 4.2）。項目がその版の項目グループにあり、行があることを確かめ、症例・施設をたどる。
-- entry_status は、行ごとに入力完了にするフォームの行ではその行の状態（DS-05 決定 12。システムクエリは入力完了の行にだけ出す）
CREATE FUNCTION edc_query_target(p_study_id bigint, p_version_id bigint, p_form_instance_id bigint,
                                 p_group_oid text, p_row_no integer, p_item_oid text)
RETURNS TABLE (subject_id bigint, event_instance_id bigint, event_oid text, form_oid text, study_site_id bigint,
               entry_status text, data_use text, row_removed boolean)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  g        jsonb;
  v_status text;
BEGIN
  SELECT ei.subject_id, fi.event_instance_id, ei.event_oid, fi.form_oid, s.study_site_id, fi.entry_status, s.withdrawal_data_use
    INTO subject_id, event_instance_id, event_oid, form_oid, study_site_id, entry_status, data_use
    FROM form_instances fi
    JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
    JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
   WHERE fi.study_id = p_study_id AND fi.id = p_form_instance_id;                    -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'フォーム % は現在の試験スコープにありません', p_form_instance_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  g := edc_item_group_def(p_version_id, form_oid, p_item_oid);
  IF g IS NULL OR g ->> 'oid' IS DISTINCT FROM p_group_oid THEN
    RAISE EXCEPTION '項目 %.% は項目グループ % にありません', form_oid, p_item_oid, p_group_oid USING ERRCODE = 'check_violation';
  END IF;
  SELECT r.removed_at IS NOT NULL, r.entry_status INTO row_removed, v_status FROM item_group_rows r
   WHERE r.study_id = p_study_id AND r.form_instance_id = p_form_instance_id
     AND r.group_oid = p_group_oid AND r.row_no = p_row_no;
  IF NOT FOUND THEN
    RAISE EXCEPTION '行 % はありません', p_row_no USING ERRCODE = 'check_violation';
  END IF;
  entry_status := coalesce(v_status, entry_status);
  RETURN NEXT;
END $$;

-- ---------------------------------------------------------------------
-- 1. AI の下書き（DS-07 7 章）
-- ---------------------------------------------------------------------
CREATE TABLE query_drafts (
  id                bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id          bigint NOT NULL REFERENCES studies (id),
  number            text NOT NULL,                        -- qdr_ + ULID（アプリが付ける）
  mcp_plan_id       text NOT NULL,                        -- トリガが文脈（app.mcp_plan_id）から入れる
  subject_id        bigint NOT NULL,                      -- トリガがフォームの記録から入れる
  event_instance_id bigint NOT NULL,                      -- 同上
  form_instance_id  bigint NOT NULL,
  group_oid         text NOT NULL,
  row_no            integer NOT NULL,
  item_oid          text NOT NULL,
  text              jsonb NOT NULL,                       -- 施設向けの文面の案（日本語・英語）
  reason            text NOT NULL,                        -- DM 向けの判断理由
  evidence          jsonb NOT NULL,                       -- 根拠（AI が読んだ点と値。MCP の入力のまま）
  evidence_versions jsonb NOT NULL,                       -- 根拠の値の版（サーバが記録。DS-07 決定 7）
  related_check     text,
  priority          text NOT NULL DEFAULT 'normal',
  status            text NOT NULL DEFAULT 'pending',
  created_by        bigint NOT NULL REFERENCES users (id),
  created_at        timestamptz NOT NULL DEFAULT now(),
  request_id        text NOT NULL,
  decided_by        bigint REFERENCES users (id),
  decided_at        timestamptz,
  reject_reason     text,
  expire_reason     text,
  CONSTRAINT qd_number_unique UNIQUE (number),
  CONSTRAINT qd_id_study UNIQUE (study_id, id),
  CONSTRAINT qd_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT qd_event_fk FOREIGN KEY (study_id, event_instance_id) REFERENCES event_instances (study_id, id),
  CONSTRAINT qd_form_fk FOREIGN KEY (study_id, form_instance_id) REFERENCES form_instances (study_id, id),
  CONSTRAINT qd_number CHECK (number ~ '^qdr_[0-9A-Z]{26}$'),
  CONSTRAINT qd_plan CHECK (mcp_plan_id ~ '^pln_[0-9A-Z]{26}$'),
  CONSTRAINT qd_target CHECK (group_oid ~ '^[A-Z][A-Z0-9_]{0,19}$' AND item_oid ~ '^[A-Z][A-Z0-9_]{0,31}$' AND row_no >= 1),
  CONSTRAINT qd_related CHECK (related_check IS NULL OR related_check ~ '^EC\.[A-Z0-9_]+\.[0-9]{3}$'),
  CONSTRAINT qd_text CHECK (edc_localized_ok(text, 2000)),
  CONSTRAINT qd_reason CHECK (char_length(btrim(reason)) BETWEEN 10 AND 2000),
  CONSTRAINT qd_evidence CHECK (CASE WHEN jsonb_typeof(evidence) = 'array' AND edc_evidence_refs_ok(evidence_versions)
                                     THEN jsonb_array_length(evidence) BETWEEN 1 AND 20
                                          AND jsonb_array_length(evidence_versions) = jsonb_array_length(evidence)
                                     ELSE false END),
  CONSTRAINT qd_priority CHECK (priority IN ('high', 'normal', 'low')),
  CONSTRAINT qd_status CHECK (status IN ('pending', 'approved', 'edited_approved', 'rejected', 'expired')),
  CONSTRAINT qd_decided CHECK ((status = 'pending') = (decided_at IS NULL) AND (decided_at IS NULL) = (decided_by IS NULL)),
  CONSTRAINT qd_reject CHECK ((status = 'rejected') = (reject_reason IS NOT NULL)
                              AND coalesce(char_length(btrim(reject_reason)), 2) BETWEEN 2 AND 2000),
  CONSTRAINT qd_expire CHECK ((status = 'expired') = (expire_reason IS NOT NULL)
                              AND coalesce(expire_reason IN ('evidence_changed', 'target_not_found', 'site_closed'), true))
);
CREATE INDEX query_drafts_pending ON query_drafts (study_id, created_at) WHERE status = 'pending';
CREATE INDEX query_drafts_subject ON query_drafts (study_id, subject_id);
COMMENT ON TABLE query_drafts IS 'AI のクエリ下書き。作成は MCP だけ。承認はクエリの発行（origin = ai_draft）でだけ行う';

CREATE FUNCTION query_drafts_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  t        record;
  v_status text;
  v_true   boolean;
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.created_by := edc_current_user_id();
    NEW.created_at := now();
    NEW.request_id := edc_ctx('request_id');
    NEW.mcp_plan_id := edc_ctx('mcp_plan_id');
    NEW.decided_by := NULL;
    NEW.decided_at := NULL;
    IF NEW.study_id IS NULL OR NOT (NEW.study_id = ANY (edc_current_study_ids())) THEN
      RAISE EXCEPTION 'query_drafts: 試験 % は現在の試験スコープにありません', NEW.study_id USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF edc_ctx('channel') IS DISTINCT FROM 'mcp' OR NEW.mcp_plan_id IS NULL THEN
      RAISE EXCEPTION 'query_drafts: 下書きは MCP の plan からだけ作れます（URS-QRY-003）' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT edc_has_study_permission(NEW.study_id, 'query.draft') THEN
      RAISE EXCEPTION 'query_drafts: 下書きの作成には query.draft が要ります' USING ERRCODE = 'insufficient_privilege';
    END IF;
    SELECT st.status INTO v_status FROM studies st WHERE st.id = NEW.study_id;
    IF v_status IN ('closed', 'archived') THEN
      RAISE EXCEPTION 'query_drafts: 試験の状態が % のため下書きを作れません', v_status USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    IF NEW.status <> 'pending' OR NEW.reject_reason IS NOT NULL OR NEW.expire_reason IS NOT NULL THEN
      RAISE EXCEPTION 'query_drafts: 下書きは承認待ち（pending）で作ります' USING ERRCODE = 'check_violation';
    END IF;
    SELECT * INTO t FROM edc_query_target(NEW.study_id, edc_study_version_id(NEW.study_id), NEW.form_instance_id,
                                          NEW.group_oid, NEW.row_no, NEW.item_oid);
    IF t.row_removed THEN
      RAISE EXCEPTION 'query_drafts: 削除した行には下書きを作れません' USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    IF t.data_use = 'exclude' THEN
      RAISE EXCEPTION 'query_drafts: 同意撤回でデータを使わない症例です（DS-05）' USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.subject_id := t.subject_id;
    NEW.event_instance_id := t.event_instance_id;
    IF NOT edc_evidence_unchanged(NEW.study_id, NEW.evidence_versions) THEN
      RAISE EXCEPTION 'query_drafts: 根拠の値の版が今の版と違います' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE: 承認待ちから一度だけ決定する
  IF OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'query_drafts: 決定済み（%）の下書きは変えられません', OLD.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NEW.status = 'pending' THEN
    RAISE EXCEPTION 'query_drafts: 下書きの決定（承認・却下・期限切れ）を指定してください' USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.status IN ('approved', 'edited_approved') THEN
    -- 承認はクエリの発行（queries_after_insert、所有者の権限）からだけ
    IF current_user <> 'edc_owner' THEN
      RAISE EXCEPTION 'query_drafts: 承認はクエリの発行で行います' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NEW.status = 'rejected' THEN
    IF edc_ctx('channel') IS DISTINCT FROM 'web' THEN
      RAISE EXCEPTION 'query_drafts: 却下は画面で人が行います' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT edc_has_study_permission(NEW.study_id, 'query.approve_draft') THEN
      RAISE EXCEPTION 'query_drafts: 却下には query.approve_draft が要ります' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NEW.status = 'expired' THEN
    IF coalesce(edc_ctx('channel'), '') NOT IN ('web', 'system') THEN
      RAISE EXCEPTION 'query_drafts: 期限切れは画面かシステムが行います' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF edc_ctx('channel') = 'web' AND NOT edc_has_study_permission(NEW.study_id, 'query.approve_draft') THEN
      RAISE EXCEPTION 'query_drafts: 期限切れには query.approve_draft が要ります' USING ERRCODE = 'insufficient_privilege';
    END IF;
    -- 理由が本当であること（DS-07 7.2）。PL/pgSQL の IF は最初の THEN で式が切れるため、CASE は先に変数へ入れる
    v_true := CASE NEW.expire_reason
             WHEN 'evidence_changed' THEN NOT edc_evidence_unchanged(NEW.study_id, NEW.evidence_versions)
             WHEN 'target_not_found' THEN EXISTS (SELECT 1 FROM item_group_rows r
                                                   WHERE r.study_id = NEW.study_id AND r.form_instance_id = NEW.form_instance_id
                                                     AND r.group_oid = NEW.group_oid AND r.row_no = NEW.row_no
                                                     AND r.removed_at IS NOT NULL)
             WHEN 'site_closed' THEN EXISTS (SELECT 1 FROM subjects s JOIN study_sites ss ON ss.id = s.study_site_id
                                              WHERE s.study_id = NEW.study_id AND s.id = NEW.subject_id AND ss.status = 'closed')
             ELSE true END;
    IF NOT v_true THEN
      RAISE EXCEPTION 'query_drafts: 期限切れの理由（%）に当たりません', NEW.expire_reason USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  NEW.decided_by := edc_current_user_id();
  NEW.decided_at := now();
  RETURN NEW;
END $$;

CREATE FUNCTION query_drafts_after_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_event text;
  v_form  text;
BEGIN
  SELECT ei.event_oid, fi.form_oid INTO v_event, v_form
    FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = NEW.study_id AND fi.id = NEW.form_instance_id;
  PERFORM audit_append(NEW.study_id, jsonb_build_array(jsonb_build_object(
    'action',      'query_draft.' || CASE WHEN TG_OP = 'INSERT' THEN 'create' ELSE NEW.status END,
    'target_type', 'query_draft',
    'target_id',   NEW.id,
    'target_ref',  NEW.number,
    'subject_id',  NEW.subject_id,
    'event_oid',   v_event,
    'form_oid',    v_form,
    'item_oid',    NEW.item_oid,
    'row_no',      NEW.row_no,
    'new_value',   CASE WHEN TG_OP = 'INSERT'
                        THEN jsonb_build_object('text', NEW.text, 'reason', NEW.reason, 'related_check', NEW.related_check,
                                                'priority', NEW.priority, 'evidence', jsonb_array_length(NEW.evidence))
                        ELSE jsonb_build_object('status', NEW.status, 'reject_reason', NEW.reject_reason,
                                                'expire_reason', NEW.expire_reason) END,
    'reason',      coalesce(NEW.reject_reason, NEW.expire_reason))));
  RETURN NULL;
END $$;

CREATE TRIGGER query_drafts_before_write BEFORE INSERT OR UPDATE ON query_drafts
  FOR EACH ROW EXECUTE FUNCTION query_drafts_before_write();
CREATE TRIGGER query_drafts_after_write AFTER INSERT OR UPDATE ON query_drafts
  FOR EACH ROW EXECUTE FUNCTION query_drafts_after_write();
CREATE TRIGGER query_drafts_no_delete BEFORE DELETE ON query_drafts
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER query_drafts_no_truncate BEFORE TRUNCATE ON query_drafts
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 2. クエリ（DS-07 4 章、5 章）。試験ごとのパーティション
-- ---------------------------------------------------------------------
CREATE SEQUENCE queries_id_seq AS bigint;
CREATE TABLE queries (
  study_id          bigint NOT NULL,
  id                bigint NOT NULL DEFAULT nextval('queries_id_seq'),
  number            text NOT NULL,                        -- qry_ + ULID（アプリが付ける）
  origin            text NOT NULL,
  status            text NOT NULL DEFAULT 'open',
  subject_id        bigint NOT NULL,                      -- トリガがフォームの記録から入れる
  event_instance_id bigint NOT NULL,                      -- 同上
  form_instance_id  bigint NOT NULL,
  group_oid         text NOT NULL,
  row_no            integer NOT NULL,
  item_oid          text NOT NULL,
  check_oid         text,
  check_result_id   bigint,                               -- システムクエリの評価単位（DS-06）
  study_version_id  bigint NOT NULL,
  text              jsonb NOT NULL,                       -- 文面（日本語・英語。DS-07 決定 10）
  approved_draft_id bigint,                               -- AI 下書き由来の元の下書き
  raised_by         bigint NOT NULL REFERENCES users (id),
  raised_at         timestamptz NOT NULL DEFAULT now(),
  channel           text NOT NULL,
  request_id        text NOT NULL,
  answer_count      integer NOT NULL DEFAULT 0,
  answered_at       timestamptz,                          -- 最後の回答
  reopen_count      integer NOT NULL DEFAULT 0,
  closed_by         bigint REFERENCES users (id),
  closed_at         timestamptz,
  close_kind        text,
  PRIMARY KEY (study_id, id),
  CONSTRAINT q_number_unique UNIQUE (study_id, number),
  CONSTRAINT q_draft_once UNIQUE (study_id, approved_draft_id),
  CONSTRAINT q_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT q_event_fk FOREIGN KEY (study_id, event_instance_id) REFERENCES event_instances (study_id, id),
  CONSTRAINT q_form_fk FOREIGN KEY (study_id, form_instance_id) REFERENCES form_instances (study_id, id),
  CONSTRAINT q_version_fk FOREIGN KEY (study_id, study_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT q_result_fk FOREIGN KEY (study_id, check_result_id) REFERENCES check_results (study_id, id),
  CONSTRAINT q_draft_fk FOREIGN KEY (study_id, approved_draft_id) REFERENCES query_drafts (study_id, id),
  CONSTRAINT q_number CHECK (number ~ '^qry_[0-9A-Z]{26}$'),
  CONSTRAINT q_origin CHECK (origin IN ('system', 'dm', 'monitor', 'ai_draft')),
  CONSTRAINT q_status CHECK (status IN ('open', 'answered', 'closed', 'cancelled')),
  CONSTRAINT q_target CHECK (group_oid ~ '^[A-Z][A-Z0-9_]{0,19}$' AND item_oid ~ '^[A-Z][A-Z0-9_]{0,31}$' AND row_no >= 1),
  CONSTRAINT q_check_oid CHECK (check_oid IS NULL OR check_oid ~ '^EC\.[A-Z0-9_]+\.[0-9]{3}$'),
  CONSTRAINT q_system CHECK ((origin = 'system') = (check_result_id IS NOT NULL) AND (origin <> 'system' OR check_oid IS NOT NULL)),
  CONSTRAINT q_ai CHECK ((origin = 'ai_draft') = (approved_draft_id IS NOT NULL)),
  CONSTRAINT q_text CHECK (edc_localized_ok(text, 2000)),
  CONSTRAINT q_channel CHECK (channel IN ('web', 'mcp', 'system')),
  CONSTRAINT q_answers CHECK (answer_count >= 0 AND reopen_count >= 0 AND reopen_count <= answer_count
                              AND (answer_count = 0) = (answered_at IS NULL)),
  CONSTRAINT q_closed CHECK ((status IN ('closed', 'cancelled')) = (closed_at IS NOT NULL)
                             AND (closed_at IS NULL) = (closed_by IS NULL) AND (closed_at IS NULL) = (close_kind IS NULL)),
  CONSTRAINT q_close_kind CHECK (close_kind IS NULL
                                 OR (close_kind IN ('auto', 'data_correct', 'resolved', 'cancelled')
                                     AND (status = 'cancelled') = (close_kind = 'cancelled')
                                     AND (origin = 'system' OR close_kind IN ('resolved', 'cancelled'))
                                     AND (origin <> 'system' OR close_kind <> 'cancelled')))
) PARTITION BY LIST (study_id);
-- 未解決のシステムクエリは評価単位ごとに 1 件まで（DS-06 6 章）
CREATE UNIQUE INDEX queries_one_open_system ON queries (study_id, check_result_id)
  WHERE status IN ('open', 'answered') AND check_result_id IS NOT NULL;
CREATE INDEX queries_subject ON queries (study_id, subject_id);
CREATE INDEX queries_form ON queries (study_id, form_instance_id);
CREATE INDEX queries_unresolved ON queries (study_id, status) WHERE status IN ('open', 'answered');

CREATE FUNCTION queries_before_insert() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  r        record;
  t        record;
  d        record;
  c        jsonb;
  v_status text;
  v_form   text;
BEGIN
  NEW.raised_by := edc_current_user_id();
  NEW.raised_at := now();
  NEW.channel := edc_ctx('channel');
  NEW.request_id := edc_ctx('request_id');
  NEW.status := 'open';
  NEW.answer_count := 0;
  NEW.answered_at := NULL;
  NEW.reopen_count := 0;
  NEW.closed_by := NULL;
  NEW.closed_at := NULL;
  NEW.close_kind := NULL;
  IF NEW.study_id IS NULL OR NOT (NEW.study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'queries: 試験 % は現在の試験スコープにありません', NEW.study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT st.status INTO v_status FROM studies st WHERE st.id = NEW.study_id;
  IF v_status IN ('closed', 'archived') THEN
    RAISE EXCEPTION 'queries: 試験の状態が % のためクエリを出せません', v_status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  IF NEW.origin = 'system' THEN
    -- システムクエリ: 対象・チェック・版は判定の記録とチェックの定義から入れる（DS-07 6 章）
    SELECT cr.form_instance_id, cr.row_no, cr.check_oid, cr.outcome, cr.refs_digest, cr.suppress_digest, cr.study_version_id
      INTO r FROM check_results cr WHERE cr.study_id = NEW.study_id AND cr.id = NEW.check_result_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'queries: 判定の記録 % がありません', NEW.check_result_id USING ERRCODE = 'check_violation';
    END IF;
    IF r.outcome <> 'fail' THEN
      RAISE EXCEPTION 'queries: システムクエリは fail の判定にだけ出せます（今は %）', r.outcome USING ERRCODE = 'check_violation';
    END IF;
    IF r.suppress_digest IS NOT DISTINCT FROM r.refs_digest THEN
      RAISE EXCEPTION 'queries: 「データは正しい」で閉じたときと参照値が同じため再発行しません（DS-06 決定 2）' USING ERRCODE = 'check_violation';
    END IF;
    c := edc_check_def(r.study_version_id, r.check_oid);
    v_form := split_part(c ->> 'target', '.', 1);
    NEW.form_instance_id := r.form_instance_id;
    NEW.row_no := r.row_no;
    NEW.check_oid := r.check_oid;
    NEW.study_version_id := r.study_version_id;
    NEW.item_oid := split_part(c ->> 'target', '.', 2);
    NEW.group_oid := edc_item_group_def(r.study_version_id, v_form, NEW.item_oid) ->> 'oid';
    NEW.approved_draft_id := NULL;
  ELSE
    IF NEW.channel IS DISTINCT FROM 'web' THEN
      RAISE EXCEPTION 'queries: クエリの発行は画面で人が行います（MCP は下書きまで。URS-QRY-003）' USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.study_version_id := edc_study_version_id(NEW.study_id);
    IF NEW.check_oid IS NOT NULL AND edc_check_def(NEW.study_version_id, NEW.check_oid) IS NULL THEN
      RAISE EXCEPTION 'queries: チェック % は最新の版にありません', NEW.check_oid USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  SELECT * INTO t FROM edc_query_target(NEW.study_id, NEW.study_version_id, NEW.form_instance_id,
                                        NEW.group_oid, NEW.row_no, NEW.item_oid);
  NEW.subject_id := t.subject_id;
  NEW.event_instance_id := t.event_instance_id;
  IF t.row_removed THEN
    RAISE EXCEPTION 'queries: 削除した行にはクエリを出せません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT study_site_allows(t.study_site_id, 'entry') THEN
    RAISE EXCEPTION 'queries: 施設の状態により、この症例にはクエリを出せません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  IF NEW.origin = 'system' THEN
    IF t.entry_status <> 'complete' THEN
      RAISE EXCEPTION 'queries: システムクエリは入力完了のフォーム（行ごとに入力完了にするフォームは入力完了の行）にだけ出します（DS-06 決定 1）' USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
  ELSIF NEW.origin IN ('dm', 'monitor') THEN
    IF NOT edc_has_site_permission(NEW.study_id, t.study_site_id, 'query.raise') THEN
      RAISE EXCEPTION 'queries: この施設のクエリの発行には query.raise が要ります' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NEW.origin = 'ai_draft' THEN
    -- 下書きの承認（DS-07 7.2、決定 3・8）
    IF NOT edc_has_study_permission(NEW.study_id, 'query.approve_draft') THEN
      RAISE EXCEPTION 'queries: 下書きの承認には query.approve_draft が要ります' USING ERRCODE = 'insufficient_privilege';
    END IF;
    SELECT qd.status, qd.form_instance_id, qd.group_oid, qd.row_no, qd.item_oid, qd.evidence_versions, qd.related_check
      INTO d FROM query_drafts qd WHERE qd.study_id = NEW.study_id AND qd.id = NEW.approved_draft_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'queries: 下書き % がありません', NEW.approved_draft_id USING ERRCODE = 'check_violation';
    END IF;
    IF d.status <> 'pending' THEN
      RAISE EXCEPTION 'queries: 決定済み（%）の下書きは承認できません', d.status USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    IF (NEW.form_instance_id, NEW.group_oid, NEW.row_no, NEW.item_oid) IS DISTINCT FROM (d.form_instance_id, d.group_oid, d.row_no, d.item_oid) THEN
      RAISE EXCEPTION 'queries: 下書きと対象が違います' USING ERRCODE = 'check_violation';
    END IF;
    IF NOT edc_evidence_unchanged(NEW.study_id, d.evidence_versions) THEN
      RAISE EXCEPTION 'queries: 根拠の値が変わったため承認できません（下書きを期限切れにしてください）'
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    NEW.check_oid := coalesce(NEW.check_oid, d.related_check);
  END IF;
  RETURN NEW;
END $$;

-- 監査証跡と、AI 下書きの決定（所有者の権限で動く。下書きの承認はここからだけ）
CREATE FUNCTION queries_after_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_event       text;
  v_form        text;
  v_draft_no    text;
  v_draft_text  jsonb;
  v_edited      boolean;
BEGIN
  IF NEW.origin = 'ai_draft' THEN
    SELECT qd.number, qd.text INTO v_draft_no, v_draft_text
      FROM query_drafts qd WHERE qd.study_id = NEW.study_id AND qd.id = NEW.approved_draft_id;
    v_edited := NEW.text IS DISTINCT FROM v_draft_text;
    UPDATE query_drafts SET status = CASE WHEN v_edited THEN 'edited_approved' ELSE 'approved' END
     WHERE study_id = NEW.study_id AND id = NEW.approved_draft_id;
  END IF;
  SELECT ei.event_oid, fi.form_oid INTO v_event, v_form
    FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = NEW.study_id AND fi.id = NEW.form_instance_id;
  PERFORM audit_append(NEW.study_id, jsonb_build_array(jsonb_build_object(
    'action',      'query.raise',
    'target_type', 'query',
    'target_id',   NEW.id,
    'target_ref',  NEW.number,
    'subject_id',  NEW.subject_id,
    'event_oid',   v_event,
    'form_oid',    v_form,
    'item_oid',    NEW.item_oid,
    'row_no',      NEW.row_no,
    'new_value',   jsonb_strip_nulls(jsonb_build_object('origin', NEW.origin, 'status', NEW.status, 'text', NEW.text,
                                                        'check_oid', NEW.check_oid, 'draft', v_draft_no, 'edited', v_edited)),
    'origin',      CASE WHEN NEW.origin = 'system' AND edc_ctx('origin') = 'human' THEN 'system' END)));
  RETURN NULL;
END $$;

-- 状態などの列はやりとりの追記（所有者の権限）からだけ変える
CREATE FUNCTION queries_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF current_user <> 'edc_owner' THEN
    RAISE EXCEPTION 'queries: クエリはやりとり（query_messages）の追記で操作します' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER queries_before_insert BEFORE INSERT ON queries
  FOR EACH ROW EXECUTE FUNCTION queries_before_insert();
CREATE TRIGGER queries_after_insert AFTER INSERT ON queries
  FOR EACH ROW EXECUTE FUNCTION queries_after_insert();
CREATE TRIGGER queries_before_update BEFORE UPDATE ON queries
  FOR EACH ROW EXECUTE FUNCTION queries_before_update();
CREATE TRIGGER queries_no_delete BEFORE DELETE ON queries
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER queries_no_truncate BEFORE TRUNCATE ON queries
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 3. 逸脱（DS-07 決定 9、6 章）。DB だけが書く。追記のみ
-- ---------------------------------------------------------------------
CREATE TABLE deviations (
  id                bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id          bigint NOT NULL,
  query_id          bigint NOT NULL,
  check_result_id   bigint NOT NULL,
  check_oid         text NOT NULL,
  subject_id        bigint NOT NULL,
  event_instance_id bigint NOT NULL,
  refs_digest       bytea NOT NULL,
  recorded_by       bigint NOT NULL REFERENCES users (id),
  recorded_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT dev_query_unique UNIQUE (study_id, query_id),
  CONSTRAINT dev_query_fk FOREIGN KEY (study_id, query_id) REFERENCES queries (study_id, id),
  CONSTRAINT dev_result_fk FOREIGN KEY (study_id, check_result_id) REFERENCES check_results (study_id, id),
  CONSTRAINT dev_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT dev_event_fk FOREIGN KEY (study_id, event_instance_id) REFERENCES event_instances (study_id, id)
);
CREATE INDEX deviations_subject ON deviations (study_id, subject_id);
COMMENT ON TABLE deviations IS '逸脱（deviation: true のチェックのシステムクエリを「データは正しい」で閉じたもの）。query_messages のトリガだけが書く';
CREATE TRIGGER deviations_no_update BEFORE UPDATE ON deviations
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER deviations_no_delete BEFORE DELETE ON deviations
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER deviations_no_truncate BEFORE TRUNCATE ON deviations
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 4. やりとり（DS-07 5 章）。追記のみ。追記に合わせて queries の状態を変える（所有者の権限で動く）
-- ---------------------------------------------------------------------
CREATE SEQUENCE query_messages_id_seq AS bigint;
CREATE TABLE query_messages (
  study_id   bigint NOT NULL,
  id         bigint NOT NULL DEFAULT nextval('query_messages_id_seq'),
  query_id   bigint NOT NULL,
  subject_id bigint NOT NULL,                             -- トリガがクエリから入れる
  kind       text NOT NULL,
  close_kind text,
  body       text NOT NULL,
  author_id  bigint NOT NULL REFERENCES users (id),
  created_at timestamptz NOT NULL DEFAULT now(),
  channel    text NOT NULL,
  request_id text NOT NULL,
  PRIMARY KEY (study_id, id),
  CONSTRAINT qm_query_fk FOREIGN KEY (study_id, query_id) REFERENCES queries (study_id, id),
  CONSTRAINT qm_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT qm_kind CHECK (kind IN ('answer', 'requery', 'close', 'cancel')),
  CONSTRAINT qm_close_kind CHECK ((kind = 'close') = (close_kind IS NOT NULL)
                                  AND coalesce(close_kind IN ('auto', 'data_correct', 'resolved'), true)),
  CONSTRAINT qm_body CHECK (char_length(btrim(body)) BETWEEN 2 AND 2000),
  CONSTRAINT qm_channel CHECK (channel IN ('web', 'mcp', 'system'))
) PARTITION BY LIST (study_id);
CREATE INDEX query_messages_query ON query_messages (study_id, query_id);

CREATE FUNCTION query_messages_before_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  q         record;
  v_outcome text;                                         -- システムクエリの評価単位の今の判定（手動クエリは null）
  v_refs    bytea;
  v_supp    bytea;
  v_ver     bigint;
  v_site    bigint;
  v_event   text;
  v_form    text;
  c         jsonb;
BEGIN
  NEW.author_id := edc_current_user_id();
  NEW.created_at := now();
  NEW.channel := edc_ctx('channel');
  NEW.request_id := edc_ctx('request_id');
  IF NEW.kind IS NULL OR NEW.kind NOT IN ('answer', 'requery', 'close', 'cancel') THEN
    RAISE EXCEPTION 'query_messages: 操作の種類 % はありません', NEW.kind USING ERRCODE = 'check_violation';
  END IF;
  SELECT qq.* INTO q FROM queries qq WHERE qq.study_id = NEW.study_id AND qq.id = NEW.query_id FOR UPDATE;   -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'query_messages: クエリ % は現在の試験スコープにありません', NEW.query_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  NEW.subject_id := q.subject_id;
  SELECT s.study_site_id INTO v_site FROM subjects s WHERE s.study_id = q.study_id AND s.id = q.subject_id;
  IF q.status IN ('closed', 'cancelled') THEN
    RAISE EXCEPTION 'query_messages: 閉じたクエリ（%）には書けません', q.status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF q.check_result_id IS NOT NULL THEN
    SELECT x.outcome, x.refs_digest, x.suppress_digest, x.study_version_id INTO v_outcome, v_refs, v_supp, v_ver
      FROM check_results x WHERE x.study_id = q.study_id AND x.id = q.check_result_id;
  END IF;

  IF NEW.kind = 'close' AND NEW.close_kind = 'auto' THEN
    -- 自動クローズ（システムクエリ。どの経路でもよい）
    IF q.origin <> 'system' THEN
      RAISE EXCEPTION 'query_messages: 手動クエリは自動では閉じません（DS-07 決定 2）' USING ERRCODE = 'check_violation';
    END IF;
    IF v_outcome NOT IN ('pass', 'void') THEN
      RAISE EXCEPTION 'query_messages: 判定が % のため自動では閉じません', v_outcome USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
  ELSE
    IF NEW.channel IS DISTINCT FROM 'web' THEN
      RAISE EXCEPTION 'query_messages: クエリの回答・確認は画面で人が行います' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.kind = 'answer' THEN
      IF q.status <> 'open' THEN
        RAISE EXCEPTION 'query_messages: 回答できるのは未解決（open）のクエリです（今は %）', q.status
          USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      IF NOT study_site_allows(v_site, 'entry') THEN
        RAISE EXCEPTION 'query_messages: 施設の状態により回答できません' USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      IF NOT edc_has_site_permission(q.study_id, v_site, 'query.answer') THEN
        RAISE EXCEPTION 'query_messages: この施設のクエリへの回答には query.answer が要ります' USING ERRCODE = 'insufficient_privilege';
      END IF;
    ELSE
      IF NOT edc_has_site_permission(q.study_id, v_site, 'query.raise') THEN
        RAISE EXCEPTION 'query_messages: 再質問・クローズ・取り消しには query.raise が要ります' USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NEW.kind = 'requery' AND q.status <> 'answered' THEN
        RAISE EXCEPTION 'query_messages: 再質問できるのは回答済み（answered）のクエリです' USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      IF NEW.kind = 'cancel' AND q.origin = 'system' THEN
        RAISE EXCEPTION 'query_messages: システムクエリは取り消せません' USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.close_kind = 'data_correct' THEN
        IF q.origin <> 'system' THEN
          RAISE EXCEPTION 'query_messages: 「データは正しい」はシステムクエリだけです' USING ERRCODE = 'check_violation';
        END IF;
        IF v_outcome <> 'fail' OR v_supp IS NULL OR v_supp <> v_refs THEN
          RAISE EXCEPTION 'query_messages: 判定の記録に今の指紋の抑止を付けてから閉じます（DS-06 6 章）'
            USING ERRCODE = 'object_not_in_prerequisite_state';
        END IF;
      ELSIF NEW.close_kind = 'resolved' AND q.origin = 'system' AND v_outcome <> 'skip' THEN
        RAISE EXCEPTION 'query_messages: 判定が % のシステムクエリは %', v_outcome,
          CASE WHEN v_outcome = 'fail' THEN '「データは正しい」で閉じます' ELSE '自動で閉じます' END
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  -- クエリの状態を変える
  UPDATE queries SET
    status       = CASE NEW.kind WHEN 'answer' THEN 'answered' WHEN 'requery' THEN 'open'
                                 WHEN 'close' THEN 'closed' ELSE 'cancelled' END,
    answer_count = answer_count + CASE WHEN NEW.kind = 'answer' THEN 1 ELSE 0 END,
    answered_at  = CASE WHEN NEW.kind = 'answer' THEN now() ELSE answered_at END,
    reopen_count = reopen_count + CASE WHEN NEW.kind = 'requery' THEN 1 ELSE 0 END,
    closed_by    = CASE WHEN NEW.kind IN ('close', 'cancel') THEN NEW.author_id END,
    closed_at    = CASE WHEN NEW.kind IN ('close', 'cancel') THEN now() END,
    close_kind   = CASE NEW.kind WHEN 'close' THEN NEW.close_kind WHEN 'cancel' THEN 'cancelled' END
   WHERE study_id = q.study_id AND id = q.id;

  -- 逸脱の記録（deviation: true のチェックを「データは正しい」で閉じたとき。DS-07 決定 9）
  IF NEW.close_kind = 'data_correct' THEN
    c := edc_check_def(v_ver, q.check_oid);
    IF coalesce((c ->> 'deviation')::boolean, false) THEN
      INSERT INTO deviations (study_id, query_id, check_result_id, check_oid, subject_id, event_instance_id, refs_digest, recorded_by)
      VALUES (q.study_id, q.id, q.check_result_id, q.check_oid, q.subject_id, q.event_instance_id, v_refs, NEW.author_id);
    END IF;
  END IF;

  SELECT ei.event_oid, fi.form_oid INTO v_event, v_form
    FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = q.study_id AND fi.id = q.form_instance_id;
  PERFORM audit_append(q.study_id, jsonb_build_array(jsonb_build_object(
    'action',      'query.' || NEW.kind,
    'target_type', 'query',
    'target_id',   q.id,
    'target_ref',  q.number,
    'subject_id',  q.subject_id,
    'event_oid',   v_event,
    'form_oid',    v_form,
    'item_oid',    q.item_oid,
    'row_no',      q.row_no,
    'old_value',   jsonb_build_object('status', q.status),
    'new_value',   jsonb_strip_nulls(jsonb_build_object('status', CASE NEW.kind WHEN 'answer' THEN 'answered' WHEN 'requery' THEN 'open'
                                                                    WHEN 'close' THEN 'closed' ELSE 'cancelled' END,
                                                        'close_kind', NEW.close_kind, 'body', NEW.body)),
    'reason',      CASE WHEN NEW.kind IN ('close', 'cancel') THEN NEW.body END,
    'origin',      CASE WHEN NEW.close_kind = 'auto' AND edc_ctx('origin') = 'human' THEN 'system' END)));
  RETURN NEW;
END $$;
CREATE TRIGGER query_messages_before_insert BEFORE INSERT ON query_messages
  FOR EACH ROW EXECUTE FUNCTION query_messages_before_insert();
CREATE TRIGGER query_messages_no_update BEFORE UPDATE ON query_messages
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER query_messages_no_delete BEFORE DELETE ON query_messages
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER query_messages_no_truncate BEFORE TRUNCATE ON query_messages
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

INSERT INTO edc_partitioned_tables (table_name, append_only) VALUES ('queries', false), ('query_messages', true);
SELECT edc_create_partitions_for_table('queries');
SELECT edc_create_partitions_for_table('query_messages');

-- テスト症例の削除で先に消す表（DS-05 7 章の登録。大きい順に消す）
INSERT INTO edc_subject_dependents (table_name, purge_order) VALUES
  ('query_drafts', 640), ('queries', 650), ('query_messages', 660), ('deviations', 670);

-- ---------------------------------------------------------------------
-- 5. 施設の終了は未解決のクエリが 0 件のときだけ（DS-04 4.1 で予告したトリガ）
-- ---------------------------------------------------------------------
CREATE FUNCTION study_sites_check_open_queries() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.status = 'closed' AND OLD.status IS DISTINCT FROM 'closed'
     AND EXISTS (SELECT 1 FROM queries q JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
                  WHERE q.study_id = NEW.study_id AND s.study_site_id = NEW.id AND q.status IN ('open', 'answered')) THEN
    RAISE EXCEPTION 'study_sites: 未解決のクエリがあるため施設を終了にできません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER study_sites_open_queries BEFORE UPDATE OF status ON study_sites
  FOR EACH ROW EXECUTE FUNCTION study_sites_check_open_queries();

-- ---------------------------------------------------------------------
-- 6. RLS
-- ---------------------------------------------------------------------
ALTER TABLE query_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE query_drafts FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON query_drafts
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE queries ENABLE ROW LEVEL SECURITY;
ALTER TABLE queries FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON queries
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE query_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE query_messages FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON query_messages
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE deviations ENABLE ROW LEVEL SECURITY;
ALTER TABLE deviations FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON deviations
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

-- ---------------------------------------------------------------------
-- 7. 権限。queries の UPDATE と DELETE は与えない。edc_unblinded には与えない
-- ---------------------------------------------------------------------
GRANT SELECT, INSERT ON queries, query_messages, query_drafts TO edc_app;
GRANT SELECT ON deviations TO edc_app;
GRANT UPDATE (status, reject_reason, expire_reason) ON query_drafts TO edc_app;
GRANT USAGE ON SEQUENCE queries_id_seq, query_messages_id_seq, query_drafts_id_seq TO edc_app;
GRANT EXECUTE ON FUNCTION edc_localized_ok(jsonb, integer),
                          edc_evidence_refs_ok(jsonb), edc_evidence_unchanged(bigint, jsonb),
                          edc_query_target(bigint, bigint, bigint, text, integer, text) TO edc_app;

COMMIT;
RESET ROLE;
