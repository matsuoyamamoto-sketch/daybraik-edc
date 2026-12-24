-- =====================================================================
-- 05_subjects.sql  症例・データ入力（DS-05）: 症例・Visit・フォーム・行・値
--
-- 実行: 04_sites.sql の後に、edc_migrator で接続し SET ROLE edc_owner の下で。
-- 対象: PostgreSQL 17
-- 記録者・日時・経路はアプリに指定させず、トリガがセッションの文脈（DS-01 4.2 の app.*）から入れる。
-- 値（item_data）の追加・変更は、このファイルのトリガが監査証跡に書く（DS-05 決定 5）。変更理由は app.reason。
-- エラーの SQLSTATE: 23514 = 規則違反（INVALID_INPUT）、23505 = 一意の重複、
--                    42501 = 権限（PERMISSION_DENIED）、55000 = 状態が合わない（STATE_CONFLICT）
-- =====================================================================
\set ON_ERROR_STOP on
SET ROLE edc_owner;
SET client_min_messages = warning;
BEGIN;

-- ---------------------------------------------------------------------
-- 0. 環境と試験の設定（DS-05 2 章）
-- ---------------------------------------------------------------------
CREATE TABLE edc_environment (
  singleton boolean PRIMARY KEY DEFAULT true,
  env       text NOT NULL,
  set_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT env_singleton CHECK (singleton),
  CONSTRAINT env_value CHECK (env IN ('dev', 'uat', 'production'))
);
COMMENT ON TABLE edc_environment IS '環境（1 行）。マイグレーションが入れる。行がなければ production とみなす';

CREATE FUNCTION edc_env() RETURNS text
LANGUAGE sql STABLE AS $$ SELECT coalesce((SELECT e.env FROM edc_environment e), 'production') $$;

-- テスト用の役（DS-01 5.7）は UAT・開発でだけ作れる（本番環境では拒否）
CREATE FUNCTION edc_check_test_assignment_env() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF edc_env() NOT IN ('uat', 'dev') THEN
    RAISE EXCEPTION 'role_assignments: テスト用の役は UAT・開発でだけ作れます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER role_assignments_test_env BEFORE INSERT ON role_assignments
  FOR EACH ROW WHEN (NEW.test) EXECUTE FUNCTION edc_check_test_assignment_env();

-- 最新の UAT 版又は公開版の spec_json（下書きは使わない）。スコープ外の試験なら null
CREATE FUNCTION edc_study_spec(p_study_id bigint) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT v.spec_json FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind IN ('uat', 'published') ORDER BY v.id DESC LIMIT 1
$$;
-- 同じ版の、署名・SDV の設定だけ（DS-10）
CREATE FUNCTION edc_study_review(p_study_id bigint) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT v.review_json FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind IN ('uat', 'published') ORDER BY v.id DESC LIMIT 1
$$;
CREATE FUNCTION edc_study_version_id(p_study_id bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT v.id FROM study_versions v
   WHERE v.study_id = p_study_id AND v.kind IN ('uat', 'published') ORDER BY v.id DESC LIMIT 1
$$;
CREATE FUNCTION edc_study_setting(p_study_id bigint, p_path text[]) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT edc_study_spec(p_study_id) #>> p_path $$;

CREATE FUNCTION edc_event_def(p_study_id bigint, p_event_oid text) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT e FROM jsonb_array_elements(coalesce(edc_study_spec(p_study_id) -> 'events', '[]')) e
   WHERE e ->> 'oid' = p_event_oid LIMIT 1
$$;
CREATE FUNCTION edc_form_def(p_study_id bigint, p_form_oid text) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT f FROM jsonb_array_elements(coalesce(edc_study_spec(p_study_id) -> 'forms', '[]')) f
   WHERE f ->> 'oid' = p_form_oid LIMIT 1
$$;
CREATE FUNCTION edc_group_def(p_study_id bigint, p_form_oid text, p_group_oid text) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT g FROM jsonb_array_elements(coalesce(edc_form_def(p_study_id, p_form_oid) -> 'item_groups', '[]')) g
   WHERE g ->> 'oid' = p_group_oid LIMIT 1
$$;
-- 行ごとに入力完了にするフォームか（DS-05 決定 12。2026-12-14・15 のユーザーの決定）: log の Visit のフォームで、繰り返しの項目グループが
-- あるもの（spec_lint が log の Visit のフォームを繰り返しの項目グループ 1 つだけに限る）。その繰り返しの行は行ごとに入力中・入力完了を持ち、
-- フォームの入力完了は「削除していない行が 1 つ以上あり、すべて入力完了」から DB が決める（6 節の edc_form_rows_sync）
CREATE FUNCTION edc_form_row_level(p_study_id bigint, p_event_oid text, p_form_oid text) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT coalesce(edc_event_def(p_study_id, p_event_oid) ->> 'type' = 'log', false)
     AND EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(edc_form_def(p_study_id, p_form_oid) -> 'item_groups', '[]')) g
                  WHERE coalesce((g ->> 'repeating')::boolean, false))
$$;

-- 削除はテスト症例の削除関数（所有者として動く）だけ（DS-05 11 章）
CREATE FUNCTION edc_reject_delete_unless_owner() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF current_user = 'edc_owner' THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION '% は削除できません', TG_TABLE_NAME USING ERRCODE = 'insufficient_privilege';
END $$;

-- ---------------------------------------------------------------------
-- 1. 症例（DS-05 3 章、4 章）
-- ---------------------------------------------------------------------
CREATE TABLE subject_counters (
  study_id      bigint NOT NULL,
  study_site_id bigint NOT NULL,
  last_seq      integer NOT NULL,
  PRIMARY KEY (study_id, study_site_id)
);
COMMENT ON TABLE subject_counters IS '施設ごとの最後の症例番号。edc_next_subject_seq だけが書く（アプリに権限なし）';

CREATE FUNCTION edc_next_subject_seq(p_study_id bigint, p_study_site_id bigint) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_seq integer;
BEGIN
  IF p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'edc_next_subject_seq: 試験 % は現在の試験スコープにありません', p_study_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  INSERT INTO subject_counters AS c (study_id, study_site_id, last_seq) VALUES (p_study_id, p_study_site_id, 1)
  ON CONFLICT (study_id, study_site_id) DO UPDATE SET last_seq = c.last_seq + 1
  RETURNING c.last_seq INTO v_seq;
  RETURN v_seq;
END $$;

CREATE TABLE subjects (
  id                       bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id                 bigint NOT NULL REFERENCES studies (id),
  study_site_id            bigint NOT NULL,                      -- 今の施設。移動（転院）の承認でだけ変わる（DS-05 4.1）
  registered_study_site_id bigint NOT NULL,                      -- 登録した施設。変えない（症例番号の施設部分と同じ）
  subject_no               text NOT NULL,
  status                   text NOT NULL DEFAULT 'screening',
  is_test                  boolean NOT NULL DEFAULT false,
  enrolled_on              date NOT NULL DEFAULT current_date,   -- SYS.ENRLDT（登録日）。トリガが施設の今日で入れる
  eligibility_confirmed_on date,
  randomized_on            date,                                 -- SYS.RANDDT（DS-09）
  rand_dates               jsonb NOT NULL DEFAULT '{}',          -- 2 段目からの割付日 {"2": 日付, …}（SYS.RANDDT2…。再割付。DS-09 決定 23）
  treatment_ended_on       date,                                 -- 治療終了日。spec の study.subjects.treatment_end のフォームから入る（6b。DS-05 4.2）
  ended_on                 date,                                 -- 観察終了日（完了・中止・スクリーニング脱落の日。observation_end があればフォームから。6b）
  consent_withdrawn_on     date,
  withdrawal_data_use      text,
  registered_by            bigint NOT NULL REFERENCES users (id),
  registered_at            timestamptz NOT NULL DEFAULT now(),
  status_changed_by        bigint NOT NULL REFERENCES users (id),
  status_changed_at        timestamptz NOT NULL DEFAULT now(),
  lock_version             integer NOT NULL DEFAULT 0,
  CONSTRAINT subjects_site_fk FOREIGN KEY (study_id, study_site_id) REFERENCES study_sites (study_id, id),
  CONSTRAINT subjects_reg_site_fk FOREIGN KEY (study_id, registered_study_site_id) REFERENCES study_sites (study_id, id),
  CONSTRAINT subjects_no_unique UNIQUE (study_id, subject_no),
  CONSTRAINT subjects_id_study UNIQUE (study_id, id),
  CONSTRAINT subjects_no_format CHECK (subject_no ~ '^[A-Z0-9][A-Z0-9-]{0,19}$'),
  CONSTRAINT subjects_test_no CHECK (is_test = (subject_no LIKE 'TEST-%')),
  CONSTRAINT subjects_status CHECK (status IN ('screening', 'enrolled', 'randomized', 'treatment_ended', 'completed', 'discontinued',
                                               'screen_failed')),
  CONSTRAINT subjects_ended CHECK ((status IN ('completed', 'discontinued', 'screen_failed')) = (ended_on IS NOT NULL)),
  CONSTRAINT subjects_eligible CHECK (status IN ('screening', 'screen_failed') OR eligibility_confirmed_on IS NOT NULL),
  CONSTRAINT subjects_randomized CHECK (status <> 'randomized' OR randomized_on IS NOT NULL),
  CONSTRAINT subjects_rand_state CHECK (randomized_on IS NULL OR status IN ('randomized', 'treatment_ended', 'completed', 'discontinued')),
  CONSTRAINT subjects_rand_dates CHECK (jsonb_typeof(rand_dates) = 'object' AND (rand_dates = '{}' OR randomized_on IS NOT NULL)),
  CONSTRAINT subjects_treatment CHECK ((status <> 'treatment_ended' OR treatment_ended_on IS NOT NULL)
                                       AND (treatment_ended_on IS NULL OR status IN ('treatment_ended', 'completed', 'discontinued'))),
  CONSTRAINT subjects_withdrawn CHECK ((consent_withdrawn_on IS NULL) = (withdrawal_data_use IS NULL)
                                       AND (consent_withdrawn_on IS NULL OR status IN ('discontinued', 'screen_failed'))),
  CONSTRAINT subjects_data_use CHECK (withdrawal_data_use IS NULL OR withdrawal_data_use IN ('retain', 'exclude')),
  CONSTRAINT subjects_dates CHECK (coalesce(eligibility_confirmed_on >= enrolled_on, true)
                                   AND coalesce(randomized_on >= enrolled_on, true)
                                   AND coalesce(treatment_ended_on >= enrolled_on, true)
                                   AND coalesce(treatment_ended_on >= randomized_on, true)
                                   AND coalesce(ended_on >= enrolled_on, true)
                                   AND coalesce(ended_on >= treatment_ended_on, true)
                                   AND coalesce(consent_withdrawn_on >= enrolled_on, true))
);
CREATE INDEX subjects_site ON subjects (study_id, study_site_id, status);
CREATE INDEX subjects_reg_site ON subjects (study_id, registered_study_site_id, id);   -- SDV の最初の n 例（DS-10）
COMMENT ON TABLE subjects IS '症例。番号・登録日は DB が入れる。状態の遷移はトリガで確認';

-- 2 段目からの割付日（rand_dates。DS-09 決定 23）の形: 段（2〜5）ごとの日付で、前の段の割付があり、前の段の割付日より前でない
CREATE FUNCTION edc_rand_dates_check(p_randomized_on date, p_dates jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM jsonb_each(p_dates) x
              WHERE x.key !~ '^[2-5]$' OR jsonb_typeof(x.value) <> 'string' OR x.value #>> '{}' !~ '^\d{4}-\d{2}-\d{2}$'
                 OR NOT ((x.key = '2' AND p_randomized_on IS NOT NULL) OR p_dates ? (x.key::integer - 1)::text)) THEN
    RAISE EXCEPTION 'subjects: 2 段目からの割付日（rand_dates）は段（2〜5）ごとの日付で、前の段の割付があるときだけです'
      USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_each_text(p_dates) x
              WHERE (x.value)::date < CASE WHEN x.key = '2' THEN p_randomized_on ELSE (p_dates ->> (x.key::integer - 1)::text)::date END) THEN
    RAISE EXCEPTION 'subjects: 割付日が前の段の割付日より前です' USING ERRCODE = 'check_violation';
  END IF;
END $$;

CREATE FUNCTION subjects_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_site_status text;
  v_site_code   text;
  v_tz          text;
  v_today       date;
  v_seq         integer;
  v_ended       boolean;
  v_sync        boolean;
  v_obs         text;
  v_target      text;
  d             record;
BEGIN
  SELECT ss.status, ss.site_code, ss.timezone INTO v_site_status, v_site_code, v_tz
    FROM study_sites ss WHERE ss.study_id = NEW.study_id AND ss.id = NEW.study_site_id;   -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'subjects: 施設 % は現在の試験スコープにありません', NEW.study_site_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_today := (now() AT TIME ZONE v_tz)::date;

  IF TG_OP = 'INSERT' THEN
    NEW.registered_study_site_id := NEW.study_site_id;
    NEW.registered_by := edc_current_user_id();
    NEW.registered_at := now();
    NEW.status_changed_by := NEW.registered_by;
    NEW.status_changed_at := now();
    IF v_site_status <> 'enrolling' THEN
      RAISE EXCEPTION 'subjects: 施設の状態が % のため症例を登録できません', v_site_status
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    IF NEW.is_test THEN
      -- UAT のテスト症例: 番号・状態・システム値は MCP の指定どおり（DS-05 11 章）
      IF edc_env() NOT IN ('uat', 'dev') THEN
        RAISE EXCEPTION 'subjects: テスト症例は UAT でだけ作れます' USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NEW.status NOT IN ('screening', 'screen_failed') THEN
        NEW.eligibility_confirmed_on := coalesce(NEW.eligibility_confirmed_on, NEW.enrolled_on);
      END IF;
      NEW.treatment_ended_on := NULL;                    -- 治療終了日はフォームから（6b）
      PERFORM edc_rand_dates_check(NEW.randomized_on, NEW.rand_dates);
      RETURN NEW;
    END IF;
    IF edc_ctx('channel') IS DISTINCT FROM 'web' THEN
      RAISE EXCEPTION 'subjects: 症例の登録は画面だけです（UAT のテスト症例を除く）' USING ERRCODE = 'insufficient_privilege';
    END IF;
    v_seq := edc_next_subject_seq(NEW.study_id, NEW.study_site_id);
    NEW.subject_no := v_site_code || '-' || CASE WHEN v_seq < 1000 THEN lpad(v_seq::text, 3, '0') ELSE v_seq::text END;
    NEW.enrolled_on := v_today;
    IF coalesce(edc_study_setting(NEW.study_id, '{study,subjects,registration}'), 'after_consent') = 'after_eligibility' THEN
      NEW.status := 'enrolled';
      NEW.eligibility_confirmed_on := v_today;
    ELSE
      NEW.status := 'screening';
      NEW.eligibility_confirmed_on := NULL;
    END IF;
    NEW.randomized_on := NULL;
    NEW.rand_dates := '{}';
    NEW.treatment_ended_on := NULL;
    NEW.ended_on := NULL;
    NEW.consent_withdrawn_on := NULL;
    NEW.withdrawal_data_use := NULL;
    RETURN NEW;
  END IF;

  -- UPDATE
  IF NEW.registered_study_site_id IS DISTINCT FROM OLD.registered_study_site_id THEN
    RAISE EXCEPTION 'subjects: 登録した施設は変えられません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.study_site_id IS DISTINCT FROM OLD.study_site_id
     AND coalesce(current_setting('edc.subject_transfer', true), '') IS DISTINCT FROM NEW.id::text THEN
    RAISE EXCEPTION 'subjects: 施設は移動（subject_transfer）でだけ変えられます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_site_status = 'closed' THEN
    RAISE EXCEPTION 'subjects: 施設が終了しているため変えられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF (OLD.randomized_on IS NOT NULL AND NEW.randomized_on IS DISTINCT FROM OLD.randomized_on)
     OR EXISTS (SELECT 1 FROM jsonb_each(OLD.rand_dates) o WHERE NEW.rand_dates -> o.key IS DISTINCT FROM o.value) THEN
    RAISE EXCEPTION 'subjects: 割付日は変えられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  v_sync := coalesce(current_setting('edc.subject_sync', true), '') = NEW.id::text;
  IF v_sync THEN
    -- フォームから決めた状態と日付（6b の edc_subject_sync）。今のフォームの値から決め直し、同じであることを確かめる
    d := edc_subject_derive(NEW.study_id, NEW.id);
    IF (NEW.status, NEW.treatment_ended_on, NEW.ended_on, NEW.consent_withdrawn_on, NEW.eligibility_confirmed_on)
       IS DISTINCT FROM (d.status, d.treatment_ended_on, d.ended_on, d.consent_withdrawn_on, OLD.eligibility_confirmed_on) THEN
      RAISE EXCEPTION 'subjects: フォームから決めた状態・日付と違います' USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSE
    -- 画面・割付での変更。治療終了日はフォームからだけ。observation_end のある試験では、完了・中止と観察終了日・撤回日もフォームからだけ
    IF NEW.treatment_ended_on IS DISTINCT FROM OLD.treatment_ended_on THEN
      RAISE EXCEPTION 'subjects: 治療終了日は治療終了のフォームの入力完了で入ります' USING ERRCODE = 'insufficient_privilege';
    END IF;
    v_obs := coalesce(split_part(edc_study_setting(NEW.study_id, '{study,subjects,observation_end,date}'), '.', 1), '');
    IF v_obs <> '' AND ((NEW.status IS DISTINCT FROM OLD.status
                         AND (NEW.status IN ('completed', 'discontinued') OR OLD.status IN ('completed', 'discontinued')))
                        OR (OLD.status IN ('completed', 'discontinued')
                            AND (NEW.ended_on, NEW.consent_withdrawn_on) IS DISTINCT FROM (OLD.ended_on, OLD.consent_withdrawn_on))) THEN
      RAISE EXCEPTION 'SUBJECT_STATUS_BY_FORM: 完了・中止と観察終了日は観察終了のフォーム（%）の入力完了で変わります', v_obs
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT v_sync AND (OLD.status, NEW.status) NOT IN (
         ('screening', 'enrolled'), ('screening', 'screen_failed'),
         ('enrolled', 'randomized'), ('enrolled', 'completed'), ('enrolled', 'discontinued'),
         ('randomized', 'completed'), ('randomized', 'discontinued'),
         ('treatment_ended', 'completed'), ('treatment_ended', 'discontinued'),
         ('completed', 'enrolled'), ('completed', 'randomized'), ('completed', 'treatment_ended'),
         ('discontinued', 'enrolled'), ('discontinued', 'randomized'), ('discontinued', 'treatment_ended'),
         ('screen_failed', 'screening')) THEN
      RAISE EXCEPTION 'subjects: % から % には変えられません', OLD.status, NEW.status
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    v_ended := OLD.status IN ('completed', 'discontinued', 'screen_failed');
    IF v_ended AND NOT v_sync THEN
      -- 訂正: 元の状態に戻す。治療終了・割付済みかどうかは治療終了日・割付日で決まる
      v_target := CASE WHEN OLD.status = 'screen_failed' THEN 'screening'
                       WHEN OLD.treatment_ended_on IS NOT NULL THEN 'treatment_ended'
                       WHEN OLD.randomized_on IS NOT NULL THEN 'randomized' ELSE 'enrolled' END;
      IF NEW.status <> v_target THEN
        RAISE EXCEPTION 'subjects: 訂正で戻す状態は % です', v_target USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      NEW.ended_on := NULL;
      NEW.consent_withdrawn_on := NULL;
    END IF;
    NEW.status_changed_by := edc_current_user_id();
    NEW.status_changed_at := now();
  ELSE
    NEW.status_changed_by := OLD.status_changed_by;
    NEW.status_changed_at := OLD.status_changed_at;
  END IF;

  -- 同意撤回: 撤回を記録したときの spec の設定を写す（DS-05 4 章）
  IF NEW.consent_withdrawn_on IS NULL THEN
    NEW.withdrawal_data_use := NULL;
  ELSIF OLD.consent_withdrawn_on IS NULL THEN
    NEW.withdrawal_data_use := coalesce(edc_study_setting(NEW.study_id, '{study,subjects,withdrawal_data}'), 'retain');
  ELSE
    NEW.withdrawal_data_use := OLD.withdrawal_data_use;
  END IF;

  PERFORM edc_rand_dates_check(NEW.randomized_on, NEW.rand_dates);
  IF NOT NEW.is_test AND (NEW.eligibility_confirmed_on > v_today OR NEW.randomized_on > v_today OR NEW.treatment_ended_on > v_today
                          OR NEW.ended_on > v_today OR NEW.consent_withdrawn_on > v_today
                          OR EXISTS (SELECT 1 FROM jsonb_each_text(NEW.rand_dates) x WHERE (x.value)::date > v_today)) THEN
    RAISE EXCEPTION 'subjects: 未来の日付は入れられません' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER subjects_before_write BEFORE INSERT OR UPDATE ON subjects
  FOR EACH ROW EXECUTE FUNCTION subjects_before_write();
CREATE TRIGGER subjects_no_delete BEFORE DELETE ON subjects
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER subjects_no_truncate BEFORE TRUNCATE ON subjects
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 1b. 施設の移動（転院。DS-05 4.1、OI-A03）。試験の site.manage を持つ人が画面の確認の窓で確かめて行い、
--     症例の施設（study_site_id）をすぐに付け替える（申請・承認は通さない。2026-12-12 のユーザーの決定）。
--     症例番号と登録した施設（registered_study_site_id）は変えない。値・署名・SDV・割付は変えない。
--     フリーズ・ロック中の症例は移せない（DS-10 の subjects_lock_guard が施設の列も見る）
-- ---------------------------------------------------------------------
-- 移動（画面・人・試験の site.manage）。p_from_study_site_id は確認の画面で見せた今の施設（その後に変わっていれば
-- SUBJECT_TRANSFER_STALE で止める）。移動先は同じ試験の、入力できる状態（登録中・登録終了）の別の施設
CREATE FUNCTION subject_transfer(p_study_id bigint, p_subject_id bigint, p_from_study_site_id bigint, p_to_study_site_id bigint,
                                 p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  s    record;
  v_to record;
BEGIN
  IF edc_ctx('channel') IS DISTINCT FROM 'web' OR edc_ctx('origin') IS DISTINCT FROM 'human' THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 施設の移動は画面で人が行います' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT edc_has_study_permission(p_study_id, 'site.manage') THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 施設の移動には試験の site.manage が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF char_length(btrim(coalesce(p_reason, ''))) NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 移動の理由は 5〜1000 文字です' USING ERRCODE = 'check_violation';
  END IF;
  SELECT su.id, su.subject_no, su.study_site_id, ss.site_code INTO s
    FROM subjects su JOIN study_sites ss ON ss.study_id = su.study_id AND ss.id = su.study_site_id
   WHERE su.study_id = p_study_id AND su.id = p_subject_id
     FOR UPDATE OF su;                                                               -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 症例 % は現在の試験スコープにありません', p_subject_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF s.study_site_id IS DISTINCT FROM p_from_study_site_id THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER_STALE: 確認の後に症例 % の施設が変わっています（開き直します）', s.subject_no
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT ss.id, ss.site_code INTO v_to FROM study_sites ss WHERE ss.study_id = p_study_id AND ss.id = p_to_study_site_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 移動先の施設 % はこの試験の施設ではありません', p_to_study_site_id USING ERRCODE = 'check_violation';
  END IF;
  IF v_to.id = s.study_site_id THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 移動先が今の施設（%）と同じです', s.site_code USING ERRCODE = 'check_violation';
  END IF;
  IF NOT study_site_allows(v_to.id, 'entry') THEN
    RAISE EXCEPTION 'SUBJECT_TRANSFER: 移動先の施設（%）は入力できる状態（登録中・登録終了）ではありません', v_to.site_code
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  PERFORM set_config('edc.subject_transfer', s.id::text, true);
  UPDATE subjects SET study_site_id = v_to.id, lock_version = lock_version + 1 WHERE study_id = p_study_id AND id = s.id;
  PERFORM set_config('edc.subject_transfer', '', true);
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'subject.transfer', 'target_type', 'subject', 'target_id', s.id, 'target_ref', s.subject_no, 'subject_id', s.id,
    'old_value', jsonb_build_object('study_site_id', s.study_site_id, 'site_code', s.site_code),
    'new_value', jsonb_build_object('study_site_id', v_to.id, 'site_code', v_to.site_code),
    'reason', btrim(p_reason))));
END $$;

-- ---------------------------------------------------------------------
-- 2. 入力できるかの確認（DS-05 8 章）。Visit の実施から症例・施設をたどる
--    p_system_derived: 経路 system の自動計算のやり直し（DS-11 8.3）。item_data_before_write が、自動計算の項目の
--    source = derived の値を書くときだけ true にする（そのときだけ経路 system を通す）
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_entry_context(p_study_id bigint, p_event_instance_id bigint, p_system_derived boolean DEFAULT false)
RETURNS TABLE (subject_id bigint, event_oid text, is_test boolean)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_site bigint;
BEGIN
  SELECT s.id, ei.event_oid, s.is_test, s.study_site_id INTO subject_id, event_oid, is_test, v_site
    FROM event_instances ei JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
   WHERE ei.study_id = p_study_id AND ei.id = p_event_instance_id;                  -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Visit の実施 % は現在の試験スコープにありません', p_event_instance_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT study_site_allows(v_site, 'entry') THEN
    RAISE EXCEPTION '施設の状態により入力できません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'web' AND NOT (is_test AND edc_env() IN ('uat', 'dev'))
     AND NOT (p_system_derived AND edc_ctx('channel') = 'system') THEN
    RAISE EXCEPTION '臨床データの入力は画面だけです（UAT のテスト症例と、自動計算のやり直しを除く。URS-DAT-006）' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEXT;
END $$;

-- ---------------------------------------------------------------------
-- 3. Visit の実施（DS-05 5 章、7 章）。追記のみ（フォームのない Visit を閉じて戻す 4b の関数だけが行を消す）
-- ---------------------------------------------------------------------
CREATE TABLE event_instances (
  id                         bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id                   bigint NOT NULL,
  subject_id                 bigint NOT NULL,
  event_oid                  text NOT NULL,
  repeat_no                  integer NOT NULL DEFAULT 1,
  opened_after_end_confirmed boolean NOT NULL DEFAULT false,
  opened_by                  bigint NOT NULL REFERENCES users (id),
  opened_at                  timestamptz NOT NULL DEFAULT now(),
  channel                    text NOT NULL,
  CONSTRAINT ei_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT ei_unique UNIQUE (study_id, subject_id, event_oid, repeat_no),
  CONSTRAINT ei_id_study UNIQUE (study_id, id),
  CONSTRAINT ei_oid CHECK (event_oid ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  CONSTRAINT ei_repeat CHECK (repeat_no >= 1),
  CONSTRAINT ei_channel CHECK (channel IN ('web', 'mcp', 'system'))
);

CREATE FUNCTION event_instances_before_insert() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  s       record;
  d       jsonb;
  v_type  text;
  v_after boolean;
BEGIN
  NEW.opened_by := edc_current_user_id();
  NEW.opened_at := now();
  NEW.channel := edc_ctx('channel');

  SELECT su.status, su.consent_withdrawn_on, su.is_test, su.study_site_id INTO s
    FROM subjects su WHERE su.study_id = NEW.study_id AND su.id = NEW.subject_id;   -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'event_instances: 症例 % は現在の試験スコープにありません', NEW.subject_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT study_site_allows(s.study_site_id, 'entry') THEN
    RAISE EXCEPTION 'event_instances: 施設の状態により入力できません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NEW.channel IS DISTINCT FROM 'web' AND NOT (s.is_test AND edc_env() IN ('uat', 'dev')) THEN
    RAISE EXCEPTION 'event_instances: 臨床データの入力は画面だけです（UAT のテスト症例を除く）' USING ERRCODE = 'insufficient_privilege';
  END IF;

  d := edc_event_def(NEW.study_id, NEW.event_oid);
  IF d IS NULL THEN
    RAISE EXCEPTION 'event_instances: イベント % は試験の定義にありません', NEW.event_oid USING ERRCODE = 'check_violation';
  END IF;
  IF d ? 'retired' THEN
    RAISE EXCEPTION 'event_instances: イベント % は使用終了です', NEW.event_oid USING ERRCODE = 'check_violation';
  END IF;
  v_type := d ->> 'type';
  IF NEW.repeat_no > 1 AND NOT (coalesce((d ->> 'repeating')::boolean, false) OR v_type = 'unscheduled') THEN
    RAISE EXCEPTION 'event_instances: イベント % は繰り返せません', NEW.event_oid USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.repeat_no > coalesce((d ->> 'max_repeats')::integer, 2147483647) THEN
    RAISE EXCEPTION 'event_instances: イベント % の繰り返しは % 回までです', NEW.event_oid, d ->> 'max_repeats'
      USING ERRCODE = 'check_violation';
  END IF;

  -- 終了後に開くイベント（DS-05 7 章）
  IF s.status IN ('completed', 'discontinued', 'screen_failed') THEN
    IF s.consent_withdrawn_on IS NOT NULL AND v_type = 'follow_up' THEN
      RAISE EXCEPTION 'event_instances: 同意撤回の症例には追跡のイベントを開けません' USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    v_after := coalesce((d ->> 'allow_after_end')::boolean, v_type IN ('follow_up', 'log'));
    IF NOT v_after AND NOT NEW.opened_after_end_confirmed THEN
      RAISE EXCEPTION 'event_instances: 終了した症例でイベント % を開くには、終了日以前に実施した Visit であることの確認が要ります', NEW.event_oid
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
  ELSE
    NEW.opened_after_end_confirmed := false;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER event_instances_before_insert BEFORE INSERT ON event_instances
  FOR EACH ROW EXECUTE FUNCTION event_instances_before_insert();
CREATE TRIGGER event_instances_no_update BEFORE UPDATE ON event_instances
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER event_instances_no_delete BEFORE DELETE ON event_instances
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER event_instances_no_truncate BEFORE TRUNCATE ON event_instances
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 4. フォームの記録（DS-05 5 章、6.1）
-- ---------------------------------------------------------------------
CREATE TABLE form_instances (
  id                bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id          bigint NOT NULL,
  event_instance_id bigint NOT NULL,
  form_oid          text NOT NULL,
  study_version_id  bigint NOT NULL,
  entry_status      text NOT NULL DEFAULT 'in_progress',
  completed_by      bigint REFERENCES users (id),
  completed_at      timestamptz,
  -- 初めて入力完了にした日時（取り消しても消さない）。これがあるフォームの保存済みの値を変える・行を削除するには理由が要る
  -- （行ごとに入力完了にするフォームの繰り返しの行は、行の first_completed_at で決める。DS-05 決定 13）
  first_completed_at timestamptz,
  created_by        bigint NOT NULL REFERENCES users (id),
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_by        bigint NOT NULL REFERENCES users (id),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  lock_version      integer NOT NULL DEFAULT 0,
  CONSTRAINT fi_event_fk FOREIGN KEY (study_id, event_instance_id) REFERENCES event_instances (study_id, id),
  CONSTRAINT fi_version_fk FOREIGN KEY (study_id, study_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT fi_unique UNIQUE (study_id, event_instance_id, form_oid),
  CONSTRAINT fi_id_study UNIQUE (study_id, id),
  CONSTRAINT fi_oid CHECK (form_oid ~ '^[A-Z][A-Z0-9_]{1,7}$'),
  CONSTRAINT fi_status CHECK (entry_status IN ('in_progress', 'complete')),
  CONSTRAINT fi_completed CHECK ((entry_status = 'complete') = (completed_at IS NOT NULL)
                                 AND (completed_at IS NULL) = (completed_by IS NULL)),
  CONSTRAINT fi_first_completed CHECK (completed_at IS NULL OR first_completed_at IS NOT NULL)
);

CREATE FUNCTION form_instances_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c      record;
  d      jsonb;
  v_ref  jsonb;
BEGIN
  SELECT * INTO c FROM edc_entry_context(NEW.study_id, NEW.event_instance_id);
  IF TG_OP = 'INSERT' THEN
    NEW.created_by := edc_current_user_id();
    NEW.created_at := now();
    IF NEW.study_version_id IS DISTINCT FROM edc_study_version_id(NEW.study_id) THEN
      RAISE EXCEPTION 'form_instances: フォームは最新の UAT 版又は公開版で作ります' USING ERRCODE = 'check_violation';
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
      -- 行ごとに入力完了にするフォームは、行から決めた状態にだけ変えられる（edc_form_rows_sync が変える。DS-05 決定 12）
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
CREATE TRIGGER form_instances_before_write BEFORE INSERT OR UPDATE ON form_instances
  FOR EACH ROW EXECUTE FUNCTION form_instances_before_write();
CREATE TRIGGER form_instances_no_delete BEFORE DELETE ON form_instances
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER form_instances_no_truncate BEFORE TRUNCATE ON form_instances
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 4b. Visit を閉じて戻す（DS-05 7.1、決定 10。2026-12-14 のユーザーの決定）。開いたがフォームを 1 つも作っていない Visit の行を消し、
--     開く前に戻す（理由は求めない。監査証跡に開いたことと閉じたことが残る）。画面で人が、その症例の今の施設の
--     data.entry で行う。繰り返し・予定外の Visit は最後の回だけ。log の Visit（登録で自動で開く）は閉じない。
--     割付（フォームがなくても割付の Visit を指す）・クエリ・チェックの結果などがこの Visit を指していれば外部キーが止める。フリーズ・ロック中（試験の終了の後を含む）は
--     DS-10 の event_instances_lock_guard が止める（edc.event_close でこの関数の削除だけを確かめ、テスト症例の削除・DB からの削除は通す）
-- ---------------------------------------------------------------------
CREATE FUNCTION event_instance_close(p_study_id bigint, p_event_instance_id bigint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  e record;
  s record;
BEGIN
  IF edc_ctx('channel') IS DISTINCT FROM 'web' OR edc_ctx('origin') IS DISTINCT FROM 'human' THEN
    RAISE EXCEPTION 'EVENT_CLOSE: Visit を閉じるのは画面で人が行います' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT ei.subject_id INTO e FROM event_instances ei WHERE ei.study_id = p_study_id AND ei.id = p_event_instance_id;   -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EVENT_CLOSE: Visit の実施 % は現在の試験スコープにありません', p_event_instance_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- 開くとき（Subjects::OpenEvent）と同じく症例の行を先にロックし、同じ症例の Visit を開く・閉じるを 1 つずつにする
  SELECT su.id, su.subject_no, su.study_site_id INTO s
    FROM subjects su WHERE su.study_id = p_study_id AND su.id = e.subject_id FOR NO KEY UPDATE;
  SELECT ei.id, ei.subject_id, ei.event_oid, ei.repeat_no, ei.opened_after_end_confirmed, ei.opened_by, ei.opened_at, ei.channel INTO e
    FROM event_instances ei WHERE ei.study_id = p_study_id AND ei.id = p_event_instance_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EVENT_CLOSE: Visit はほかの操作で閉じられています（開き直します）' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NOT edc_has_site_permission(p_study_id, s.study_site_id, 'data.entry') THEN
    RAISE EXCEPTION 'EVENT_CLOSE: Visit を閉じるには症例の施設の data.entry が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT study_site_allows(s.study_site_id, 'entry') THEN
    RAISE EXCEPTION 'EVENT_CLOSE: 施設の状態により入力できません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF edc_event_def(p_study_id, e.event_oid) ->> 'type' = 'log' THEN
    RAISE EXCEPTION 'EVENT_CLOSE: 随時記録（log）の Visit は登録で開くため閉じられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF EXISTS (SELECT 1 FROM form_instances fi WHERE fi.study_id = p_study_id AND fi.event_instance_id = e.id) THEN
    RAISE EXCEPTION 'EVENT_CLOSE: フォームを作った Visit は閉じられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF EXISTS (SELECT 1 FROM event_instances ei WHERE ei.study_id = p_study_id AND ei.subject_id = e.subject_id
                AND ei.event_oid = e.event_oid AND ei.repeat_no > e.repeat_no) THEN
    RAISE EXCEPTION 'EVENT_CLOSE: 繰り返しの Visit は最後の回だけ閉じられます' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  PERFORM set_config('edc.event_close', e.id::text, true);
  BEGIN
    DELETE FROM event_instances WHERE study_id = p_study_id AND id = e.id;
  EXCEPTION WHEN foreign_key_violation THEN
    RAISE EXCEPTION 'EVENT_CLOSE: この Visit を指す記録（割付・クエリ・チェックの結果など）があるため閉じられません'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END;
  PERFORM set_config('edc.event_close', '', true);
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'event_instance.close', 'target_type', 'event_instance', 'target_id', e.id, 'target_ref', e.event_oid,
    'subject_id', e.subject_id, 'event_oid', e.event_oid,
    'old_value', jsonb_build_object('repeat_no', e.repeat_no, 'opened_after_end_confirmed', e.opened_after_end_confirmed,
                                    'opened_by', e.opened_by, 'opened_at', e.opened_at, 'channel', e.channel))));
END $$;

-- ---------------------------------------------------------------------
-- 5. 項目グループの行（DS-05 5 章、6.3）。試験ごとのパーティション
-- ---------------------------------------------------------------------
CREATE SEQUENCE item_group_rows_id_seq AS bigint;
CREATE TABLE item_group_rows (
  study_id         bigint NOT NULL,
  id               bigint NOT NULL DEFAULT nextval('item_group_rows_id_seq'),
  form_instance_id bigint NOT NULL,
  group_oid        text NOT NULL,
  row_no           integer NOT NULL,
  -- 行ごとの入力完了（DS-05 決定 12）: 行ごとに入力完了にするフォーム（edc_form_row_level）の繰り返しの行だけ in_progress・complete。ほかは NULL
  entry_status     text,
  completed_by     bigint REFERENCES users (id),
  completed_at     timestamptz,
  first_completed_at timestamptz,                              -- 初めて入力完了にした日時（取り消しても消さない。DS-05 決定 13）
  created_by       bigint NOT NULL REFERENCES users (id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  removed_by       bigint REFERENCES users (id),
  removed_at       timestamptz,
  remove_reason    text,
  PRIMARY KEY (study_id, id),
  CONSTRAINT igr_unique UNIQUE (study_id, form_instance_id, group_oid, row_no),
  CONSTRAINT igr_form_fk FOREIGN KEY (study_id, form_instance_id) REFERENCES form_instances (study_id, id),
  CONSTRAINT igr_oid CHECK (group_oid ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  CONSTRAINT igr_row CHECK (row_no >= 1),
  CONSTRAINT igr_status CHECK (entry_status IN ('in_progress', 'complete')),
  CONSTRAINT igr_completed CHECK ((completed_at IS NOT NULL) = coalesce(entry_status = 'complete', false)
                                  AND (completed_at IS NULL) = (completed_by IS NULL)),
  CONSTRAINT igr_first_completed CHECK (completed_at IS NULL OR first_completed_at IS NOT NULL),
  -- 削除の理由は、一度も入力完了にしていない行（フォーム）では省ける（DS-05 決定 13。トリガが確かめる）
  CONSTRAINT igr_removed CHECK ((removed_at IS NULL) = (removed_by IS NULL) AND (remove_reason IS NULL OR removed_at IS NOT NULL)
                                AND coalesce(char_length(btrim(remove_reason)), 2) >= 2)
) PARTITION BY LIST (study_id);

-- 保存済みの値を変える・行を削除するのに理由が要るか（DS-05 決定 13。2026-12-15 のユーザーの決定）: 行ごとに入力完了にするフォームの
-- 繰り返しの行（entry_status のある行）はその行を、ほかの行はフォームを、一度でも入力完了にしたか（取り消した後も要る）
CREATE FUNCTION edc_change_reason_required(p_study_id bigint, p_form_instance_id bigint, p_group_oid text, p_row_no integer) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT coalesce((SELECT CASE WHEN r.entry_status IS NOT NULL THEN r.first_completed_at IS NOT NULL
                               ELSE fi.first_completed_at IS NOT NULL END
                     FROM form_instances fi
                     LEFT JOIN item_group_rows r ON r.study_id = fi.study_id AND r.form_instance_id = fi.id
                                                AND r.group_oid = p_group_oid AND r.row_no = p_row_no
                    WHERE fi.study_id = p_study_id AND fi.id = p_form_instance_id), false)
$$;

CREATE FUNCTION item_group_rows_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  f record;
  c record;
  g jsonb;
BEGIN
  SELECT fi.event_instance_id, fi.form_oid INTO f FROM form_instances fi
   WHERE fi.study_id = NEW.study_id AND fi.id = NEW.form_instance_id;                 -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'item_group_rows: フォーム % は現在の試験スコープにありません', NEW.form_instance_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO c FROM edc_entry_context(NEW.study_id, f.event_instance_id);
  IF TG_OP = 'INSERT' THEN
    NEW.created_by := edc_current_user_id();
    NEW.created_at := now();
    g := edc_group_def(NEW.study_id, f.form_oid, NEW.group_oid);
    IF g IS NULL THEN
      RAISE EXCEPTION 'item_group_rows: フォーム % に項目グループ % はありません', f.form_oid, NEW.group_oid USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.row_no > 1 AND NOT coalesce((g ->> 'repeating')::boolean, false) THEN
      RAISE EXCEPTION 'item_group_rows: 項目グループ % は繰り返しではありません（行は 1 だけ）', NEW.group_oid USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.removed_at IS NOT NULL THEN
      RAISE EXCEPTION 'item_group_rows: 削除の印を付けて追加はできません' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.entry_status IS DISTINCT FROM NULL AND NEW.entry_status <> 'in_progress' THEN
      RAISE EXCEPTION 'item_group_rows: 行は入力中で作ります' USING ERRCODE = 'check_violation';
    END IF;
    -- 行ごとに入力完了にするフォームの繰り返しの行は入力中で作る（ほかの行は入力の状態を持たない）
    NEW.entry_status := CASE WHEN coalesce((g ->> 'repeating')::boolean, false) AND edc_form_row_level(NEW.study_id, c.event_oid, f.form_oid)
                             THEN 'in_progress' END;
    NEW.completed_by := NULL;
    NEW.completed_at := NULL;
    NEW.first_completed_at := NULL;
    RETURN NEW;
  END IF;
  NEW.first_completed_at := OLD.first_completed_at;              -- 初めて入力完了にした日時は変えない（DS-05 決定 13）
  -- UPDATE: 削除の印を付ける（取り消せない）か、行の入力完了・取り消し（DS-05 決定 12）
  IF OLD.removed_at IS NOT NULL THEN
    RAISE EXCEPTION 'item_group_rows: 削除した行は変えられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF NEW.entry_status IS DISTINCT FROM OLD.entry_status THEN
    IF OLD.entry_status IS NULL OR NEW.entry_status IS NULL THEN
      RAISE EXCEPTION 'item_group_rows: この行は行ごとの入力完了の対象ではありません' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.remove_reason IS NOT NULL OR NEW.removed_at IS NOT NULL THEN
      RAISE EXCEPTION 'item_group_rows: 行の削除と入力完了の変更は別々に行います' USING ERRCODE = 'check_violation';
    END IF;
    -- 取り消し（入力中に戻す）には理由が要る（フォームの取り消しと同じ。DS-05 6.1）
    IF NEW.entry_status = 'in_progress' AND coalesce(char_length(btrim(current_setting('app.reason', true))), 0) < 2 THEN
      RAISE EXCEPTION 'item_group_rows: 行の入力完了の取り消しには理由が要ります' USING ERRCODE = 'check_violation';
    END IF;
    NEW.completed_by := CASE WHEN NEW.entry_status = 'complete' THEN edc_current_user_id() END;
    NEW.completed_at := CASE WHEN NEW.entry_status = 'complete' THEN now() END;
    NEW.first_completed_at := coalesce(OLD.first_completed_at, NEW.completed_at);
    RETURN NEW;
  END IF;
  NEW.completed_by := OLD.completed_by;
  NEW.completed_at := OLD.completed_at;
  -- ほかの更新は行の削除だけ（削除の印 removed_at か理由を付ける）。理由は、行（行ごとでない行はフォーム）を一度でも入力完了に
  -- していれば要る（DS-05 決定 13）
  IF NEW.removed_at IS NULL AND NEW.remove_reason IS NULL THEN
    RAISE EXCEPTION 'item_group_rows: 行の更新は削除か入力完了の変更だけです' USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.remove_reason IS NULL AND edc_change_reason_required(NEW.study_id, NEW.form_instance_id, NEW.group_oid, NEW.row_no) THEN
    RAISE EXCEPTION 'item_group_rows: 入力完了にした後の行の削除には理由が要ります' USING ERRCODE = 'check_violation';
  END IF;
  NEW.removed_by := edc_current_user_id();
  NEW.removed_at := now();
  RETURN NEW;
END $$;
CREATE TRIGGER item_group_rows_before_write BEFORE INSERT OR UPDATE ON item_group_rows
  FOR EACH ROW EXECUTE FUNCTION item_group_rows_before_write();
-- フォームの入力完了を行から決める（DS-05 決定 12）。削除していない行が 1 つ以上あり、すべて入力完了なら complete
CREATE FUNCTION edc_form_rows_status(p_study_id bigint, p_form_instance_id bigint) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN count(*) > 0 AND bool_and(r.entry_status = 'complete') THEN 'complete' ELSE 'in_progress' END
    FROM item_group_rows r
   WHERE r.study_id = p_study_id AND r.form_instance_id = p_form_instance_id AND r.removed_at IS NULL AND r.entry_status IS NOT NULL
$$;

-- 行の状態が変わった後（行の追加・入力完了・取り消し・削除）: フォームの状態を行から決め直し、変われば監査証跡に残す
-- （人の操作のときは発生源 system）。フォームの lock_version はアプリが進める
CREATE FUNCTION edc_form_rows_sync(p_study_id bigint, p_form_instance_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  v_new text := edc_form_rows_status(p_study_id, p_form_instance_id);
  f     record;
BEGIN
  SELECT fi.form_oid, fi.entry_status, ei.subject_id, ei.event_oid INTO f
    FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = p_study_id AND fi.id = p_form_instance_id;
  IF NOT FOUND OR f.entry_status IS NOT DISTINCT FROM v_new THEN
    RETURN;
  END IF;
  UPDATE form_instances SET entry_status = v_new WHERE study_id = p_study_id AND id = p_form_instance_id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', CASE v_new WHEN 'complete' THEN 'form_instance.complete' ELSE 'form_instance.reopen' END,
    'target_type', 'form_instance', 'target_id', p_form_instance_id, 'target_ref', f.form_oid,
    'subject_id', f.subject_id, 'event_oid', f.event_oid, 'form_oid', f.form_oid,
    'old_value', jsonb_build_object('entry_status', f.entry_status),
    'new_value', jsonb_build_object('entry_status', v_new, 'by_rows', true),
    'origin', CASE WHEN edc_ctx('origin') = 'human' THEN 'system' END)));
END $$;

CREATE FUNCTION item_group_rows_after_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  f record;
BEGIN
  IF NEW.entry_status IS NULL THEN
    RETURN NULL;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.entry_status IS DISTINCT FROM OLD.entry_status THEN
    SELECT fi.form_oid, ei.subject_id, ei.event_oid INTO f
      FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
     WHERE fi.study_id = NEW.study_id AND fi.id = NEW.form_instance_id;
    PERFORM audit_append(NEW.study_id, jsonb_build_array(jsonb_build_object(
      'action', CASE NEW.entry_status WHEN 'complete' THEN 'item_group_row.complete' ELSE 'item_group_row.reopen' END,
      'target_type', 'form_instance', 'target_id', NEW.form_instance_id, 'target_ref', NEW.group_oid,
      'subject_id', f.subject_id, 'event_oid', f.event_oid, 'form_oid', f.form_oid, 'row_no', NEW.row_no,
      'old_value', jsonb_build_object('entry_status', OLD.entry_status), 'new_value', jsonb_build_object('entry_status', NEW.entry_status),
      'reason', CASE WHEN NEW.entry_status = 'in_progress' THEN btrim(current_setting('app.reason', true)) END)));
  END IF;
  PERFORM edc_form_rows_sync(NEW.study_id, NEW.form_instance_id);
  RETURN NULL;
END $$;
CREATE TRIGGER item_group_rows_after_write AFTER INSERT OR UPDATE ON item_group_rows
  FOR EACH ROW EXECUTE FUNCTION item_group_rows_after_write();
CREATE TRIGGER item_group_rows_no_delete BEFORE DELETE ON item_group_rows
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER item_group_rows_no_truncate BEFORE TRUNCATE ON item_group_rows
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 6. 値（DS-05 5 章、6 章）。1 値 1 行。試験ごとのパーティション。監査証跡はトリガが書く
-- ---------------------------------------------------------------------
CREATE SEQUENCE item_data_id_seq AS bigint;
CREATE TABLE item_data (
  study_id         bigint NOT NULL,
  id               bigint NOT NULL DEFAULT nextval('item_data_id_seq'),
  form_instance_id bigint NOT NULL,
  group_oid        text NOT NULL,
  row_no           integer NOT NULL,
  item_oid         text NOT NULL,
  value            text,
  value_num        numeric,
  value_date_lo    date,
  value_date_hi    date,
  state            text NOT NULL DEFAULT 'value',
  source           text NOT NULL DEFAULT 'entry',
  version          integer NOT NULL DEFAULT 1,
  entered_by       bigint NOT NULL REFERENCES users (id),
  entered_at       timestamptz NOT NULL DEFAULT now(),
  updated_by       bigint NOT NULL REFERENCES users (id),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (study_id, id),
  CONSTRAINT id_unique UNIQUE (study_id, form_instance_id, group_oid, row_no, item_oid),
  CONSTRAINT id_row_fk FOREIGN KEY (study_id, form_instance_id, group_oid, row_no)
    REFERENCES item_group_rows (study_id, form_instance_id, group_oid, row_no),
  CONSTRAINT id_item_oid CHECK (item_oid ~ '^[A-Z][A-Z0-9_]{0,31}$'),
  CONSTRAINT id_state CHECK (state IN ('value', 'not_done')),
  CONSTRAINT id_source CHECK (source IN ('entry', 'derived', 'system', 'test_data')),
  CONSTRAINT id_not_done_empty CHECK (state = 'value' OR (value IS NULL AND value_num IS NULL AND value_date_lo IS NULL)),
  CONSTRAINT id_value_len CHECK (value IS NULL OR char_length(value) BETWEEN 1 AND 4000),
  CONSTRAINT id_value_index CHECK (value IS NOT NULL OR (value_num IS NULL AND value_date_lo IS NULL)),
  CONSTRAINT id_date_pair CHECK ((value_date_lo IS NULL) = (value_date_hi IS NULL) AND coalesce(value_date_lo <= value_date_hi, true)),
  CONSTRAINT id_version CHECK (version >= 1)
) PARTITION BY LIST (study_id);
CREATE INDEX item_data_item ON item_data (study_id, item_oid);

CREATE FUNCTION item_data_before_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  f         record;
  c         record;
  v_removed timestamptz;
  v_found   boolean;
  v_item    jsonb;
  v_no_reason boolean;
  v_system  boolean := edc_ctx('channel') = 'system';
BEGIN
  SELECT fi.event_instance_id, fi.form_oid INTO f FROM form_instances fi
   WHERE fi.study_id = NEW.study_id AND fi.id = NEW.form_instance_id;                 -- RLS
  IF NOT FOUND THEN
    RAISE EXCEPTION 'item_data: フォーム % は現在の試験スコープにありません', NEW.form_instance_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- 経路 system（ワーカー）が書けるのは、公開・UAT 展開の後の自動計算のやり直し（DS-11 8.3）だけ: 今の版で derivation のある項目に、
  -- source = derived の値を書く。人・テストデータが入れた値（entry・system）は書き換えない（UAT のテストデータの自動計算の値は書き換える）
  IF v_system AND (NEW.source IS DISTINCT FROM 'derived'
                   OR (TG_OP = 'UPDATE' AND OLD.source NOT IN ('derived', 'test_data'))
                   OR NOT EXISTS (SELECT 1 FROM jsonb_array_elements(edc_group_def(NEW.study_id, f.form_oid, NEW.group_oid) -> 'items') i
                                   WHERE i ->> 'oid' = NEW.item_oid AND i ? 'derivation')) THEN
    RAISE EXCEPTION 'item_data: 経路 system が書けるのは自動計算の項目の値（source = derived）だけです（DS-11 8.3、URS-DAT-006）'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO c FROM edc_entry_context(NEW.study_id, f.event_instance_id, v_system);
  SELECT r.removed_at, true INTO v_removed, v_found FROM item_group_rows r
   WHERE r.study_id = NEW.study_id AND r.form_instance_id = NEW.form_instance_id
     AND r.group_oid = NEW.group_oid AND r.row_no = NEW.row_no;
  IF v_removed IS NOT NULL THEN
    RAISE EXCEPTION 'item_data: 削除した行の値は変えられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  -- 発生源: MCP は UAT のテストデータだけ。画面からテストデータの印は付けられない（DS-05 5.2）
  IF edc_ctx('channel') = 'mcp' THEN
    NEW.source := 'test_data';
  ELSIF NEW.source = 'test_data' THEN
    RAISE EXCEPTION 'item_data: test_data は MCP のテストデータだけです' USING ERRCODE = 'check_violation';
  END IF;

  SELECT i INTO v_item FROM jsonb_array_elements(edc_group_def(NEW.study_id, f.form_oid, NEW.group_oid) -> 'items') i
   WHERE i ->> 'oid' = NEW.item_oid;
  v_no_reason := coalesce(char_length(btrim(edc_ctx('reason'))), 0) < 2;
  -- 入力必須の項目を未実施にするには、一時保存でも理由が要る（DS-05 決定 13。入力必須でない項目は要らない）
  IF NEW.state = 'not_done' AND (TG_OP = 'INSERT' OR OLD.state <> 'not_done') AND v_no_reason
     AND coalesce((v_item ->> 'required')::boolean, false) THEN
    RAISE EXCEPTION 'item_data: 入力必須の項目 % を未実施にするには理由が要ります', NEW.item_oid USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF v_item IS NULL THEN
      RAISE EXCEPTION 'item_data: 項目 %.% は項目グループ % にありません', f.form_oid, NEW.item_oid, NEW.group_oid
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.version := 1;
    NEW.entered_by := edc_current_user_id();
    NEW.entered_at := now();
  ELSE
    IF NEW.value IS NOT DISTINCT FROM OLD.value AND NEW.state IS NOT DISTINCT FROM OLD.state THEN
      RETURN NULL;                                     -- 値が変わらなければ何もしない（記録も残さない）
    END IF;
    -- 保存済みの値を変えるには、フォーム（行ごとのフォームの繰り返しの行は行）を一度でも入力完了にしていれば変更理由が要る
    -- （一時保存の間は要らない。DS-05 決定 13、URS-DAT-003）
    IF v_no_reason AND edc_change_reason_required(NEW.study_id, NEW.form_instance_id, NEW.group_oid, NEW.row_no) THEN
      RAISE EXCEPTION 'item_data: 入力完了にした後の保存済みの値を変えるには変更理由が要ります（URS-DAT-003）' USING ERRCODE = 'check_violation';
    END IF;
    NEW.version := OLD.version + 1;
    NEW.entered_by := OLD.entered_by;
    NEW.entered_at := OLD.entered_at;
  END IF;
  NEW.updated_by := edc_current_user_id();
  NEW.updated_at := now();
  RETURN NEW;
END $$;

-- 監査証跡（DS-05 決定 5、12 章）。自動計算・システムの値は発生源 system（人の操作のときだけ変えられる。DS-01 7.3）
CREATE FUNCTION item_data_after_write() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  f record;
BEGIN
  SELECT fi.form_oid, fi.entry_status, ei.event_oid, ei.subject_id INTO f
    FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
   WHERE fi.study_id = NEW.study_id AND fi.id = NEW.form_instance_id;
  PERFORM audit_append(NEW.study_id, jsonb_build_array(jsonb_build_object(
    'action',      CASE TG_OP WHEN 'INSERT' THEN 'item_data.create' ELSE 'item_data.update' END,
    'target_type', 'item_data',
    'target_id',   NEW.id,
    'target_ref',  NEW.group_oid,
    'subject_id',  f.subject_id,
    'event_oid',   f.event_oid,
    'form_oid',    f.form_oid,
    'item_oid',    NEW.item_oid,
    'row_no',      NEW.row_no,
    'old_value',   CASE WHEN TG_OP = 'UPDATE' THEN jsonb_build_object('value', OLD.value, 'state', OLD.state, 'version', OLD.version) END,
    'new_value',   jsonb_build_object('value', NEW.value, 'state', NEW.state, 'source', NEW.source, 'version', NEW.version),
    'reason',      edc_ctx('reason'),
    'origin',      CASE WHEN NEW.source IN ('derived', 'system') AND edc_ctx('origin') = 'human' THEN 'system' END)));
  -- 入力完了のフォームの、症例の日付・終了理由の項目が変わったら、症例の状態と日付を決め直す（6b）
  IF f.entry_status = 'complete' AND edc_subject_date_items(NEW.study_id) ? (f.form_oid || '.' || NEW.item_oid) THEN
    PERFORM edc_subject_sync(NEW.study_id, f.subject_id, f.form_oid, f.event_oid);
  END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER item_data_before_write BEFORE INSERT OR UPDATE ON item_data
  FOR EACH ROW EXECUTE FUNCTION item_data_before_write();
CREATE TRIGGER item_data_after_write AFTER INSERT OR UPDATE ON item_data
  FOR EACH ROW EXECUTE FUNCTION item_data_after_write();
CREATE TRIGGER item_data_no_delete BEFORE DELETE ON item_data
  FOR EACH ROW EXECUTE FUNCTION edc_reject_delete_unless_owner();
CREATE TRIGGER item_data_no_truncate BEFORE TRUNCATE ON item_data
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- パーティションの登録と、既存の試験（全体を含む）の区画
INSERT INTO edc_partitioned_tables (table_name, append_only) VALUES ('item_group_rows', false), ('item_data', false);
SELECT edc_create_partitions_for_table('item_group_rows');
SELECT edc_create_partitions_for_table('item_data');

-- ---------------------------------------------------------------------
-- 6b. 症例の日付と状態をフォームから決める（DS-05 4.2、決定 11。2026-12-14 のユーザーの決定）。
--     spec の study.subjects の treatment_end（治療終了日の項目）・observation_end（観察終了日・終了理由・完了とするコード・
--     同意撤回日の項目）のフォームを入力完了にする・取り消す・入力完了の後に値を直すと、症例の状態（治療終了（観察中）・
--     完了・中止）と日付（treatment_ended_on・ended_on・consent_withdrawn_on）をそのフォームの値から決め直す。
--     使う値は入力完了のフォームのものだけ。スクリーニング中・スクリーニング脱落の症例は変えない（組み入れたときに決める）。
--     割付のある試験では、割付の前の症例を治療終了にしない（割付の後に決める）。consent_date（同意取得日）は表示だけで、状態は変えない
-- ---------------------------------------------------------------------
-- 症例の日付・終了理由に使う項目（'FORM.ITEM' の配列。consent_date は含めない）。治療終了日のある試験の群ごとの割付の群の項目も
-- （割付のない群の症例は割付を待たずに治療終了になるため、群の値の入力完了・修正でも決め直す。DS-09 決定 22）
CREATE FUNCTION edc_subject_date_items(p_study_id bigint) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(x) FILTER (WHERE x IS NOT NULL), '[]'::jsonb)
    FROM (SELECT sp #> '{study,subjects}' AS c, sp #> '{randomizations,cohort_item}' AS ci
            FROM (SELECT edc_study_spec(p_study_id) AS sp) z) s
   CROSS JOIN LATERAL (VALUES (s.c -> 'treatment_end'), (s.c #> '{observation_end,date}'), (s.c #> '{observation_end,reason}'),
                              (s.c #> '{observation_end,withdrawal_date}'),
                              (CASE WHEN s.c ? 'treatment_end' THEN s.ci END)) v(x)
$$;

-- 症例の項目の値（p_ref は 'FORM.ITEM'。繰り返さない項目グループの項目。spec の検査が 1 つの繰り返さない Visit のフォームに限る）。
-- p_complete_only が真なら入力完了のフォームの値だけ。value_date は日付として読める値（部分日付は NULL）
CREATE FUNCTION edc_subject_item_value(p_study_id bigint, p_subject_id bigint, p_ref text, p_complete_only boolean DEFAULT true)
RETURNS TABLE (value text, value_date date, entry_status text, form_instance_id bigint, event_oid text)
LANGUAGE sql STABLE AS $$
  SELECT d.value, CASE WHEN d.value_date_lo = d.value_date_hi THEN d.value_date_lo END, fi.entry_status, fi.id, ei.event_oid
    FROM event_instances ei
    JOIN form_instances fi ON fi.study_id = ei.study_id AND fi.event_instance_id = ei.id AND fi.form_oid = split_part(p_ref, '.', 1)
    JOIN item_data d ON d.study_id = fi.study_id AND d.form_instance_id = fi.id AND d.item_oid = split_part(p_ref, '.', 2)
                    AND d.state = 'value' AND d.value IS NOT NULL
   WHERE ei.study_id = p_study_id AND ei.subject_id = p_subject_id
     AND (NOT p_complete_only OR fi.entry_status = 'complete')
   ORDER BY ei.id DESC, d.row_no
   LIMIT 1
$$;

-- 割付の一覧（DS-09 決定 22・23。2026-12-17）。割付が 1 つの試験は spec の randomization（id R1、群によらずすべての症例）、複数の割付は
-- randomizations.list（群ごとの割付の群は CRF の項目 randomizations.cohort_item の値。2 段目からは同じ症例の再割付で、対象は target）。
-- cohorts は群の項目のある試験の 1 段目だけ（ほかは null）、target は 2 段目からだけ（ほかは null）。
-- spec_lint.py の rand_designs・EdcSpec::Randomizations と同じ形・同じ順
CREATE FUNCTION edc_rand_designs(p_spec jsonb)
RETURNS TABLE (rand_id text, stage integer, cohorts text[], design jsonb, n integer, target jsonb)
LANGUAGE sql IMMUTABLE AS $$
  SELECT 'R1', 1, NULL::text[], p_spec -> 'randomization', 1, NULL::jsonb
   WHERE jsonb_typeof(p_spec -> 'randomization') = 'object'
  UNION ALL
  SELECT e ->> 'id', st.stage,
         CASE WHEN p_spec #>> '{randomizations,cohort_item}' IS NOT NULL AND st.stage = 1
              THEN ARRAY(SELECT jsonb_array_elements_text(CASE WHEN jsonb_typeof(e -> 'cohorts') = 'array' THEN e -> 'cohorts' ELSE '[]' END))
         END,
         e, t.n::integer, CASE WHEN st.stage > 1 THEN coalesce(e -> 'target', '{}') END
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_spec -> 'randomization') IS DISTINCT FROM 'object'
                                    AND jsonb_typeof(p_spec #> '{randomizations,list}') = 'array'
                                   THEN p_spec #> '{randomizations,list}' ELSE '[]' END) WITH ORDINALITY t(e, n)
   CROSS JOIN LATERAL (SELECT coalesce((e ->> 'stage')::integer, 1) AS stage) st
$$;

-- 症例の群の値（群の項目。DS-09 決定 22）。その症例のそのフォームの最も新しい記録の繰り返さないグループの値（割付因子と同じ選び方。
-- 群が決まるまで割付の Visit は分からないため、割付の Visit を先にしない）。complete はその記録が入力完了か。
-- 記録・値がなければ行なし。値が未入力・未実施なら value は null
CREATE FUNCTION edc_subject_cohort(p_study_id bigint, p_subject_id bigint, p_item text)
RETURNS TABLE (value text, complete boolean, form_instance_id bigint, item_data_id bigint, version integer)
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN d.state = 'value' THEN d.value END, fi.entry_status = 'complete', fi.id, d.id, d.version
    FROM (SELECT fi.id, fi.entry_status
            FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
           WHERE fi.study_id = p_study_id AND ei.subject_id = p_subject_id AND fi.form_oid = split_part(p_item, '.', 1)
           ORDER BY fi.id DESC LIMIT 1) fi
    LEFT JOIN LATERAL (
      SELECT d.id, d.state, d.value, d.version
        FROM item_data d JOIN item_group_rows gr ON gr.study_id = d.study_id AND gr.form_instance_id = d.form_instance_id
                                                AND gr.group_oid = d.group_oid AND gr.row_no = d.row_no
       WHERE d.study_id = p_study_id AND d.form_instance_id = fi.id AND d.row_no = 1 AND d.item_oid = split_part(p_item, '.', 2)
         AND gr.removed_at IS NULL
         AND d.group_oid IN (SELECT g ->> 'oid' FROM jsonb_array_elements(coalesce(edc_form_def(p_study_id, split_part(p_item, '.', 1))
                                                                                    -> 'item_groups', '[]')) g
                              WHERE NOT coalesce((g ->> 'repeating')::boolean, false))
       LIMIT 1) d ON true
$$;

-- 症例に当たる 1 段目の割付（DS-09 決定 22）。kind: none = 割付のない試験、design = 割付 rand_id（design はその割付）、
-- pending = 群の項目が入力完了でない（群が決まらないため割り付けられない）、unrandomized = 群に割付がない（割付なしの群）。
-- cohort は群の値、cohort_rec は割付の記録に残す群の項目の値（{item, value, fi, id, v}。群の項目のない試験は null）。
-- 2 段目からの割付（再割付。決定 23）は 09 の edc_subject_rand_next（前の段の群を読むため所有者の権限）
CREATE FUNCTION edc_subject_rand_target(p_study_id bigint, p_subject_id bigint, p_spec jsonb DEFAULT NULL,
                                        OUT kind text, OUT rand_id text, OUT design jsonb, OUT cohort text, OUT cohort_rec jsonb)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_spec jsonb := coalesce(p_spec, edc_study_spec(p_study_id));
  v_item text;
  c      record;
BEGIN
  IF jsonb_typeof(v_spec -> 'randomization') = 'object' THEN
    kind := 'design';
    rand_id := 'R1';
    design := v_spec -> 'randomization';
    RETURN;
  END IF;
  v_item := v_spec #>> '{randomizations,cohort_item}';
  IF NOT EXISTS (SELECT 1 FROM edc_rand_designs(v_spec)) THEN
    kind := 'none';
    RETURN;
  END IF;
  IF v_item IS NULL THEN
    -- 群に分けない複数の割付（再割付だけ。決定 23）: 1 段目の割付はすべての症例
    SELECT d.rand_id, d.design INTO rand_id, design FROM edc_rand_designs(v_spec) d WHERE d.stage = 1 ORDER BY d.n LIMIT 1;
    kind := CASE WHEN rand_id IS NULL THEN 'none' ELSE 'design' END;
    RETURN;
  END IF;
  SELECT * INTO c FROM edc_subject_cohort(p_study_id, p_subject_id, v_item);
  IF NOT FOUND OR NOT c.complete OR c.value IS NULL THEN
    kind := 'pending';
    RETURN;
  END IF;
  cohort := c.value;
  cohort_rec := jsonb_build_object('item', v_item, 'value', c.value, 'fi', c.form_instance_id, 'id', c.item_data_id, 'v', c.version);
  SELECT d.rand_id, d.design INTO rand_id, design FROM edc_rand_designs(v_spec) d
   WHERE d.stage = 1 AND c.value = ANY (d.cohorts) ORDER BY d.n LIMIT 1;
  kind := CASE WHEN rand_id IS NULL THEN 'unrandomized' ELSE 'design' END;
END $$;

-- フォームから決めた状態と日付。設定のない試験・スクリーニング中・脱落の症例は今の値のまま
CREATE FUNCTION edc_subject_derive(p_study_id bigint, p_subject_id bigint,
                                   OUT status text, OUT treatment_ended_on date, OUT ended_on date, OUT consent_withdrawn_on date)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  s        record;
  v_spec   jsonb := edc_study_spec(p_study_id);
  c        jsonb := v_spec #> '{study,subjects}';
  o        jsonb := v_spec #> '{study,subjects,observation_end}';
  v_reason text;
BEGIN
  SELECT su.status, su.randomized_on, su.treatment_ended_on, su.ended_on, su.consent_withdrawn_on INTO s
    FROM subjects su WHERE su.study_id = p_study_id AND su.id = p_subject_id;
  status := s.status;
  treatment_ended_on := s.treatment_ended_on;
  ended_on := s.ended_on;
  consent_withdrawn_on := s.consent_withdrawn_on;
  IF s.status IS NULL OR s.status IN ('screening', 'screen_failed') OR NOT (coalesce(c ? 'treatment_end', false) OR o IS NOT NULL) THEN
    RETURN;
  END IF;
  treatment_ended_on := NULL;
  -- 治療終了日は割付の後（割付のない試験・割付のない群の症例（DS-09 決定 22）は割付を待たない）
  IF c ? 'treatment_end'
     AND (s.randomized_on IS NOT NULL OR (edc_subject_rand_target(p_study_id, p_subject_id, v_spec)).kind IN ('none', 'unrandomized')) THEN
    SELECT v.value_date INTO treatment_ended_on FROM edc_subject_item_value(p_study_id, p_subject_id, c ->> 'treatment_end') v;
  END IF;
  IF o IS NOT NULL THEN
    consent_withdrawn_on := NULL;
    SELECT v.value_date INTO ended_on FROM edc_subject_item_value(p_study_id, p_subject_id, o ->> 'date') v;
    IF ended_on IS NOT NULL THEN
      SELECT v.value INTO v_reason FROM edc_subject_item_value(p_study_id, p_subject_id, o ->> 'reason') v;
      status := CASE WHEN coalesce(o -> 'completed' ? v_reason, false) THEN 'completed' ELSE 'discontinued' END;
      IF status = 'discontinued' AND o ? 'withdrawal_date' THEN
        SELECT v.value_date INTO consent_withdrawn_on FROM edc_subject_item_value(p_study_id, p_subject_id, o ->> 'withdrawal_date') v;
      END IF;
      RETURN;
    END IF;
  ELSIF s.status IN ('completed', 'discontinued') THEN
    RETURN;                                            -- 完了・中止は画面で（治療終了日だけフォームから）
  END IF;
  status := CASE WHEN treatment_ended_on IS NOT NULL THEN 'treatment_ended'
                 WHEN s.randomized_on IS NOT NULL THEN 'randomized' ELSE 'enrolled' END;
END $$;

-- 決め直して、違えば症例を変える（監査証跡 subject.status_sync。発生源は人の操作のときシステム）。日付の前後と未来の日付は
-- どの項目の値かが分かる言葉で断る（SUBJECT_DATES。フォームの入力完了・修正も取り消される）
CREATE FUNCTION edc_subject_sync(p_study_id bigint, p_subject_id bigint, p_form_oid text DEFAULT NULL, p_event_oid text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  s       record;
  d       record;
  c       jsonb := edc_study_spec(p_study_id) #> '{study,subjects}';
  v_today date;
  v_use   text;
  v_te    text;
  v_oe    text;
  v_wd    text;
BEGIN
  SELECT su.*, ss.timezone INTO s
    FROM subjects su JOIN study_sites ss ON ss.study_id = su.study_id AND ss.id = su.study_site_id
   WHERE su.study_id = p_study_id AND su.id = p_subject_id
     FOR NO KEY UPDATE OF su;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  d := edc_subject_derive(p_study_id, p_subject_id);
  IF (d.status, d.treatment_ended_on, d.ended_on, d.consent_withdrawn_on)
     IS NOT DISTINCT FROM (s.status, s.treatment_ended_on, s.ended_on, s.consent_withdrawn_on) THEN
    RETURN;
  END IF;
  v_today := (now() AT TIME ZONE s.timezone)::date;
  v_te := c ->> 'treatment_end';
  v_oe := c #>> '{observation_end,date}';
  v_wd := c #>> '{observation_end,withdrawal_date}';
  IF d.treatment_ended_on < s.enrolled_on THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 治療終了日（% の %）が登録日（%）より前です', v_te, d.treatment_ended_on, s.enrolled_on
      USING ERRCODE = 'check_violation';
  ELSIF d.treatment_ended_on < s.randomized_on THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 治療終了日（% の %）が割付日（%）より前です', v_te, d.treatment_ended_on, s.randomized_on
      USING ERRCODE = 'check_violation';
  ELSIF NOT s.is_test AND d.treatment_ended_on > v_today THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 治療終了日（% の %）が未来の日付です', v_te, d.treatment_ended_on USING ERRCODE = 'check_violation';
  ELSIF d.ended_on < s.enrolled_on THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 観察終了日（% の %）が登録日（%）より前です', v_oe, d.ended_on, s.enrolled_on
      USING ERRCODE = 'check_violation';
  ELSIF d.ended_on < d.treatment_ended_on THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 観察終了日（% の %）が治療終了日（%）より前です', v_oe, d.ended_on, d.treatment_ended_on
      USING ERRCODE = 'check_violation';
  ELSIF NOT s.is_test AND d.ended_on > v_today THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 観察終了日（% の %）が未来の日付です', v_oe, d.ended_on USING ERRCODE = 'check_violation';
  ELSIF d.consent_withdrawn_on < s.enrolled_on THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 同意撤回日（% の %）が登録日（%）より前です', v_wd, d.consent_withdrawn_on, s.enrolled_on
      USING ERRCODE = 'check_violation';
  ELSIF NOT s.is_test AND d.consent_withdrawn_on > v_today THEN
    RAISE EXCEPTION 'SUBJECT_DATES: 同意撤回日（% の %）が未来の日付です', v_wd, d.consent_withdrawn_on USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('edc.subject_sync', p_subject_id::text, true);
  UPDATE subjects
     SET status = d.status, treatment_ended_on = d.treatment_ended_on, ended_on = d.ended_on, consent_withdrawn_on = d.consent_withdrawn_on,
         lock_version = lock_version + 1
   WHERE study_id = p_study_id AND id = p_subject_id
  RETURNING withdrawal_data_use INTO v_use;
  PERFORM set_config('edc.subject_sync', '', true);
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'subject.status_sync', 'target_type', 'subject', 'target_id', p_subject_id, 'target_ref', s.subject_no,
    'subject_id', p_subject_id, 'event_oid', p_event_oid, 'form_oid', p_form_oid,
    'old_value', jsonb_strip_nulls(jsonb_build_object('status', s.status, 'treatment_ended_on', s.treatment_ended_on, 'ended_on', s.ended_on,
                                                      'consent_withdrawn_on', s.consent_withdrawn_on, 'withdrawal_data_use', s.withdrawal_data_use)),
    'new_value', jsonb_strip_nulls(jsonb_build_object('status', d.status, 'treatment_ended_on', d.treatment_ended_on, 'ended_on', d.ended_on,
                                                      'consent_withdrawn_on', d.consent_withdrawn_on, 'withdrawal_data_use', v_use)),
    'origin', CASE WHEN edc_ctx('origin') = 'human' THEN 'system' END)));
END $$;

-- フォームの入力完了・取り消し
CREATE FUNCTION form_instances_subject_sync() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  c record;
BEGIN
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(edc_subject_date_items(NEW.study_id)) x WHERE split_part(x, '.', 1) = NEW.form_oid) THEN
    SELECT ei.subject_id, ei.event_oid INTO c FROM event_instances ei WHERE ei.study_id = NEW.study_id AND ei.id = NEW.event_instance_id;
    PERFORM edc_subject_sync(NEW.study_id, c.subject_id, NEW.form_oid, c.event_oid);
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER form_instances_subject_sync AFTER UPDATE OF entry_status ON form_instances
  FOR EACH ROW WHEN (OLD.entry_status IS DISTINCT FROM NEW.entry_status) EXECUTE FUNCTION form_instances_subject_sync();

-- 組み入れ・割付・訂正の後（スクリーニング中に入力完了にしたフォーム、割付の前の治療終了のフォームをここで反映する）
CREATE FUNCTION subjects_after_status() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF coalesce(current_setting('edc.subject_sync', true), '') IS DISTINCT FROM NEW.id::text
     AND NEW.status IN ('enrolled', 'randomized', 'treatment_ended') THEN
    PERFORM edc_subject_sync(NEW.study_id, NEW.id);
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER subjects_after_status AFTER UPDATE OF status ON subjects
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION subjects_after_status();

-- ---------------------------------------------------------------------
-- 7. UAT のテスト症例の削除（DS-05 11 章）
-- ---------------------------------------------------------------------
-- 症例に属する表（study_id・subject_id 列を持ち、DELETE は所有者だけ）。DS-06 以降のモジュールが登録する。
-- テスト症例の削除は、ここに登録した表の行を purge_order の大きい順に先に消す
CREATE TABLE edc_subject_dependents (
  table_name  text PRIMARY KEY,
  purge_order integer NOT NULL UNIQUE,
  CONSTRAINT esd_name CHECK (table_name ~ '^[a-z][a-z0-9_]{0,62}$')
);
COMMENT ON TABLE edc_subject_dependents IS '症例に属する表の登録（テスト症例の削除が先に消す）。マイグレーションだけが書く';

CREATE FUNCTION uat_purge_test_subjects(p_study_id bigint) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  n_items    bigint;
  n_subjects integer;
  t          text;
BEGIN
  IF edc_env() NOT IN ('uat', 'dev') THEN
    RAISE EXCEPTION 'uat_purge_test_subjects: テスト症例の削除は UAT でだけ行えます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'uat_purge_test_subjects: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- 後続のモジュールの表（判定・クエリなど）を先に消す
  FOR t IN SELECT d.table_name FROM edc_subject_dependents d ORDER BY d.purge_order DESC LOOP
    EXECUTE format('DELETE FROM public.%I x USING subjects s
                     WHERE x.study_id = $1 AND s.study_id = $1 AND s.id = x.subject_id AND s.is_test', t)
      USING p_study_id;
  END LOOP;
  -- 子から順に消す（値 → 行 → フォーム → Visit → 症例）
  DELETE FROM item_data d
   USING form_instances fi, event_instances ei, subjects s
   WHERE d.study_id = p_study_id AND fi.study_id = p_study_id AND fi.id = d.form_instance_id
     AND ei.study_id = p_study_id AND ei.id = fi.event_instance_id
     AND s.study_id = p_study_id AND s.id = ei.subject_id AND s.is_test;
  GET DIAGNOSTICS n_items = ROW_COUNT;
  DELETE FROM item_group_rows r
   USING form_instances fi, event_instances ei, subjects s
   WHERE r.study_id = p_study_id AND fi.study_id = p_study_id AND fi.id = r.form_instance_id
     AND ei.study_id = p_study_id AND ei.id = fi.event_instance_id
     AND s.study_id = p_study_id AND s.id = ei.subject_id AND s.is_test;
  DELETE FROM form_instances fi
   USING event_instances ei, subjects s
   WHERE fi.study_id = p_study_id AND ei.study_id = p_study_id AND ei.id = fi.event_instance_id
     AND s.study_id = p_study_id AND s.id = ei.subject_id AND s.is_test;
  DELETE FROM event_instances ei USING subjects s
   WHERE ei.study_id = p_study_id AND s.study_id = p_study_id AND s.id = ei.subject_id AND s.is_test;
  DELETE FROM subjects s WHERE s.study_id = p_study_id AND s.is_test;
  GET DIAGNOSTICS n_subjects = ROW_COUNT;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'subject.uat_purge', 'target_type', 'study', 'target_id', p_study_id,
    'new_value', jsonb_build_object('subjects', n_subjects, 'item_data', n_items))));
  RETURN n_subjects;
END $$;

-- ---------------------------------------------------------------------
-- 8. RLS（試験に属する表）。edc_environment・subject_counters は試験に属さない
-- ---------------------------------------------------------------------
ALTER TABLE subjects ENABLE ROW LEVEL SECURITY;
ALTER TABLE subjects FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON subjects
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE event_instances ENABLE ROW LEVEL SECURITY;
ALTER TABLE event_instances FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON event_instances
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE form_instances ENABLE ROW LEVEL SECURITY;
ALTER TABLE form_instances FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON form_instances
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE item_group_rows ENABLE ROW LEVEL SECURITY;
ALTER TABLE item_group_rows FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON item_group_rows
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE item_data ENABLE ROW LEVEL SECURITY;
ALTER TABLE item_data FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON item_data
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

-- ---------------------------------------------------------------------
-- 9. 権限。DELETE は与えない。randomized_on の更新は DS-09 で与える。edc_unblinded は症例の読み取りだけ
-- ---------------------------------------------------------------------
GRANT SELECT ON edc_environment TO edc_app, edc_unblinded;
GRANT SELECT, INSERT ON subjects, event_instances, form_instances, item_group_rows, item_data TO edc_app;
GRANT UPDATE (status, eligibility_confirmed_on, treatment_ended_on, ended_on, consent_withdrawn_on, lock_version) ON subjects TO edc_app;
GRANT UPDATE (entry_status, updated_by, updated_at, lock_version) ON form_instances TO edc_app;
GRANT UPDATE (removed_by, removed_at, remove_reason, entry_status) ON item_group_rows TO edc_app;
GRANT UPDATE (value, value_num, value_date_lo, value_date_hi, state, source, version, updated_by, updated_at) ON item_data TO edc_app;
GRANT USAGE ON SEQUENCE subjects_id_seq, event_instances_id_seq, form_instances_id_seq,
                        item_group_rows_id_seq, item_data_id_seq TO edc_app;
GRANT SELECT ON subjects TO edc_unblinded;
GRANT EXECUTE ON FUNCTION edc_env(), edc_study_spec(bigint), edc_study_review(bigint), edc_study_version_id(bigint), edc_study_setting(bigint, text[]),
                          edc_event_def(bigint, text), edc_form_def(bigint, text), edc_group_def(bigint, text, text),
                          edc_next_subject_seq(bigint, bigint), edc_entry_context(bigint, bigint, boolean),
                          uat_purge_test_subjects(bigint), subject_transfer(bigint, bigint, bigint, bigint, text),
                          event_instance_close(bigint, bigint), edc_subject_date_items(bigint),
                          edc_subject_item_value(bigint, bigint, text, boolean), edc_subject_derive(bigint, bigint),
                          edc_rand_designs(jsonb), edc_subject_cohort(bigint, bigint, text),
                          edc_subject_rand_target(bigint, bigint, jsonb), edc_rand_dates_check(date, jsonb),
                          edc_subject_sync(bigint, bigint, text, text), edc_form_row_level(bigint, text, text),
                          edc_form_rows_status(bigint, bigint), edc_form_rows_sync(bigint, bigint),
                          edc_change_reason_required(bigint, bigint, text, integer) TO edc_app;
GRANT EXECUTE ON FUNCTION edc_env(), edc_rand_designs(jsonb) TO edc_unblinded;  -- edc_rand_designs は再計算用の記録のビュー（09）から

COMMIT;
RESET ROLE;
