-- =====================================================================
-- 09_randomization.sql  割付（DS-09）: 割付の記録・群・割付表・緊急キーオープン・不一致・リプレイ検証・シミュレーション
--
-- 実行: 08_mcp.sql の後に、edc_migrator で接続し SET ROLE edc_owner の下で。
-- 対象: PostgreSQL 17
-- 群（割付けた群・乱数値・割付数・不均衡スコア・割付表）は unblinded スキーマに置き、edc_app には権限を与えない（URS-RND-008）。
-- 割付は rand_allocate（SECURITY DEFINER）の中で計算し、呼び出し元には割付番号・割付順・割付日だけを返す（DS-09 決定 5）。
-- 選び方の計算は整数と有限小数の厳密な計算で行う（割り算で丸めない。DS-09 5.2）。
-- エラーの SQLSTATE: 23514 = 規則違反（設計の誤り・水準・入力の形）、42501 = 権限・経路、
--                    55000 = 状態が合わない（前提条件・割付済み・設計の変更・割付表が尽きた）
--   メッセージの先頭が DS-09 14 章のコード（RANDOMIZATION_NOT_CONFIGURED など）。画面はこれで文言を選ぶ。
-- =====================================================================
\set ON_ERROR_STOP on
SET ROLE edc_owner;
SET client_min_messages = warning;
BEGIN;

-- ---------------------------------------------------------------------
-- 0. 計算の部品（アプリには与えない）
-- ---------------------------------------------------------------------
-- 48 ビットの乱数（gen_random_uuid() の先頭 12 桁＝乱数部分。DS-09 5.2）。0〜2^48−1
CREATE FUNCTION rand_u48() RETURNS bigint
LANGUAGE sql VOLATILE AS $$
  SELECT ('x' || lpad(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12), 16, '0'))::bit(64)::bigint
$$;

-- 重み付きの選択（DS-09 5.2）。(u − lo) × W < 累積ᵢ × span を満たす最初の i（1 から）。重み 0 の群は選ばれない
CREATE FUNCTION rand_pick(p_u numeric, p_lo numeric, p_span numeric, p_weights numeric[]) RETURNS integer
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  w numeric;
  c numeric := 0;
BEGIN
  SELECT sum(x) INTO w FROM unnest(p_weights) x;
  IF w IS NULL OR w <= 0 OR p_u < p_lo OR p_span <= 0 THEN
    RAISE EXCEPTION 'rand_pick: 引数が不正です' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  FOR i IN 1 .. cardinality(p_weights) LOOP
    c := c + p_weights[i];
    IF (p_u - p_lo) * w < c * p_span THEN
      RETURN i;
    END IF;
  END LOOP;
  RAISE EXCEPTION 'rand_pick: 乱数が区間の外です' USING ERRCODE = 'invalid_parameter_value';
END $$;

-- 最小化法の因子ごとの不均衡の分子（DS-09 5.4）。x は割付比の最小公倍数 L を掛けた整数
--   range = max − min（分母 L）、marginal_sum = Σ|xⱼ − xⱼ'|（分母 L）、variance = K·Σx² − (Σx)²（分母 K(K−1)L²）
CREATE FUNCTION rand_imbalance(p_kind text, p_x numeric[]) RETURNS numeric
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_kind
           WHEN 'range' THEN (SELECT max(x) - min(x) FROM unnest(p_x) x)
           WHEN 'variance' THEN (SELECT count(*) * sum(x * x) - sum(x) * sum(x) FROM unnest(p_x) x)
           WHEN 'marginal_sum' THEN (SELECT coalesce(sum(abs(a.x - b.x)), 0)
                                       FROM unnest(p_x) WITH ORDINALITY a(x, i)
                                       JOIN unnest(p_x) WITH ORDINALITY b(x, i) ON a.i < b.i)
         END
$$;

-- ---------------------------------------------------------------------
-- 1. 因子の水準（DS-09 4.2、決定 10）。DB が評価できる形の条件だけ
--    <項目> <比較> <定数> [and ...]  /  <項目> in [<定数>, ...]
-- ---------------------------------------------------------------------
-- 値と定数の比較。数の定数は値を数として読んで比べ（数として読めなければ合わない）、文字列の定数は文字で比べる
CREATE FUNCTION edc_rand_cmp(p_value text, p_op text, p_const text) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  a numeric;
  b numeric;
  s text;
BEGIN
  IF p_value IS NULL THEN
    RETURN false;
  END IF;
  IF left(p_const, 1) = '''' THEN
    s := substr(p_const, 2, char_length(p_const) - 2);
    RETURN CASE p_op WHEN '==' THEN p_value = s COLLATE "C"  WHEN '!=' THEN p_value <> s COLLATE "C"
                     WHEN '<'  THEN p_value < s COLLATE "C"  WHEN '<=' THEN p_value <= s COLLATE "C"
                     WHEN '>'  THEN p_value > s COLLATE "C"  WHEN '>=' THEN p_value >= s COLLATE "C" END;
  END IF;
  IF btrim(p_value) !~ '^-?[0-9]+(\.[0-9]+)?$' THEN
    RETURN false;
  END IF;
  a := btrim(p_value)::numeric;
  b := p_const::numeric;
  RETURN CASE p_op WHEN '==' THEN a = b  WHEN '!=' THEN a <> b  WHEN '<' THEN a < b
                   WHEN '<=' THEN a <= b WHEN '>' THEN a > b    WHEN '>=' THEN a >= b END;
END $$;

-- 水準の条件を評価する。条件の形が違う・因子以外の項目を使うなら RANDOMIZATION_DESIGN_INVALID
CREATE FUNCTION edc_rand_cond(p_item text, p_cond text, p_value text) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  c_const CONSTANT text := '(-?[0-9]+(?:\.[0-9]+)?|''[^''|]*'')';   -- 文字列は EC-DSL と同じ一重引用符
  c_item  CONSTANT text := '([A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})';
  m    text[];
  part text;
  ok   boolean := true;
BEGIN
  IF p_cond IS NULL THEN
    RAISE EXCEPTION 'RANDOMIZATION_DESIGN_INVALID: 因子 % の水準に条件がありません', p_item USING ERRCODE = 'check_violation';
  END IF;
  m := regexp_match(p_cond, '^\s*' || c_item || '\s+in\s+\[(.*)\]\s*$');
  IF m IS NOT NULL THEN
    IF m[1] <> p_item OR m[2] !~ ('^\s*' || c_const || '(\s*,\s*' || c_const || ')*\s*$') THEN
      RAISE EXCEPTION 'RANDOMIZATION_DESIGN_INVALID: 因子 % の水準の条件（%）は使えない形です', p_item, p_cond USING ERRCODE = 'check_violation';
    END IF;
    RETURN EXISTS (SELECT 1 FROM regexp_matches(m[2], c_const, 'g') x WHERE edc_rand_cmp(p_value, '==', x[1]));
  END IF;
  FOREACH part IN ARRAY regexp_split_to_array(p_cond, '\s+and\s+') LOOP
    m := regexp_match(part, '^\s*' || c_item || '\s*(==|!=|<=|>=|<|>)\s*' || c_const || '\s*$');
    IF m IS NULL OR m[1] <> p_item THEN
      RAISE EXCEPTION 'RANDOMIZATION_DESIGN_INVALID: 因子 % の水準の条件（%）は使えない形です（因子の項目と定数の比較を and でつなぐか、in [...]）',
        p_item, p_cond USING ERRCODE = 'check_violation';
    END IF;
    ok := ok AND edc_rand_cmp(p_value, m[2], m[3]);
  END LOOP;
  RETURN ok;
END $$;

-- 値の水準。levels がなければ値そのもの。合う水準がちょうど 1 つでなければ null（呼び出し元が FACTOR_LEVEL_UNDETERMINED にする）
CREATE FUNCTION edc_rand_level(p_factor jsonb, p_value text) RETURNS text
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  v text[];
BEGIN
  IF p_value IS NULL THEN
    RETURN NULL;
  END IF;
  IF NOT p_factor ? 'levels' THEN
    RETURN CASE WHEN p_value ~ '\|' OR btrim(p_value) = '' THEN NULL ELSE p_value END;
  END IF;
  SELECT array_agg(l ->> 'code') INTO v FROM jsonb_array_elements(p_factor -> 'levels') l
   WHERE edc_rand_cond(p_factor ->> 'item', l ->> 'condition', p_value);
  RETURN CASE WHEN cardinality(v) = 1 THEN v[1] END;
END $$;

-- 設計の digest（DS-09 5.7）。割付の設計でない属性（群ごとの割付の id・stage・cohorts。決定 22）を除いた jsonb の文字列の SHA-256。
-- 割付が 1 つの randomization はこれらの属性を持たないため、前と同じ値になる
CREATE FUNCTION rand_design_digest(p_design jsonb) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT encode(sha256(convert_to((p_design - 'id' - 'stage' - 'cohorts' - 'target')::text, 'UTF8')), 'hex')
$$;

-- ---------------------------------------------------------------------
-- 2. 割付の設計の確認（DS-09 4.1、4.2）。spec_lint と同じ規則を DB でも確かめる
-- ---------------------------------------------------------------------
CREATE FUNCTION rand_check_design(r jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  v_method text := r ->> 'method';
  v_total  numeric := 0;
  v_codes  text[] := '{}';
  v_items  text[] := '{}';
  v_lcodes text[];
  v_p      numeric;
  a jsonb;
  b jsonb;
  f jsonb;
  l jsonb;
  v_msg text;
BEGIN
  IF r IS NULL OR jsonb_typeof(r) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'RANDOMIZATION_NOT_CONFIGURED: spec に randomization がありません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF v_method IS NULL OR v_method NOT IN ('permuted_block', 'stratified_block', 'minimization', 'list') THEN
    v_msg := format('方式 %s は使えません', coalesce(v_method, '(なし)'));
  ELSIF jsonb_typeof(r -> 'arms') IS DISTINCT FROM 'array' OR jsonb_array_length(r -> 'arms') < 2 THEN
    v_msg := '群（arms）は 2 つ以上必要です';
  ELSIF NOT coalesce(r ->> 'trigger_event', '') ~ '^[A-Z][A-Z0-9_]{0,19}$' THEN
    v_msg := 'trigger_event がありません';
  END IF;
  IF v_msg IS NULL THEN
    FOR a IN SELECT x FROM jsonb_array_elements(r -> 'arms') x LOOP
      IF coalesce(a ->> 'code', '') !~ '^[A-Z0-9]{1,8}$' OR (a ->> 'code') = ANY (v_codes) THEN
        v_msg := format('群のコード %s が不正か重複しています', coalesce(a ->> 'code', '(なし)'));
      ELSIF jsonb_typeof(a -> 'ratio') IS DISTINCT FROM 'number' THEN
        v_msg := format('群 %s の割付比は 1 以上の整数にしてください', a ->> 'code');
      ELSIF (a ->> 'ratio')::numeric < 1 OR (a ->> 'ratio')::numeric <> trunc((a ->> 'ratio')::numeric) THEN
        v_msg := format('群 %s の割付比は 1 以上の整数にしてください', a ->> 'code');
      END IF;
      EXIT WHEN v_msg IS NOT NULL;
      v_codes := v_codes || (a ->> 'code');
      v_total := v_total + (a ->> 'ratio')::numeric;
    END LOOP;
  END IF;
  IF v_msg IS NULL AND v_method IN ('permuted_block', 'stratified_block') THEN
    IF jsonb_typeof(r -> 'block_sizes') IS DISTINCT FROM 'array' OR jsonb_array_length(r -> 'block_sizes') = 0 THEN
      v_msg := 'ブロック法には block_sizes が必要です';
    ELSE
      FOR b IN SELECT x FROM jsonb_array_elements(r -> 'block_sizes') x LOOP
        IF jsonb_typeof(b) <> 'number' THEN
          v_msg := format('ブロックサイズ %s は整数にしてください', b);
          EXIT;
        END IF;
        IF (b #>> '{}')::numeric <> trunc((b #>> '{}')::numeric)
           OR (b #>> '{}')::numeric < 2 OR mod((b #>> '{}')::numeric, v_total) <> 0 THEN
          v_msg := format('ブロックサイズ %s が割付比の合計 %s の倍数ではありません', b, v_total);
          EXIT;
        END IF;
      END LOOP;
    END IF;
  END IF;
  IF v_msg IS NULL AND r ? 'factors' AND jsonb_typeof(r -> 'factors') <> 'array' THEN
    v_msg := 'factors は配列にしてください';
  END IF;
  IF v_msg IS NULL AND v_method IN ('stratified_block', 'minimization')
     AND coalesce(jsonb_array_length(CASE WHEN jsonb_typeof(r -> 'factors') = 'array' THEN r -> 'factors' END), 0) = 0 THEN
    v_msg := format('%s には因子（factors）が必要です', v_method);
  END IF;
  IF v_msg IS NULL THEN
    FOR f IN SELECT x FROM jsonb_array_elements(CASE WHEN jsonb_typeof(r -> 'factors') = 'array' THEN r -> 'factors' ELSE '[]' END) x LOOP
      IF coalesce(f ->> 'item', '') !~ '^[A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31}$' OR (f ->> 'item') = ANY (v_items)
         OR (f ->> 'item' LIKE 'SYS.%' AND f ->> 'item' !~ '^SYS\.(SITE|ARMCD[2-5]?)$') THEN
        v_msg := format('因子 %s が不正か重複しています（システム値は SYS.SITE と前の段の群 SYS.ARMCD・SYS.ARMCD2…だけ）',
                        coalesce(f ->> 'item', '(なし)'));
      ELSIF f ->> 'item' ~ '^SYS\.ARMCD' AND coalesce(nullif(substr(f ->> 'item', 10), '')::integer, 1)
                                              >= coalesce((r ->> 'stage')::integer, 1) THEN
        v_msg := format('因子 %s（前の段の群）は、その段より後の段の割付でだけ使えます（DS-09 決定 23）', f ->> 'item');
      ELSIF f ? 'weight' AND jsonb_typeof(f -> 'weight') <> 'number' THEN
        v_msg := format('因子 %s の重みは正の数にしてください', f ->> 'item');
      ELSIF f ? 'weight' AND (f ->> 'weight')::numeric <= 0 THEN
        v_msg := format('因子 %s の重みは正の数にしてください', f ->> 'item');
      ELSIF f ? 'levels' AND (jsonb_typeof(f -> 'levels') <> 'array' OR jsonb_array_length(f -> 'levels') = 0) THEN
        v_msg := format('因子 %s の levels が空です', f ->> 'item');
      END IF;
      EXIT WHEN v_msg IS NOT NULL;
      v_items := v_items || (f ->> 'item');
      IF f ? 'levels' THEN
        v_lcodes := '{}';
        FOR l IN SELECT x FROM jsonb_array_elements(f -> 'levels') x LOOP
          IF coalesce(l ->> 'code', '') = '' OR l ->> 'code' ~ '\|' OR (l ->> 'code') = ANY (v_lcodes) THEN
            v_msg := format('因子 %s の水準のコード %s が不正か重複しています（| は使えません）', f ->> 'item', coalesce(l ->> 'code', '(なし)'));
            EXIT;
          END IF;
          v_lcodes := v_lcodes || (l ->> 'code');
          PERFORM edc_rand_cond(f ->> 'item', l ->> 'condition', '0');     -- 条件の形の確認（形が違えばここで止まる）
        END LOOP;
        EXIT WHEN v_msg IS NOT NULL;
      END IF;
    END LOOP;
  END IF;
  -- 再割付の対象（決定 23）: 2 段目からだけ。条件は 1 つの項目の条件（形が違えばここで止まる）
  IF v_msg IS NULL AND r ? 'target' THEN
    IF coalesce((r ->> 'stage')::integer, 1) < 2 THEN
      v_msg := 'target（再割付の対象）は 2 段目からの割付だけに書けます';
    ELSIF coalesce(r #>> '{target,condition}', '') <> '' THEN
      PERFORM edc_rand_cond(substring(r #>> '{target,condition}' from '^\s*([A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})'),
                            r #>> '{target,condition}', '0');
    END IF;
  END IF;
  IF v_msg IS NULL AND v_method = 'minimization' THEN
    IF jsonb_typeof(r #> '{minimization,p_best}') IS DISTINCT FROM 'number' THEN
      v_msg := '最小化法には minimization.p_best が必要です';
    ELSE
      v_p := (r #>> '{minimization,p_best}')::numeric;
      IF v_p <= 0.5 OR v_p > 1 THEN
        v_msg := format('p_best（%s）は 0.5 より大きく 1 以下にしてください', v_p);
      ELSIF coalesce(r #>> '{minimization,imbalance}', 'range') NOT IN ('range', 'variance', 'marginal_sum') THEN
        v_msg := format('不均衡の指標 %s は使えません', r #>> '{minimization,imbalance}');
      END IF;
    END IF;
  END IF;
  IF v_msg IS NOT NULL THEN
    RAISE EXCEPTION 'RANDOMIZATION_DESIGN_INVALID: %', v_msg USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- ---------------------------------------------------------------------
-- 3. 割付の記録（群なし。DS-09 5.7）。追記のみ
-- ---------------------------------------------------------------------
CREATE TABLE allocations (
  id                bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id          bigint NOT NULL REFERENCES studies (id),
  subject_id        bigint NOT NULL,
  seq               integer NOT NULL,                       -- 試験の中の割付順
  allocation_no     text NOT NULL,
  allocated_on      date NOT NULL,                          -- 割付日（施設の今日。subjects.randomized_on と同じ）
  allocated_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  allocated_by      bigint NOT NULL REFERENCES users (id),
  method            text NOT NULL,
  rand_id           text NOT NULL,                          -- 割付の id（1 つの randomization は R1。群ごとの割付は list の id。決定 22）
  design_digest     text NOT NULL,                          -- 割付の設計の SHA-256（rand_design_digest）
  cohort            jsonb,                                  -- 群ごとの割付: 割付に使った群の項目の値 {item, value, fi, id, v}
  stage             integer NOT NULL DEFAULT 1,             -- 段（同じ症例の再割付は 2 段目から。決定 23）
  prev_allocation_id bigint,                                -- 2 段目から: 直前の段の割付
  target            jsonb,                                  -- 2 段目から: 対象の条件に使った項目の値 {item, value, fi, id, v}（条件がなければ null）
  study_version_id  bigint NOT NULL,
  event_instance_id bigint NOT NULL,                        -- 割付の Visit
  stratum           text NOT NULL,                          -- 層の名前（DS-09 4.2）。盲検の試験の前の段の群の因子の水準は * に伏せる（決定 23）
  levels            text[] NOT NULL,                        -- 因子ごとの水準（因子の順。伏せ方は stratum と同じ。本当の値は allocation_arms）
  factors           jsonb NOT NULL,                         -- [{item, value, level, fi, id, v}]（使った値の版。前の段の群の因子は伏せる）
  request_id        text NOT NULL,
  CONSTRAINT alc_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT alc_version_fk FOREIGN KEY (study_id, study_version_id) REFERENCES study_versions (study_id, id),
  CONSTRAINT alc_event_fk FOREIGN KEY (study_id, event_instance_id) REFERENCES event_instances (study_id, id),
  CONSTRAINT alc_prev_fk FOREIGN KEY (study_id, prev_allocation_id) REFERENCES allocations (study_id, id),
  CONSTRAINT alc_subject_unique UNIQUE (study_id, subject_id, stage),
  CONSTRAINT alc_seq_unique UNIQUE (study_id, seq),
  CONSTRAINT alc_no_unique UNIQUE (study_id, allocation_no),
  CONSTRAINT alc_id_study UNIQUE (study_id, id),
  CONSTRAINT alc_seq CHECK (seq >= 1),
  CONSTRAINT alc_no CHECK (allocation_no ~ '^[A-Z0-9][A-Z0-9-]{0,19}$'),
  CONSTRAINT alc_method CHECK (method IN ('permuted_block', 'stratified_block', 'minimization', 'list')),
  CONSTRAINT alc_rand_id CHECK (rand_id ~ '^[A-Z][A-Z0-9]{0,7}$'),
  CONSTRAINT alc_cohort CHECK (cohort IS NULL OR (jsonb_typeof(cohort) = 'object' AND cohort ? 'item' AND cohort ? 'value')),
  CONSTRAINT alc_stage CHECK (stage BETWEEN 1 AND 5 AND (stage = 1) = (prev_allocation_id IS NULL)
                              AND (stage = 1 OR (cohort IS NULL)) AND (stage > 1 OR target IS NULL)),
  CONSTRAINT alc_target CHECK (target IS NULL OR (jsonb_typeof(target) = 'object' AND target ? 'item' AND target ? 'value')),
  CONSTRAINT alc_digest CHECK (design_digest ~ '^[0-9a-f]{64}$'),
  CONSTRAINT alc_factors CHECK (jsonb_typeof(factors) = 'array' AND jsonb_array_length(factors) = cardinality(levels)),
  CONSTRAINT alc_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE INDEX allocations_design ON allocations (study_id, rand_id, design_digest, stratum, seq);
COMMENT ON TABLE allocations IS '割付の記録（群なし）。rand_allocate だけが書く。群は unblinded.allocation_arms';
CREATE TRIGGER allocations_append_only BEFORE UPDATE OR DELETE ON allocations
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER allocations_no_truncate BEFORE TRUNCATE ON allocations
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 4. 割付表（DS-09 7 章）。unblinded スキーマ
-- ---------------------------------------------------------------------
CREATE TABLE unblinded.allocation_lists (
  id            bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id      bigint NOT NULL REFERENCES studies (id),
  rand_id       text NOT NULL,                            -- どの割付の表か（決定 22。1 つの randomization は R1）
  row_count     integer NOT NULL,
  file_sha256   text NOT NULL,
  reason        text NOT NULL,
  uploaded_by   bigint NOT NULL REFERENCES users (id),
  uploaded_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
  retired_by    bigint REFERENCES users (id),
  retired_at    timestamptz,
  retire_reason text,
  request_id    text NOT NULL,
  CONSTRAINT alst_id_study UNIQUE (study_id, id),
  CONSTRAINT alst_rows CHECK (row_count >= 1),
  CONSTRAINT alst_rand_id CHECK (rand_id ~ '^[A-Z][A-Z0-9]{0,7}$'),
  CONSTRAINT alst_sha CHECK (file_sha256 ~ '^[0-9a-f]{64}$'),
  CONSTRAINT alst_reason CHECK (char_length(btrim(reason)) BETWEEN 5 AND 1000),
  CONSTRAINT alst_retired CHECK ((retired_at IS NULL) = (retired_by IS NULL) AND (retired_at IS NULL) = (retire_reason IS NULL)
                                 AND coalesce(char_length(btrim(retire_reason)), 5) BETWEEN 5 AND 1000),
  CONSTRAINT alst_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);

CREATE TABLE unblinded.allocation_list_entries (
  id       bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id bigint NOT NULL,
  list_id  bigint NOT NULL,
  stratum  text NOT NULL,
  seq      integer NOT NULL,
  arm      text NOT NULL,
  rand_no  text,
  CONSTRAINT alse_list_fk FOREIGN KEY (study_id, list_id) REFERENCES unblinded.allocation_lists (study_id, id),
  CONSTRAINT alse_seq_unique UNIQUE (list_id, stratum, seq),
  CONSTRAINT alse_id_study UNIQUE (study_id, id),
  CONSTRAINT alse_seq CHECK (seq >= 1),
  CONSTRAINT alse_arm CHECK (arm ~ '^[A-Z0-9]{1,8}$'),
  CONSTRAINT alse_rand_no CHECK (rand_no IS NULL OR rand_no ~ '^[A-Z0-9][A-Z0-9-]{0,19}$')
);
CREATE UNIQUE INDEX allocation_list_entries_rand_no ON unblinded.allocation_list_entries (study_id, rand_no) WHERE rand_no IS NOT NULL;
CREATE INDEX allocation_list_entries_order ON unblinded.allocation_list_entries (study_id, stratum, list_id, seq);

-- 割付表の変更は使用中止の記録だけ（rand_list_retire）。行は変えられない
CREATE FUNCTION allocation_lists_before_update() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.retired_at IS NOT NULL OR NEW.retired_at IS NULL
     OR (NEW.id, NEW.study_id, NEW.rand_id, NEW.row_count, NEW.file_sha256, NEW.reason, NEW.uploaded_by, NEW.uploaded_at, NEW.request_id)
        IS DISTINCT FROM (OLD.id, OLD.study_id, OLD.rand_id, OLD.row_count, OLD.file_sha256, OLD.reason, OLD.uploaded_by, OLD.uploaded_at,
                          OLD.request_id) THEN
    RAISE EXCEPTION 'allocation_lists: 変えられるのは使用中止の記録だけです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER allocation_lists_before_update BEFORE UPDATE ON unblinded.allocation_lists
  FOR EACH ROW EXECUTE FUNCTION allocation_lists_before_update();
CREATE TRIGGER allocation_lists_no_delete BEFORE DELETE ON unblinded.allocation_lists
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER allocation_lists_no_truncate BEFORE TRUNCATE ON unblinded.allocation_lists
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER allocation_list_entries_append_only BEFORE UPDATE OR DELETE ON unblinded.allocation_list_entries
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER allocation_list_entries_no_truncate BEFORE TRUNCATE ON unblinded.allocation_list_entries
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 5. 群の記録（DS-09 5.7）。unblinded スキーマ。追記のみ
--    counts: ブロック法 = ブロック内の各群の割付数、最小化法 = 因子ごとの同じ水準の各群の割付数（因子の順の配列）、
--            割付表方式 = 層の各群の割付数（いずれも割付前）
-- ---------------------------------------------------------------------
CREATE TABLE unblinded.allocation_arms (
  study_id      bigint NOT NULL,
  allocation_id bigint NOT NULL,
  arm           text NOT NULL,
  u             bigint,                                    -- 群を選ぶ乱数（0〜2^48−1）。割付表方式は空
  v             bigint,                                    -- ブロックサイズを選ぶ乱数（新しいブロックのときだけ）
  block_no      integer,
  block_size    integer,
  block_pos     integer,
  counts        jsonb NOT NULL,
  imbalance     jsonb,                                     -- 最小化法: {群: Gₖ（小数第 10 位まで、文字列）}
  best          jsonb,                                     -- 最小化法: 不均衡が最小の群（spec の順）
  list_entry_id bigint,
  stratum       text NOT NULL,                             -- 層の名前と因子ごとの水準の本当の値（数えるのとリプレイ検証はこちら。決定 23）
  levels        text[] NOT NULL,
  PRIMARY KEY (study_id, allocation_id),
  CONSTRAINT aa_allocation_fk FOREIGN KEY (study_id, allocation_id) REFERENCES public.allocations (study_id, id),
  CONSTRAINT aa_entry_fk FOREIGN KEY (study_id, list_entry_id) REFERENCES unblinded.allocation_list_entries (study_id, id),
  CONSTRAINT aa_entry_once UNIQUE (study_id, list_entry_id),
  CONSTRAINT aa_u CHECK (u IS NULL OR u BETWEEN 0 AND 281474976710655),
  CONSTRAINT aa_v CHECK (v IS NULL OR v BETWEEN 0 AND 281474976710655),
  CONSTRAINT aa_block CHECK ((block_no IS NULL) = (block_size IS NULL) AND (block_no IS NULL) = (block_pos IS NULL)
                             AND coalesce(block_pos BETWEEN 1 AND block_size, true)),
  CONSTRAINT aa_kind CHECK (list_entry_id IS NOT NULL OR u IS NOT NULL)
);
COMMENT ON TABLE unblinded.allocation_arms IS '割付けた群と再計算に使う記録。rand_allocate だけが書く。edc_unblinded だけが読める';
CREATE TRIGGER allocation_arms_append_only BEFORE UPDATE OR DELETE ON unblinded.allocation_arms
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER allocation_arms_no_truncate BEFORE TRUNCATE ON unblinded.allocation_arms
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- ---------------------------------------------------------------------
-- 6. 緊急キーオープンの記録・リプレイ検証の結果（群なし）
-- ---------------------------------------------------------------------
CREATE TABLE unblinding_events (
  id            bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id      bigint NOT NULL,
  subject_id    bigint NOT NULL,
  allocation_id bigint NOT NULL,                           -- 1 段目の割付
  allocation_ids bigint[] NOT NULL,                        -- 開いたすべての段の割付（段の順。再割付の症例。決定 23）
  reason        text NOT NULL,
  reauth_at     timestamptz NOT NULL,
  unblinded_by  bigint NOT NULL REFERENCES users (id),
  unblinded_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_id    text NOT NULL,
  CONSTRAINT ue_subject_fk FOREIGN KEY (study_id, subject_id) REFERENCES subjects (study_id, id),
  CONSTRAINT ue_allocation_fk FOREIGN KEY (study_id, allocation_id) REFERENCES allocations (study_id, id),
  CONSTRAINT ue_allocations CHECK (cardinality(allocation_ids) >= 1 AND allocation_ids[1] = allocation_id),
  CONSTRAINT ue_reason CHECK (char_length(btrim(reason)) BETWEEN 5 AND 1000),
  CONSTRAINT ue_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE INDEX unblinding_events_subject ON unblinding_events (study_id, subject_id);
CREATE TRIGGER unblinding_events_append_only BEFORE UPDATE OR DELETE ON unblinding_events
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER unblinding_events_no_truncate BEFORE TRUNCATE ON unblinding_events
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

CREATE TABLE rand_verifications (
  id                 bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id           bigint NOT NULL REFERENCES studies (id),
  rand_id            text NOT NULL,                         -- 検証した割付（決定 22。割付ごとに検証する）
  kind               text NOT NULL,
  run_by             bigint NOT NULL REFERENCES users (id),
  run_at             timestamptz NOT NULL DEFAULT clock_timestamp(),
  through_seq        integer NOT NULL,                      -- 検証したその割付の最後の割付順（試験の中の順。0 = 割付なし）
  allocations        integer NOT NULL,
  result             text NOT NULL,
  first_mismatch_seq integer,
  report_ref         text,                                  -- 報告の置き場所（非盲検の S3）
  request_id         text NOT NULL,
  CONSTRAINT rv_kind CHECK (kind IN ('nightly', 'manual')),
  CONSTRAINT rv_rand_id CHECK (rand_id ~ '^[A-Z][A-Z0-9]{0,7}$'),
  CONSTRAINT rv_counts CHECK (through_seq >= 0 AND allocations BETWEEN 0 AND through_seq),
  CONSTRAINT rv_result CHECK (result IN ('match', 'mismatch', 'error')),
  CONSTRAINT rv_mismatch CHECK ((result = 'mismatch') = (first_mismatch_seq IS NOT NULL)
                                AND coalesce(first_mismatch_seq BETWEEN 1 AND through_seq, true)),
  CONSTRAINT rv_report CHECK (report_ref IS NULL OR char_length(report_ref) BETWEEN 1 AND 500),
  CONSTRAINT rv_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE INDEX rand_verifications_study ON rand_verifications (study_id, rand_id, run_at);
CREATE TRIGGER rand_verifications_append_only BEFORE UPDATE OR DELETE ON rand_verifications
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER rand_verifications_no_truncate BEFORE TRUNCATE ON rand_verifications
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- シミュレーション（DS-09 11 章、URS-RND-011。2026-12-21）。spec の設計と想定から R（r_simulate.R）で割付をくり返し、妥当性レポートを
-- 作る。実際の割付・群は使わない（割付の記録を読まない）ため unblinded スキーマに置かない。依頼は rand.unblinded_view を持つ人が画面から、
-- 結果は worker が書く（queued → done・failed）。報告（HTML）はアーカイブに入れる（DS-13 7.1）
CREATE TABLE rand_simulations (
  id               bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  study_id         bigint NOT NULL REFERENCES studies (id),
  rand_id          text NOT NULL,                         -- 割付（決定 22。割付ごと）
  study_version_id bigint NOT NULL,                       -- 設計を読んだ版（その試験の study_versions。削除の順のため外部キーにしない）
  design_digest    text NOT NULL,                         -- rand_design_digest（割付の記録と同じ）
  assumptions      jsonb NOT NULL,                        -- 想定: subjects・sites・reps・seed・factors（[{item, levels, percents}]）
  status           text NOT NULL DEFAULT 'queued',
  requested_by     bigint NOT NULL REFERENCES users (id),
  requested_at     timestamptz NOT NULL DEFAULT clock_timestamp(),
  request_id       text NOT NULL,
  finished_at      timestamptz,
  rule_check       text,                                  -- r_verify.R との突き合わせ（1 回目のくり返し）: match・mismatch・error
  report_ref       text,                                  -- 報告（HTML）の置き場所
  report_sha256    text,
  error            text,
  CONSTRAINT rs_rand_id CHECK (rand_id ~ '^[A-Z][A-Z0-9]{0,7}$'),
  CONSTRAINT rs_digest CHECK (design_digest ~ '^[0-9a-f]{64}$'),
  CONSTRAINT rs_assumptions CHECK (jsonb_typeof(assumptions) = 'object' AND octet_length(assumptions::text) <= 16384),
  CONSTRAINT rs_status CHECK (status IN ('queued', 'done', 'failed')),
  CONSTRAINT rs_finished CHECK ((status = 'queued') = (finished_at IS NULL)),
  CONSTRAINT rs_done CHECK ((status = 'done') = (rule_check IS NOT NULL AND report_ref IS NOT NULL AND report_sha256 IS NOT NULL)
                            AND coalesce(rule_check IN ('match', 'mismatch', 'error'), true)
                            AND coalesce(report_sha256 ~ '^[0-9a-f]{64}$', true)
                            AND coalesce(char_length(report_ref) BETWEEN 1 AND 500, true)),
  CONSTRAINT rs_failed CHECK ((status = 'failed') = (error IS NOT NULL) AND coalesce(char_length(error) BETWEEN 1 AND 2000, true)),
  CONSTRAINT rs_request_id CHECK (request_id ~ '^req_[0-9A-Z]{26}$')
);
CREATE INDEX rand_simulations_study ON rand_simulations (study_id, rand_id, id);
CREATE TRIGGER rand_simulations_no_delete BEFORE DELETE ON rand_simulations
  FOR EACH ROW EXECUTE FUNCTION edc_reject_change();
CREATE TRIGGER rand_simulations_no_truncate BEFORE TRUNCATE ON rand_simulations
  FOR EACH STATEMENT EXECUTE FUNCTION edc_reject_change();

-- 緊急キーオープンで開いた 2 段目からの割付の番号（再割付の症例だけ {"allocation_nos": [...]}。1 段だけなら空。決定 23）
CREATE FUNCTION edc_unblind_more_nos(p_study_id bigint, p_ids bigint[]) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN cardinality(p_ids) > 1
              THEN jsonb_build_object('allocation_nos', (SELECT jsonb_agg(a.allocation_no ORDER BY a.stage) FROM allocations a
                                                          WHERE a.study_id = p_study_id AND a.id = ANY (p_ids)))
              ELSE '{}'::jsonb END
$$;

-- ---------------------------------------------------------------------
-- 6b. 症例の次の割付（DS-09 決定 22・23）。前の段の群を読むため所有者の権限。spec は試験の spec（DB）だけを使い、外から渡さない
--     （群で対象を決める割付を、渡した spec で探れないように）。群は返さない
--     stage: 次の段（割り付けた段の最大 + 1。割付のないテスト症例は割付日の段の次）
--     kind: none = 次の段の割付がない（割付のない試験・すべての段を割り付けた・2 段目からは割付済みの状態でない症例（治療終了の後など））
--           design = 割付 rand_id の対象（design はその割付）
--           pending = 群の項目（1 段目）・対象の条件の項目（2 段目から。群によらず先に見る）が入力完了でない。pending_item はその項目
--           unrandomized = 群に割付がない（1 段目。割付なしの群）
--           not_target = 2 段目からのどの割付の対象でもない
--           ambiguous = 2 段目からの割付の 2 つ以上の対象に当たる（割り付けられない。spec_lint が警告する）
--     cohort・cohort_rec は 1 段目の群（edc_subject_rand_target と同じ）、target_rec は 2 段目からの対象の条件の項目の値
--     {item, value, fi, id, v}、prev_allocation_id は直前の段の割付
-- ---------------------------------------------------------------------
CREATE FUNCTION edc_subject_rand_next(p_study_id bigint, p_subject_id bigint,
                                      OUT stage integer, OUT kind text, OUT rand_id text, OUT design jsonb, OUT cohort text,
                                      OUT cohort_rec jsonb, OUT target_rec jsonb, OUT prev_allocation_id bigint, OUT pending_item text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_spec jsonb;
  s      record;
  t      record;
  d      record;
  c      record;
  v_prev bigint;
  v_arm  text;
  v_item text;
  v_rec  jsonb;
  v_hits integer := 0;
  v_wait boolean := false;
BEGIN
  IF p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'edc_subject_rand_next: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT su.status, su.randomized_on, su.rand_dates INTO s FROM subjects su WHERE su.study_id = p_study_id AND su.id = p_subject_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'edc_subject_rand_next: 症例 % は現在の試験スコープにありません', p_subject_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT a.id, a.stage INTO v_prev, stage FROM allocations a
   WHERE a.study_id = p_study_id AND a.subject_id = p_subject_id ORDER BY a.stage DESC LIMIT 1;
  stage := CASE WHEN v_prev IS NOT NULL THEN stage + 1
                WHEN s.randomized_on IS NOT NULL THEN 2 + (SELECT count(*) FROM jsonb_object_keys(s.rand_dates))::integer
                ELSE 1 END;
  IF stage = 1 THEN
    t := edc_subject_rand_target(p_study_id, p_subject_id);
    kind := t.kind;
    rand_id := t.rand_id;
    design := t.design;
    cohort := t.cohort;
    cohort_rec := t.cohort_rec;
    IF kind = 'pending' THEN
      pending_item := edc_study_setting(p_study_id, '{randomizations,cohort_item}');
    END IF;
    RETURN;
  END IF;
  v_spec := edc_study_spec(p_study_id);
  IF v_prev IS NULL OR s.status <> 'randomized' OR NOT EXISTS (SELECT 1 FROM edc_rand_designs(v_spec) z WHERE z.stage = edc_subject_rand_next.stage) THEN
    kind := 'none';
    RETURN;
  END IF;
  prev_allocation_id := v_prev;
  SELECT x.arm INTO v_arm FROM unblinded.allocation_arms x WHERE x.study_id = p_study_id AND x.allocation_id = v_prev;
  FOR d IN SELECT z.rand_id, z.design, z.target FROM edc_rand_designs(v_spec) z WHERE z.stage = edc_subject_rand_next.stage ORDER BY z.n LOOP
    v_rec := NULL;
    IF coalesce(d.target ->> 'condition', '') <> '' THEN
      -- 条件の項目の入力完了を群より先に見る（入力待ちかどうかで群が分からないように）
      v_item := substring(d.target ->> 'condition' from '^\s*([A-Z][A-Z0-9_]{1,7}\.[A-Z][A-Z0-9_]{0,31})');
      SELECT * INTO c FROM edc_subject_cohort(p_study_id, p_subject_id, v_item);
      IF NOT FOUND OR NOT c.complete OR c.value IS NULL THEN
        v_wait := true;
        pending_item := coalesce(pending_item, v_item);
        CONTINUE;
      END IF;
      v_rec := jsonb_build_object('item', v_item, 'value', c.value, 'fi', c.form_instance_id, 'id', c.item_data_id, 'v', c.version);
    END IF;
    CONTINUE WHEN jsonb_typeof(d.target -> 'arms') = 'array' AND NOT coalesce((d.target -> 'arms') ? v_arm, false);
    CONTINUE WHEN v_rec IS NOT NULL AND NOT coalesce(edc_rand_cond(v_item, d.target ->> 'condition', c.value), false);
    v_hits := v_hits + 1;
    IF v_hits = 1 THEN
      rand_id := d.rand_id;
      design := d.design;
      target_rec := v_rec;
    END IF;
  END LOOP;
  kind := CASE WHEN v_wait THEN 'pending' WHEN v_hits = 0 THEN 'not_target' WHEN v_hits = 1 THEN 'design' ELSE 'ambiguous' END;
  IF kind <> 'design' THEN
    rand_id := NULL;
    design := NULL;
    target_rec := NULL;
  END IF;
  IF kind <> 'pending' THEN
    pending_item := NULL;
  END IF;
END $$;

-- ---------------------------------------------------------------------
-- 7. 割付（DS-09 4.3、5 章）。同じ症例の再割付（決定 23）は、割り付けた段の次の段の割付
-- ---------------------------------------------------------------------
-- 本体（edc_rand_allocate）は、割付（rand_allocate。p_restore は空）と、失った割付の入れ直し（7.1）が共用する。アプリには与えない
CREATE FUNCTION edc_rand_allocate(p_study_id bigint, p_subject_id bigint, p_restore jsonb)
RETURNS TABLE (out_allocation_no text, out_seq integer, out_randomized_on date)
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
DECLARE
  c_2_48    CONSTANT numeric := 281474976710656;
  v_user    bigint := edc_current_user_id();
  s         record;
  v_today   date;
  r         jsonb;
  v_ver     bigint;
  v_method  text;
  v_digest  text;
  v_arms    text[];
  v_ratio   numeric[];
  v_total   numeric;
  k         integer;
  v_trig    text;
  v_trig_ei bigint;
  f         jsonb;
  o         jsonb;
  fn        integer;
  v_item    text;
  v_form    text;
  v_ioid    text;
  v_group   text;
  v_fi      record;
  v_val     record;
  v_value   text;
  v_level   text;
  v_factors jsonb := '[]';
  v_levels  text[] := '{}';
  v_stratum text;
  v_seq     integer;
  v_no      text;
  v_u       bigint;
  v_v       bigint;
  v_idx     integer;
  v_cnt     numeric[];
  v_w       numeric[];
  v_bno     integer;
  v_bsize   integer;
  v_used    integer;
  v_bpos    integer;
  v_counts  jsonb;
  v_imb     jsonb;
  v_best    jsonb;
  v_entry   record;
  v_entry_id bigint;
  v_alloc   bigint;
  v_p       numeric;
  v_kind    text;
  v_l       numeric;
  v_nf      integer;
  v_n       numeric[];
  v_x       numeric[];
  v_g       numeric[];
  v_gk      numeric;
  v_min     numeric;
  v_inb     boolean[];
  v_den     numeric;
  v_next    record;
  v_stage   integer;
  v_rid     text;
  v_blind   boolean;
  v_k       integer;
  v_mlevels text[];
  v_mfactors jsonb;
  v_mstratum text;
  v_at      timestamptz := coalesce((p_restore ->> 'allocated_at')::timestamptz, clock_timestamp());
  v_diff    text[];
BEGIN
  -- 1. 文脈・試験・経路
  IF v_user IS NULL OR edc_ctx('request_id') IS NULL THEN
    RAISE EXCEPTION 'rand_allocate: 要求の文脈がありません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_allocate: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM (CASE WHEN p_restore IS NULL THEN 'web' ELSE 'system' END) THEN
    RAISE EXCEPTION 'rand_allocate: 割付は画面からだけ行えます（DS-09 決定 11）' USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- 2. 試験ごとの直列化（URS-RND-005）。コミットまで保持
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.rand.' || p_study_id, 0));

  -- 3. 症例（行のロックの後に前提条件を確かめる）
  SELECT su.id, su.status, su.is_test, su.study_site_id, su.randomized_on, su.rand_dates, ss.site_code, ss.timezone AS site_tz INTO s
    FROM subjects su JOIN study_sites ss ON ss.study_id = su.study_id AND ss.id = su.study_site_id
   WHERE su.study_id = p_study_id AND su.id = p_subject_id
     FOR UPDATE OF su;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'rand_allocate: 症例 % は現在の試験スコープにありません', p_subject_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF s.is_test THEN
    RAISE EXCEPTION 'rand_allocate: テスト症例は割り付けません（割付日は MCP の system_values で与える）' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_restore IS NULL AND NOT edc_has_site_permission(p_study_id, s.study_site_id, 'rand.allocate') THEN
    RAISE EXCEPTION 'rand_allocate: 症例の施設で rand.allocate の権限がありません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_restore IS NULL AND NOT study_site_allows(s.study_site_id, 'entry') THEN
    RAISE EXCEPTION 'SITE_NOT_ACTIVE: 施設の状態により割り付けられません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 次の段（決定 23。割り付けた段の次）。1 段目は適格性の確認済みの症例、2 段目からは割付済みの症例（治療終了の後は割り付けない）
  v_next := edc_subject_rand_next(p_study_id, p_subject_id);
  v_stage := v_next.stage;
  IF (v_stage = 1 AND s.randomized_on IS NOT NULL)
     OR (v_stage > 1 AND NOT EXISTS (SELECT 1 FROM edc_rand_designs(edc_study_spec(p_study_id)) z WHERE z.stage = v_stage)) THEN
    RAISE EXCEPTION 'ALREADY_RANDOMIZED: 症例は割付済みです' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF v_stage = 1 AND s.status <> 'enrolled' THEN
    RAISE EXCEPTION 'NOT_ELIGIBLE: 症例の状態が % のため割り付けられません（適格性の確認済みの症例だけ）', s.status
      USING ERRCODE = 'object_not_in_prerequisite_state';
  ELSIF v_stage > 1 AND s.status <> 'randomized' THEN
    RAISE EXCEPTION 'NOT_ELIGIBLE: 症例の状態が % のため % 段目の割付はできません（割付済みの症例だけ。治療終了の後は割り付けない）',
      s.status, v_stage USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  v_today := (CASE WHEN p_restore IS NULL THEN now() ELSE v_at END AT TIME ZONE s.site_tz)::date;

  -- 4. 設計（最新の UAT 版又は公開版）。群ごとの割付（決定 22）は、症例の群の項目の値（入力完了）でその群の割付を選ぶ。
  --    2 段目からは、直前の段の群と対象の条件の項目の値（入力完了）で、その段の割付を選ぶ（決定 23）
  IF v_next.kind = 'pending' AND v_stage = 1 THEN
    RAISE EXCEPTION 'COHORT_INCOMPLETE: 群の項目 % が入力完了ではありません（群が決まるまで割り付けられません）',
      v_next.pending_item USING ERRCODE = 'object_not_in_prerequisite_state';
  ELSIF v_next.kind = 'unrandomized' THEN
    RAISE EXCEPTION 'COHORT_NOT_RANDOMIZED: 症例の群（%）には割付がありません', v_next.cohort
      USING ERRCODE = 'object_not_in_prerequisite_state';
  ELSIF v_next.kind = 'pending' THEN
    RAISE EXCEPTION 'TARGET_INCOMPLETE: 再割付の対象の項目 % が入力完了ではありません（% 段目の対象が決まるまで割り付けられません）',
      v_next.pending_item, v_stage USING ERRCODE = 'object_not_in_prerequisite_state';
  ELSIF v_next.kind = 'not_target' THEN
    RAISE EXCEPTION 'NOT_RAND_TARGET: 症例は % 段目の割付の対象ではありません', v_stage USING ERRCODE = 'object_not_in_prerequisite_state';
  ELSIF v_next.kind = 'ambiguous' THEN
    RAISE EXCEPTION 'RAND_TARGET_AMBIGUOUS: 症例が % 段目の割付の 2 つ以上の対象に当たります（spec の target を分けてください）', v_stage
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  r := v_next.design;
  v_rid := v_next.rand_id;
  v_ver := edc_study_version_id(p_study_id);
  PERFORM rand_check_design(r);
  v_method := r ->> 'method';
  v_digest := rand_design_digest(r);
  IF edc_env() = 'production'
     AND EXISTS (SELECT 1 FROM allocations a WHERE a.study_id = p_study_id AND a.rand_id = v_rid AND a.design_digest <> v_digest) THEN
    RAISE EXCEPTION 'RANDOMIZATION_DESIGN_CHANGED: 最初の割付の後に割付の設計が変わっています（DS-09 決定 12）'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  SELECT array_agg(x ->> 'code' ORDER BY n), array_agg((x ->> 'ratio')::numeric ORDER BY n)
    INTO v_arms, v_ratio FROM jsonb_array_elements(r -> 'arms') WITH ORDINALITY t(x, n);
  k := cardinality(v_arms);
  SELECT sum(x) INTO v_total FROM unnest(v_ratio) x;

  -- 適格性のフォーム（その症例のそのフォームの最も新しい記録が入力完了）
  IF r ? 'eligibility_form'
     AND NOT coalesce((SELECT fi.entry_status = 'complete'
                         FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
                        WHERE fi.study_id = p_study_id AND ei.subject_id = p_subject_id AND fi.form_oid = r ->> 'eligibility_form'
                        ORDER BY fi.id DESC LIMIT 1), false) THEN
    RAISE EXCEPTION 'ELIGIBILITY_INCOMPLETE: 適格性のフォーム % が入力完了ではありません', r ->> 'eligibility_form'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  -- 割付の Visit
  v_trig := r ->> 'trigger_event';
  SELECT ei.id INTO v_trig_ei FROM event_instances ei
   WHERE ei.study_id = p_study_id AND ei.subject_id = p_subject_id AND ei.event_oid = v_trig
   ORDER BY ei.repeat_no LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'TRIGGER_EVENT_MISSING: 割付の Visit % が開始されていません', v_trig USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  -- 5. 因子の値と水準（DB が決める。決定 10）
  FOR f, fn IN SELECT x, n FROM jsonb_array_elements(coalesce(r -> 'factors', '[]')) WITH ORDINALITY t(x, n) LOOP
    v_item := f ->> 'item';
    IF v_item = 'SYS.SITE' THEN
      v_value := s.site_code;
      o := jsonb_build_object('item', v_item, 'value', v_value);
    ELSIF v_item ~ '^SYS\.ARMCD' THEN
      -- 前の段の群（決定 23。rand_check_design がこの段より前の段に限る）
      v_k := coalesce(nullif(substr(v_item, 10), '')::integer, 1);
      SELECT x.arm INTO v_value
        FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
       WHERE a.study_id = p_study_id AND a.subject_id = p_subject_id AND a.stage = v_k;
      IF v_value IS NULL THEN
        RAISE EXCEPTION 'FACTOR_INCOMPLETE: 因子 % の段の割付がありません', v_item USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      o := jsonb_build_object('item', v_item, 'value', v_value);
    ELSE
      v_form := split_part(v_item, '.', 1);
      v_ioid := split_part(v_item, '.', 2);
      SELECT g ->> 'oid' INTO v_group
        FROM jsonb_array_elements(coalesce(edc_form_def(p_study_id, v_form) -> 'item_groups', '[]')) g
       WHERE NOT coalesce((g ->> 'repeating')::boolean, false)
         AND EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(g -> 'items', '[]')) it WHERE it ->> 'oid' = v_ioid)
       LIMIT 1;
      IF v_group IS NULL THEN
        RAISE EXCEPTION 'RANDOMIZATION_DESIGN_INVALID: 因子 % は、繰り返しのない項目グループの項目ではありません', v_item
          USING ERRCODE = 'check_violation';
      END IF;
      -- 割付の Visit にそのフォームがあればそれ、なければその症例のそのフォームの最も新しい記録
      SELECT fi.id, fi.entry_status INTO v_fi
        FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE fi.study_id = p_study_id AND ei.subject_id = p_subject_id AND fi.form_oid = v_form
       ORDER BY (fi.event_instance_id = v_trig_ei) DESC, fi.id DESC LIMIT 1;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'FACTOR_INCOMPLETE: 因子 % のフォームの記録がありません', v_item USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      IF v_fi.entry_status <> 'complete' THEN
        RAISE EXCEPTION 'FACTOR_INCOMPLETE: 因子 % のフォームが入力完了ではありません', v_item USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      SELECT d.id, d.value, d.state, d.version INTO v_val
        FROM item_data d JOIN item_group_rows gr ON gr.study_id = d.study_id AND gr.form_instance_id = d.form_instance_id
                                               AND gr.group_oid = d.group_oid AND gr.row_no = d.row_no
       WHERE d.study_id = p_study_id AND d.form_instance_id = v_fi.id AND d.group_oid = v_group AND d.row_no = 1
         AND d.item_oid = v_ioid AND gr.removed_at IS NULL;
      IF NOT FOUND OR v_val.state <> 'value' OR v_val.value IS NULL THEN
        RAISE EXCEPTION 'FACTOR_INCOMPLETE: 因子 % の値がありません（未入力又は未実施）', v_item USING ERRCODE = 'object_not_in_prerequisite_state';
      END IF;
      v_value := v_val.value;
      o := jsonb_build_object('item', v_item, 'value', v_value, 'fi', v_fi.id, 'id', v_val.id, 'v', v_val.version);
    END IF;
    v_level := edc_rand_level(f, v_value);
    IF v_level IS NULL THEN
      RAISE EXCEPTION 'FACTOR_LEVEL_UNDETERMINED: 因子 % の値（%）に合う水準がちょうど 1 つではありません', v_item, v_value
        USING ERRCODE = 'check_violation';
    END IF;
    v_factors := v_factors || jsonb_build_array(o || jsonb_build_object('level', v_level));
    v_levels := v_levels || v_level;
  END LOOP;

  -- 層の名前（DS-09 4.2）。置換ブロック法と因子のない設計は *
  IF cardinality(v_levels) = 0 OR v_method = 'permuted_block' THEN
    v_stratum := '*';
  ELSE
    SELECT string_agg((x ->> 'item') || '=' || v_levels[n], '|' ORDER BY n) INTO v_stratum
      FROM jsonb_array_elements(r -> 'factors') WITH ORDINALITY t(x, n);
  END IF;
  -- 盲検の試験では、前の段の群の因子の水準・値を、盲検の人が読む割付の記録（allocations）と監査証跡で * に伏せる（決定 23）。
  -- 本当の値は群の記録（unblinded.allocation_arms）に置き、数えるのとリプレイ検証はそちらを使う
  v_blind := (SELECT st.blinding FROM studies st WHERE st.id = p_study_id) IS DISTINCT FROM 'open';
  v_mlevels := ARRAY(SELECT CASE WHEN v_blind AND x ->> 'item' ~ '^SYS\.ARMCD' THEN '*' ELSE v_levels[n] END
                       FROM jsonb_array_elements(coalesce(r -> 'factors', '[]')) WITH ORDINALITY t(x, n) ORDER BY n);
  v_mfactors := (SELECT coalesce(jsonb_agg(CASE WHEN v_blind AND x ->> 'item' ~ '^SYS\.ARMCD'
                                                THEN jsonb_build_object('item', x ->> 'item', 'level', '*') ELSE x END ORDER BY n), '[]')
                   FROM jsonb_array_elements(v_factors) WITH ORDINALITY t(x, n));
  IF v_stratum = '*' THEN
    v_mstratum := '*';
  ELSE
    SELECT string_agg((x ->> 'item') || '=' || v_mlevels[n], '|' ORDER BY n) INTO v_mstratum
      FROM jsonb_array_elements(r -> 'factors') WITH ORDINALITY t(x, n);
  END IF;

  SELECT coalesce(max(a.seq), 0) + 1 INTO v_seq FROM allocations a WHERE a.study_id = p_study_id;
  v_no := 'R' || CASE WHEN v_seq < 10000 THEN lpad(v_seq::text, 4, '0') ELSE v_seq::text END;

  -- 6. 群を選ぶ。数に入れるのは同じ試験・同じ割付・同じ設計の既存の割付
  IF v_method IN ('permuted_block', 'stratified_block') THEN
    -- 5.3 ブロック法
    SELECT x.block_no, x.block_size INTO v_bno, v_bsize
      FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
     WHERE a.study_id = p_study_id AND a.rand_id = v_rid AND a.design_digest = v_digest AND x.stratum = v_stratum
     ORDER BY a.seq DESC LIMIT 1;
    IF v_bno IS NOT NULL THEN
      SELECT count(*) INTO v_used
        FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
       WHERE a.study_id = p_study_id AND a.rand_id = v_rid AND a.design_digest = v_digest AND x.stratum = v_stratum AND x.block_no = v_bno;
    END IF;
    IF v_bno IS NULL OR v_used >= v_bsize THEN
      v_v := CASE WHEN p_restore IS NULL THEN rand_u48() ELSE (p_restore ->> 'v')::bigint END;
      v_bsize := ((r -> 'block_sizes') ->> (div(v_v::numeric * jsonb_array_length(r -> 'block_sizes'), c_2_48))::integer)::integer;
      v_bno := coalesce(v_bno, 0) + 1;
      v_used := 0;
    END IF;
    SELECT array_agg(coalesce(c.cnt, 0) ORDER BY t.n) INTO v_cnt
      FROM unnest(v_arms) WITH ORDINALITY t(arm, n)
      LEFT JOIN (SELECT x.arm, count(*)::numeric AS cnt
                   FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                  WHERE a.study_id = p_study_id AND a.rand_id = v_rid AND a.design_digest = v_digest AND x.stratum = v_stratum AND x.block_no = v_bno
                  GROUP BY x.arm) c ON c.arm = t.arm;
    -- 残り枠 mᵢ = ブロックサイズ × 比ᵢ ／ 比の合計 − ブロック内の割付数ᵢ（ブロックサイズは比の合計の倍数なので整数）
    v_w := ARRAY(SELECT div(v_bsize * v_ratio[q], v_total) - v_cnt[q] FROM generate_series(1, k) q ORDER BY q);
    v_u := CASE WHEN p_restore IS NULL THEN rand_u48() ELSE (p_restore ->> 'u')::bigint END;
    v_idx := rand_pick(v_u, 0, c_2_48, v_w);
    v_bpos := v_used + 1;
    v_counts := (SELECT jsonb_object_agg(v_arms[q], v_cnt[q]::bigint) FROM generate_series(1, k) q);

  ELSIF v_method = 'minimization' THEN
    -- 5.4 最小化法
    v_p := (r #>> '{minimization,p_best}')::numeric;
    v_kind := coalesce(r #>> '{minimization,imbalance}', 'range');
    v_l := 1;
    FOR q IN 1 .. k LOOP
      v_l := lcm(v_l, v_ratio[q]);
    END LOOP;
    v_nf := jsonb_array_length(r -> 'factors');
    v_n := '{}';
    v_counts := '[]';
    FOR i IN 1 .. v_nf LOOP
      SELECT array_agg(coalesce(c.cnt, 0) ORDER BY t.n) INTO v_cnt
        FROM unnest(v_arms) WITH ORDINALITY t(arm, n)
        LEFT JOIN (SELECT x.arm, count(*)::numeric AS cnt
                     FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                    WHERE a.study_id = p_study_id AND a.rand_id = v_rid AND a.design_digest = v_digest AND x.levels[i] = v_levels[i]
                    GROUP BY x.arm) c ON c.arm = t.arm;
      v_n := v_n || v_cnt;
      v_counts := v_counts || jsonb_build_array((SELECT jsonb_object_agg(v_arms[q], v_cnt[q]::bigint) FROM generate_series(1, k) q));
    END LOOP;
    -- 群 q に割り付けたと仮定した不均衡スコアの分子（分母は群によらず同じなので、分子で比べる）
    v_g := '{}';
    FOR q IN 1 .. k LOOP
      v_gk := 0;
      FOR i IN 1 .. v_nf LOOP
        v_x := ARRAY(SELECT (v_n[(i - 1) * k + jj] + CASE WHEN jj = q THEN 1 ELSE 0 END) * div(v_l, v_ratio[jj])
                       FROM generate_series(1, k) jj ORDER BY jj);
        v_gk := v_gk + coalesce((r -> 'factors' -> (i - 1) ->> 'weight')::numeric, 1) * rand_imbalance(v_kind, v_x);
      END LOOP;
      v_g := v_g || v_gk;
    END LOOP;
    SELECT min(g) INTO v_min FROM unnest(v_g) g;
    v_inb := ARRAY(SELECT v_g[q] = v_min FROM generate_series(1, k) q ORDER BY q);
    v_u := CASE WHEN p_restore IS NULL THEN rand_u48() ELSE (p_restore ->> 'u')::bigint END;
    IF (SELECT bool_and(b) FROM unnest(v_inb) b) THEN
      v_idx := rand_pick(v_u, 0, c_2_48, v_ratio);                                     -- すべて同点
    ELSIF v_u < v_p * c_2_48 THEN
      v_idx := rand_pick(v_u, 0, v_p * c_2_48,
                         ARRAY(SELECT CASE WHEN v_inb[q] THEN v_ratio[q] ELSE 0 END FROM generate_series(1, k) q ORDER BY q));
    ELSE
      v_idx := rand_pick(v_u, v_p * c_2_48, (1 - v_p) * c_2_48,
                         ARRAY(SELECT CASE WHEN v_inb[q] THEN 0 ELSE v_ratio[q] END FROM generate_series(1, k) q ORDER BY q));
    END IF;
    -- 記録する Gₖ = 分子 ／ 分母 を小数第 10 位で四捨五入（整数の計算で行う）
    v_den := CASE v_kind WHEN 'variance' THEN k * (k - 1) * v_l * v_l ELSE v_l END;
    v_imb := (SELECT jsonb_object_agg(v_arms[q], ((div(2 * v_g[q] * 10000000000 + v_den, 2 * v_den)) / 10000000000)::numeric(40, 10)::text)
                FROM generate_series(1, k) q);
    v_best := (SELECT jsonb_agg(v_arms[q] ORDER BY q) FROM generate_series(1, k) q WHERE v_inb[q]);

  ELSE
    -- 5.5 割付表方式: 層の、使用中の表の「登録順 → 表の中の順番」で、まだ使っていない最初の行
    SELECT e.id, e.arm, e.rand_no INTO v_entry
      FROM unblinded.allocation_list_entries e
      JOIN unblinded.allocation_lists l ON l.study_id = e.study_id AND l.id = e.list_id
     WHERE e.study_id = p_study_id AND l.rand_id = v_rid AND l.retired_at IS NULL AND e.stratum = v_stratum
       AND NOT EXISTS (SELECT 1 FROM unblinded.allocation_arms x WHERE x.study_id = p_study_id AND x.list_entry_id = e.id)
     ORDER BY l.id, e.seq LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RANDOMIZATION_LIST_EXHAUSTED: 層 % の割付表の行が尽きました', v_stratum
        USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    v_idx := array_position(v_arms, v_entry.arm);
    IF v_idx IS NULL THEN
      RAISE EXCEPTION 'RANDOMIZATION_DESIGN_INVALID: 割付表の群 % が spec の arms にありません', v_entry.arm USING ERRCODE = 'check_violation';
    END IF;
    v_entry_id := v_entry.id;
    v_no := coalesce(v_entry.rand_no, v_no);
    SELECT array_agg(coalesce(c.cnt, 0) ORDER BY t.n) INTO v_cnt
      FROM unnest(v_arms) WITH ORDINALITY t(arm, n)
      LEFT JOIN (SELECT x.arm, count(*)::numeric AS cnt
                   FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
                  WHERE a.study_id = p_study_id AND a.rand_id = v_rid AND a.design_digest = v_digest AND x.stratum = v_stratum
                  GROUP BY x.arm) c ON c.arm = t.arm;
    v_counts := (SELECT jsonb_object_agg(v_arms[q], v_cnt[q]::bigint) FROM generate_series(1, k) q);
  END IF;

  -- 入れ直し（決定 25）: 元の乱数値から計算し直した結果が、元の記録とすべて同じときだけ書く。違う項目の名前だけを返す（値は返さない）
  IF p_restore IS NOT NULL THEN
    SELECT array_agg(c.name ORDER BY c.n) INTO v_diff
      FROM (VALUES (1, 'seq', v_seq::text, p_restore ->> 'seq'), (2, 'allocation_no', v_no, p_restore ->> 'allocation_no'),
                   (3, 'stage', v_stage::text, p_restore ->> 'stage'), (4, 'rand_id', v_rid, p_restore ->> 'rand_id'),
                   (5, 'method', v_method, p_restore ->> 'method'), (6, 'design_digest', v_digest, p_restore ->> 'design_digest'),
                   (7, 'allocated_on', v_today::text, p_restore ->> 'allocated_on'),
                   (8, 'cohort', v_next.cohort_rec ->> 'value', p_restore ->> 'cohort'),
                   (9, 'target', v_next.target_rec ->> 'value', p_restore ->> 'target'),
                   (10, 'stratum', v_stratum, p_restore ->> 'stratum'),
                   (11, 'levels', to_jsonb(v_levels)::text, (p_restore -> 'levels')::text),
                   (12, 'u', v_u::text, p_restore ->> 'u'), (13, 'v', v_v::text, p_restore ->> 'v'),
                   (14, 'list', (SELECT l.file_sha256 || ':' || e.seq FROM unblinded.allocation_list_entries e
                                   JOIN unblinded.allocation_lists l ON l.study_id = e.study_id AND l.id = e.list_id
                                  WHERE e.study_id = p_study_id AND e.id = v_entry_id),
                        (p_restore ->> 'list_sha256') || ':' || (p_restore ->> 'list_seq')),
                   (15, 'arm', v_arms[v_idx], p_restore ->> 'arm')) c(n, name, now_value, old_value)
     WHERE c.now_value IS DISTINCT FROM c.old_value;
    IF v_diff IS NOT NULL THEN
      RAISE EXCEPTION 'RESTORE_MISMATCH: 元の記録と、今のデータから計算し直した割付が違います（違う項目: %）', array_to_string(v_diff, ', ')
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- 7. 割付の記録（群なし）と群の記録
  INSERT INTO allocations (study_id, subject_id, seq, allocation_no, allocated_on, allocated_at, allocated_by, method, rand_id, design_digest, cohort,
                           stage, prev_allocation_id, target, study_version_id, event_instance_id, stratum, levels, factors, request_id)
  VALUES (p_study_id, p_subject_id, v_seq, v_no, v_today, v_at,
          CASE WHEN p_restore IS NULL THEN v_user ELSE (p_restore ->> 'allocated_by_id')::bigint END, v_method, v_rid, v_digest, v_next.cohort_rec,
          v_stage, v_next.prev_allocation_id, v_next.target_rec, v_ver, v_trig_ei, v_mstratum, v_mlevels, v_mfactors, edc_ctx('request_id'))
  RETURNING id INTO v_alloc;
  INSERT INTO unblinded.allocation_arms (study_id, allocation_id, arm, u, v, block_no, block_size, block_pos,
                                         counts, imbalance, best, list_entry_id, stratum, levels)
  VALUES (p_study_id, v_alloc, v_arms[v_idx], v_u, v_v, v_bno, v_bsize, v_bpos,
          v_counts, v_imb, v_best, v_entry_id, v_stratum, v_levels);

  -- 8. 症例を割付済みにする（割付日は割付でしか入らない）。2 段目からは段の割付日（SYS.RANDDT2…）だけを足す
  IF v_stage = 1 THEN
    UPDATE subjects su SET status = 'randomized', randomized_on = v_today
     WHERE su.study_id = p_study_id AND su.id = p_subject_id;
  ELSE
    UPDATE subjects su SET rand_dates = su.rand_dates || jsonb_build_object(v_stage::text, v_today)
     WHERE su.study_id = p_study_id AND su.id = p_subject_id;
  END IF;

  -- 9. 監査証跡（群・乱数値・割付数は書かない）
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action',      CASE WHEN p_restore IS NULL THEN 'subject.randomize' ELSE 'subject.randomize_restore' END,
    'target_type', 'allocation',
    'target_id',   v_alloc,
    'target_ref',  v_no,
    'subject_id',  p_subject_id,
    'event_oid',   v_trig,
    'old_value',   jsonb_build_object('status', s.status),
    'new_value',   jsonb_build_object('status', 'randomized', 'allocation_no', v_no, 'seq', v_seq,
                                      CASE WHEN v_stage = 1 THEN 'randomized_on' ELSE 'rand_date' END, v_today,
                                      'rand_id', v_rid, 'method', v_method, 'stratum', v_mstratum,
                                      'factors', (SELECT coalesce(jsonb_agg(jsonb_build_object('item', x ->> 'item', 'value', x ->> 'value',
                                                                                              'level', x ->> 'level') ORDER BY n), '[]')
                                                    FROM jsonb_array_elements(v_mfactors) WITH ORDINALITY t(x, n)))
                   || CASE WHEN v_next.cohort IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('cohort', v_next.cohort) END
                   || CASE WHEN v_stage = 1 THEN '{}'::jsonb ELSE jsonb_build_object('stage', v_stage) END
                   || CASE WHEN v_next.target_rec IS NULL THEN '{}'::jsonb
                           ELSE jsonb_build_object('target', jsonb_build_object('item', v_next.target_rec ->> 'item',
                                                                                'value', v_next.target_rec ->> 'value')) END
                   || CASE WHEN p_restore IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('allocated_at', v_at) || (p_restore -> 'audit') END)
    || CASE WHEN p_restore IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('reason', p_restore ->> 'reason') END));

  out_allocation_no := v_no;
  out_seq := v_seq;
  out_randomized_on := v_today;
  RETURN NEXT;
END $$;

CREATE FUNCTION rand_allocate(p_study_id bigint, p_subject_id bigint)
RETURNS TABLE (out_allocation_no text, out_seq integer, out_randomized_on date)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT x.out_allocation_no, x.out_seq, x.out_randomized_on FROM edc_rand_allocate(p_study_id, p_subject_id, NULL) x
$$;

-- ---------------------------------------------------------------------
-- 7.1 失った割付の入れ直し（DS-09 決定 25、5.8）。DB を前の時刻に戻した後に、元の割付を 1 件ずつ、割付順に入れる。
--     管理タスク edc:rand:restore（管理の接続 edc_migrator。SET ROLE edc_owner）だけが呼ぶ。アプリのロールには与えない。
--     p_record は unblinded.rand_restore_rows の 1 行。割付と同じ計算を元の乱数値で行い、1 つでも違えば書かない。
--     二人（流した人と、試験全体の rand.unblinded_view を持つ確かめた人）と理由・元のファイルの SHA-256 を監査証跡に残す（群は書かない）
-- ---------------------------------------------------------------------
CREATE FUNCTION rand_restore_allocation(p_study_id bigint, p_record jsonb, p_performed_by text, p_confirmed_by text, p_reason text,
                                        p_source_sha256 text)
RETURNS TABLE (out_allocation_no text, out_seq integer, out_subject_id bigint)
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
DECLARE
  v_perf    bigint;
  v_conf    bigint;
  v_by      bigint;
  v_subject bigint;
  v_at      timestamptz;
BEGIN
  IF p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_restore_allocation: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT u.id INTO v_perf FROM users u WHERE u.login = p_performed_by AND u.status = 'active';
  SELECT u.id INTO v_conf FROM users u WHERE u.login = p_confirmed_by AND u.status = 'active';
  IF v_perf IS NULL OR v_conf IS NULL OR v_perf = v_conf THEN
    RAISE EXCEPTION 'RESTORE_TWO_PERSONS: 流す人と確かめる人は、有効なアカウントの別の二人にしてください' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM access_effective_permissions e
                  WHERE e.user_id = v_conf AND e.study_id = p_study_id AND e.site_id IS NULL AND e.permission = 'rand.unblinded_view') THEN
    RAISE EXCEPTION 'RESTORE_TWO_PERSONS: 確かめる人に、この試験の割付（非盲検）の権限（rand.unblinded_view）がありません'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_reason IS NULL OR char_length(btrim(p_reason)) NOT BETWEEN 5 AND 1000 OR coalesce(p_source_sha256, '') !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'rand_restore_allocation: 理由（5〜1000 文字）と元のファイルの SHA-256 が要ります' USING ERRCODE = 'check_violation';
  END IF;
  v_at := (p_record ->> 'allocated_at')::timestamptz;
  IF v_at IS NULL OR v_at > clock_timestamp() THEN
    RAISE EXCEPTION 'rand_restore_allocation: 元の割付の日時がないか、未来の日時です' USING ERRCODE = 'check_violation';
  END IF;
  SELECT u.id INTO v_by FROM users u WHERE u.login = p_record ->> 'allocated_by';
  IF v_by IS NULL THEN
    RAISE EXCEPTION 'RESTORE_USER_MISSING: 元の割付をした利用者のアカウントがありません（先に利用者を作り直してください）'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT s.id INTO v_subject FROM subjects s JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
   WHERE s.study_id = p_study_id AND s.subject_no = p_record ->> 'subject_no' AND ss.site_code = p_record ->> 'site_code';
  IF v_subject IS NULL THEN
    RAISE EXCEPTION 'RESTORE_SUBJECT_MISSING: 施設 % に症例 % がありません（先に症例を登録し直してください）',
      p_record ->> 'site_code', p_record ->> 'subject_no' USING ERRCODE = 'check_violation';
  END IF;
  RETURN QUERY
  SELECT x.out_allocation_no, x.out_seq, v_subject
    FROM edc_rand_allocate(p_study_id, v_subject, p_record || jsonb_build_object(
           'allocated_by_id', v_by, 'reason', btrim(p_reason),
           'audit', jsonb_build_object('allocated_by', p_record ->> 'allocated_by', 'performed_by', p_performed_by,
                                       'confirmed_by', p_confirmed_by, 'source_sha256', p_source_sha256))) x;
END $$;

-- ---------------------------------------------------------------------
-- 8. 非盲検試験の群の表示（DS-09 決定 13）。施設の画面だけ。MCP には出さない
-- ---------------------------------------------------------------------
--    段ごとの群（同じ症例の再割付は段の順。決定 23）。割付前なら行なし
CREATE FUNCTION rand_open_arm(p_study_id bigint, p_subject_id bigint)
RETURNS TABLE (out_stage integer, out_rand_id text, out_arm text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_blinding text;
  v_site     bigint;
BEGIN
  IF edc_current_user_id() IS NULL OR p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_open_arm: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'web' THEN
    RAISE EXCEPTION 'rand_open_arm: 群は画面でだけ表示します（MCP には出さない。URS-AI-005）' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT st.blinding INTO v_blinding FROM studies st WHERE st.id = p_study_id;
  IF v_blinding IS DISTINCT FROM 'open' THEN
    RAISE EXCEPTION 'rand_open_arm: 盲検試験の群は表示しません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT su.study_site_id INTO v_site FROM subjects su WHERE su.study_id = p_study_id AND su.id = p_subject_id;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM access_effective_permissions e
                                JOIN study_sites ss ON ss.study_id = p_study_id AND ss.id = v_site
                               WHERE e.user_id = edc_current_user_id() AND e.study_id = p_study_id
                                 AND (e.site_id IS NULL OR e.site_id = ss.site_id)) THEN
    RAISE EXCEPTION 'rand_open_arm: 症例 % を見る権限がありません', p_subject_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN QUERY
  SELECT a.stage, a.rand_id, x.arm FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
   WHERE a.study_id = p_study_id AND a.subject_id = p_subject_id
   ORDER BY a.stage;
END $$;

-- ---------------------------------------------------------------------
-- 9. 割付表の登録・使用中止（DS-09 7 章）。非盲検の接続（edc_unblinded）から画面で
-- ---------------------------------------------------------------------
-- 登録と使用中止の共通の確認（権限: 試験で rand.list_upload と rand.unblinded_view）。割付 p_rand_id（決定 22）の設計を返す。
-- p_rand_id が null なら権限だけ確かめて null を返す
CREATE FUNCTION rand_list_guard(p_study_id bigint, p_rand_id text) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
DECLARE
  r jsonb;
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL
     OR p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION '割付表: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'web' THEN
    RAISE EXCEPTION '割付表: 割付表の登録・使用中止は画面だけです（URS-RND-010）' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT (edc_has_study_permission(p_study_id, 'rand.list_upload') AND edc_has_study_permission(p_study_id, 'rand.unblinded_view')) THEN
    RAISE EXCEPTION '割付表: 試験で rand.list_upload と rand.unblinded_view の権限が要ります' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_rand_id IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT d.design INTO r FROM edc_rand_designs(edc_study_spec(p_study_id)) d WHERE d.rand_id = p_rand_id;
  IF r IS NULL AND NOT EXISTS (SELECT 1 FROM edc_rand_designs(edc_study_spec(p_study_id))) THEN
    PERFORM rand_check_design(NULL);
  ELSIF r IS NULL THEN
    RAISE EXCEPTION 'RANDOMIZATION_NOT_FOUND: 割付 % は spec にありません', p_rand_id USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  PERFORM rand_check_design(r);
  IF r ->> 'method' <> 'list' THEN
    RAISE EXCEPTION 'RANDOMIZATION_NOT_LIST: 割付の方式が割付表方式（list）ではありません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN r;
END $$;

-- p_entries: [{stratum, seq, arm, rand_no?}, ...]（CSV の行）。割付 p_rand_id の表として登録し、表の ID を返す
CREATE FUNCTION rand_list_upload(p_study_id bigint, p_rand_id text, p_entries jsonb, p_file_sha256 text, p_reason text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  r        jsonb;
  v_arms   text[];
  v_items  text[];
  e        jsonb;
  v_parts  text[];
  v_msg    text;
  v_n      integer;
  v_nos    integer;
  v_list   bigint;
BEGIN
  r := rand_list_guard(p_study_id, p_rand_id);
  IF char_length(btrim(coalesce(p_reason, ''))) < 5 OR coalesce(p_file_sha256, '') !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'rand_list_upload: 理由（5 文字以上）とファイルの SHA-256 が要ります' USING ERRCODE = 'check_violation';
  END IF;
  IF jsonb_typeof(p_entries) IS DISTINCT FROM 'array' OR jsonb_array_length(p_entries) = 0 THEN
    RAISE EXCEPTION 'rand_list_upload: 割付表の行がありません' USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(x ->> 'code') INTO v_arms FROM jsonb_array_elements(r -> 'arms') x;
  SELECT coalesce(array_agg(x ->> 'item' ORDER BY n), '{}') INTO v_items
    FROM jsonb_array_elements(coalesce(r -> 'factors', '[]')) WITH ORDINALITY t(x, n);
  v_n := 0;
  FOR e IN SELECT x FROM jsonb_array_elements(p_entries) x LOOP
    v_n := v_n + 1;
    IF jsonb_typeof(e) <> 'object' OR EXISTS (SELECT 1 FROM jsonb_object_keys(e) kk WHERE kk NOT IN ('stratum', 'seq', 'arm', 'rand_no')) THEN
      v_msg := '行の形が違います（stratum・seq・arm・rand_no）';
    ELSIF jsonb_typeof(e -> 'seq') IS DISTINCT FROM 'number' THEN
      v_msg := 'seq は 1 以上の整数にしてください';
    ELSIF (e ->> 'seq')::numeric < 1 OR (e ->> 'seq')::numeric <> trunc((e ->> 'seq')::numeric) THEN
      v_msg := 'seq は 1 以上の整数にしてください';
    ELSIF NOT coalesce((e ->> 'arm') = ANY (v_arms), false) THEN
      v_msg := format('群 %s は spec の arms にありません', coalesce(e ->> 'arm', '(なし)'));
    ELSIF e ? 'rand_no' AND jsonb_typeof(e -> 'rand_no') <> 'null' AND coalesce(e ->> 'rand_no', '') !~ '^[A-Z0-9][A-Z0-9-]{0,19}$' THEN
      v_msg := format('割付番号 %s の形が違います', e ->> 'rand_no');
    ELSIF cardinality(v_items) = 0 THEN
      IF e ->> 'stratum' IS DISTINCT FROM '*' THEN
        v_msg := '因子のない設計の層は * です';
      END IF;
    ELSE
      -- 層の名前: 項目=水準 を因子の順に | でつないだもの。水準を定義した因子は、その水準のコードに限る
      v_parts := string_to_array(coalesce(e ->> 'stratum', ''), '|');
      IF cardinality(v_parts) <> cardinality(v_items) THEN
        v_msg := format('層 %s の因子の数が spec と違います', e ->> 'stratum');
      ELSE
        FOR i IN 1 .. cardinality(v_items) LOOP
          IF split_part(v_parts[i], '=', 1) <> v_items[i] OR substr(v_parts[i], char_length(v_items[i]) + 2) = '' THEN
            v_msg := format('層 %s の %s 番目は %s=<水準> にしてください', e ->> 'stratum', i, v_items[i]);
          ELSIF r -> 'factors' -> (i - 1) ? 'levels'
                AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'factors' -> (i - 1) -> 'levels') l
                                 WHERE l ->> 'code' = substr(v_parts[i], char_length(v_items[i]) + 2)) THEN
            v_msg := format('層 %s の水準 %s は spec の水準にありません', e ->> 'stratum', substr(v_parts[i], char_length(v_items[i]) + 2));
          END IF;
          EXIT WHEN v_msg IS NOT NULL;
        END LOOP;
      END IF;
    END IF;
    IF v_msg IS NOT NULL THEN
      RAISE EXCEPTION 'rand_list_upload: % 行目: %', v_n, v_msg USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  IF (SELECT count(DISTINCT (x ->> 'stratum') || '#' || (x ->> 'seq')::numeric::integer) FROM jsonb_array_elements(p_entries) x) <> v_n THEN
    RAISE EXCEPTION 'rand_list_upload: 層の中の順番（seq）が重なっています' USING ERRCODE = 'check_violation';
  END IF;
  SELECT count(x ->> 'rand_no') INTO v_nos FROM jsonb_array_elements(p_entries) x;
  IF v_nos NOT IN (0, v_n) THEN
    RAISE EXCEPTION 'rand_list_upload: 割付番号は表のすべての行に書くか、どの行にも書かないかにしてください' USING ERRCODE = 'check_violation';
  END IF;
  IF v_nos > 0 AND ((SELECT count(DISTINCT x ->> 'rand_no') FROM jsonb_array_elements(p_entries) x) <> v_n
                    OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_entries) x
                                WHERE EXISTS (SELECT 1 FROM unblinded.allocation_list_entries le
                                               WHERE le.study_id = p_study_id AND le.rand_no = x ->> 'rand_no')
                                   OR EXISTS (SELECT 1 FROM allocations a WHERE a.study_id = p_study_id AND a.allocation_no = x ->> 'rand_no')
                                   OR x ->> 'rand_no' ~ '^R[0-9]{4,}$')) THEN
    RAISE EXCEPTION 'rand_list_upload: 割付番号が重なっています（表の中・既存の表・割付済み・R＋数字の番号）' USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO unblinded.allocation_lists (study_id, rand_id, row_count, file_sha256, reason, uploaded_by, request_id)
  VALUES (p_study_id, p_rand_id, v_n, p_file_sha256, btrim(p_reason), edc_current_user_id(), edc_ctx('request_id'))
  RETURNING id INTO v_list;
  INSERT INTO unblinded.allocation_list_entries (study_id, list_id, stratum, seq, arm, rand_no)
  SELECT p_study_id, v_list, x ->> 'stratum', (x ->> 'seq')::numeric::integer, x ->> 'arm', x ->> 'rand_no'
    FROM jsonb_array_elements(p_entries) x;
  -- 監査証跡には行数・ファイルの SHA-256・理由だけ（群を書かない）
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'rand.list_upload', 'target_type', 'allocation_list', 'target_id', v_list,
    'new_value', jsonb_build_object('rand_id', p_rand_id, 'rows', v_n, 'file_sha256', p_file_sha256, 'with_rand_no', v_nos > 0),
    'reason', btrim(p_reason))));
  RETURN v_list;
END $$;

CREATE FUNCTION rand_list_retire(p_study_id bigint, p_list_id bigint, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_retired timestamptz;
  v_rid     text;
BEGIN
  PERFORM rand_list_guard(p_study_id, NULL);
  IF char_length(btrim(coalesce(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'rand_list_retire: 理由（5 文字以上）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT l.retired_at, l.rand_id INTO v_retired, v_rid FROM unblinded.allocation_lists l
   WHERE l.study_id = p_study_id AND l.id = p_list_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'rand_list_retire: 割付表 % がありません', p_list_id USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM rand_list_guard(p_study_id, v_rid);
  IF v_retired IS NOT NULL THEN
    RAISE EXCEPTION 'rand_list_retire: 割付表 % は使用中止済みです', p_list_id USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  -- 割付との競合を避けるため、試験の割付と同じロックを取ってから使用の有無を見る
  PERFORM pg_advisory_xact_lock(hashtextextended('edc.rand.' || p_study_id, 0));
  IF EXISTS (SELECT 1 FROM unblinded.allocation_list_entries e JOIN unblinded.allocation_arms x
                ON x.study_id = e.study_id AND x.list_entry_id = e.id
              WHERE e.study_id = p_study_id AND e.list_id = p_list_id) THEN
    RAISE EXCEPTION 'rand_list_retire: 割付表 % は割付に使われているため使用中止にできません', p_list_id
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  UPDATE unblinded.allocation_lists l SET retired_by = edc_current_user_id(), retired_at = clock_timestamp(), retire_reason = btrim(p_reason)
   WHERE l.study_id = p_study_id AND l.id = p_list_id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'rand.list_retire', 'target_type', 'allocation_list', 'target_id', p_list_id,
    'new_value', jsonb_build_object('rand_id', v_rid), 'reason', btrim(p_reason))));
END $$;

-- ---------------------------------------------------------------------
-- 10. 緊急キーオープン（DS-09 8 章）。非盲検の接続から。その症例の群だけを返す
--     p_reauth_at: 署名の再認証（DS-02 8 章）の日時。5 分以内であること
-- ---------------------------------------------------------------------
CREATE FUNCTION rand_emergency_unblind(p_study_id bigint, p_subject_id bigint, p_reason text, p_reauth_at timestamptz)
RETURNS TABLE (out_stage integer, out_rand_id text, out_allocation_no text, out_arm text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_user  bigint := edc_current_user_id();
  v_site  bigint;
  v_ids   bigint[];
  v_no    text;
  v_event bigint;
BEGIN
  IF v_user IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_emergency_unblind: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'web' THEN
    RAISE EXCEPTION 'rand_emergency_unblind: 緊急キーオープンは画面だけです' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT su.study_site_id INTO v_site FROM subjects su WHERE su.study_id = p_study_id AND su.id = p_subject_id;
  IF NOT FOUND OR NOT edc_has_site_permission(p_study_id, v_site, 'rand.emergency_unblind') THEN
    RAISE EXCEPTION 'rand_emergency_unblind: 症例の施設で rand.emergency_unblind の権限がありません' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_reauth_at IS NULL OR p_reauth_at < now() - interval '5 minutes' OR p_reauth_at > clock_timestamp() THEN
    RAISE EXCEPTION 'REAUTH_REQUIRED: 署名の再認証から 5 分を過ぎています' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF char_length(btrim(coalesce(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'rand_emergency_unblind: 理由（5 文字以上）が要ります' USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(a.id ORDER BY a.stage), (array_agg(a.allocation_no ORDER BY a.stage))[1] INTO v_ids, v_no
    FROM allocations a WHERE a.study_id = p_study_id AND a.subject_id = p_subject_id;
  IF v_ids IS NULL THEN
    RAISE EXCEPTION 'NOT_RANDOMIZED: 症例は割り付けられていません' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  INSERT INTO unblinding_events (study_id, subject_id, allocation_id, allocation_ids, reason, reauth_at, unblinded_by, request_id)
  VALUES (p_study_id, p_subject_id, v_ids[1], v_ids, btrim(p_reason), p_reauth_at, v_user, edc_ctx('request_id'))
  RETURNING id INTO v_event;
  INSERT INTO access_logs (study_id, event, actor_id, channel, returned, request_id)
  VALUES (p_study_id, 'emergency_unblind', v_user, 'web',
          jsonb_build_object('subject_id', p_subject_id, 'allocation_no', v_no, 'unblinding_event_id', v_event)
          || edc_unblind_more_nos(p_study_id, v_ids), edc_ctx('request_id'));
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'subject.emergency_unblind', 'target_type', 'unblinding_event', 'target_id', v_event, 'target_ref', v_no,
    'subject_id', p_subject_id, 'new_value', jsonb_build_object('allocation_no', v_no, 'reauth_at', p_reauth_at)
                                             || edc_unblind_more_nos(p_study_id, v_ids),
    'reason', btrim(p_reason))));
  RETURN QUERY
  SELECT a.stage, a.rand_id, a.allocation_no, x.arm
    FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
   WHERE a.study_id = p_study_id AND a.id = ANY (v_ids)
   ORDER BY a.stage;
END $$;

-- ---------------------------------------------------------------------
-- 11. 層別因子の不一致（DS-09 9 章、決定 1）。割付時の値と、同じ記録の今の値が違うもの。群ごとの割付の群の項目も（決定 22）、
--     再割付の対象の条件の項目も（決定 23）。前の段の群の因子（SYS.ARMCD…）は変わらないため出さない
-- ---------------------------------------------------------------------
CREATE FUNCTION rand_factor_mismatches(p_study_id bigint)
RETURNS TABLE (subject_id bigint, subject_no text, allocation_no text, item text, rand_value text, rand_level text,
               current_value text, current_level text, current_version integer, level_changed boolean, rand_id text)
LANGUAGE sql STABLE AS $$
  SELECT m.subject_id, m.subject_no, m.allocation_no, m.item, m.rand_value, m.rand_level, m.current_value, m.current_level,
         m.current_version, m.level_changed, m.rand_id
    FROM (
      -- 割付因子: 割付時の値と水準、今の値と（割付に使った版の、その割付の設計での）水準
      SELECT a.seq, fx.n, a.subject_id, s.subject_no, a.allocation_no, fa ->> 'item' AS item, fa ->> 'value' AS rand_value,
             fa ->> 'level' AS rand_level, cur.value AS current_value,
             edc_rand_level(dz.design -> 'factors' -> (fx.n - 1)::integer, cur.value) AS current_level, cur.version AS current_version,
             edc_rand_level(dz.design -> 'factors' -> (fx.n - 1)::integer, cur.value) IS DISTINCT FROM fa ->> 'level' AS level_changed,
             a.rand_id
        FROM allocations a
        JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
        JOIN study_versions sv ON sv.study_id = a.study_id AND sv.id = a.study_version_id
        CROSS JOIN LATERAL (SELECT d.design FROM edc_rand_designs(sv.spec_json) d WHERE d.rand_id = a.rand_id) dz
        CROSS JOIN LATERAL jsonb_array_elements(a.factors) WITH ORDINALITY fx(fa, n)
        CROSS JOIN LATERAL (
          SELECT CASE WHEN fa ->> 'item' = 'SYS.SITE' THEN ss.site_code
                      ELSE (SELECT CASE WHEN d.state = 'value' THEN d.value END FROM item_data d
                             WHERE d.study_id = a.study_id AND d.id = (fa ->> 'id')::bigint) END AS value,
                 CASE WHEN fa ->> 'item' = 'SYS.SITE' THEN NULL
                      ELSE (SELECT d.version FROM item_data d WHERE d.study_id = a.study_id AND d.id = (fa ->> 'id')::bigint) END AS version
            FROM study_sites ss WHERE ss.study_id = a.study_id AND ss.id = s.study_site_id) cur
       WHERE a.study_id = p_study_id AND fa ->> 'item' !~ '^SYS\.ARMCD'
         AND cur.value IS DISTINCT FROM fa ->> 'value'
      UNION ALL
      -- 群の項目（群ごとの割付。決定 22）: 割付時の群（水準の欄は割付の id）、今の値とその群の割付（割付に使った版で。割付のない群は null）
      SELECT a.seq, 0, a.subject_id, s.subject_no, a.allocation_no, a.cohort ->> 'item', a.cohort ->> 'value', a.rand_id,
             cur.value, nr.rand_id, cur.version, nr.rand_id IS DISTINCT FROM a.rand_id, a.rand_id
        FROM allocations a
        JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
        JOIN study_versions sv ON sv.study_id = a.study_id AND sv.id = a.study_version_id
        CROSS JOIN LATERAL (SELECT CASE WHEN d.state = 'value' THEN d.value END AS value, d.version FROM item_data d
                             WHERE d.study_id = a.study_id AND d.id = (a.cohort ->> 'id')::bigint) cur
        LEFT JOIN LATERAL (SELECT d.rand_id FROM edc_rand_designs(sv.spec_json) d
                            WHERE d.stage = 1 AND cur.value = ANY (d.cohorts) ORDER BY d.n LIMIT 1) nr ON true
       WHERE a.study_id = p_study_id AND a.cohort IS NOT NULL
         AND cur.value IS DISTINCT FROM a.cohort ->> 'value'
      UNION ALL
      -- 再割付の対象の条件の項目（決定 23）: 割付時の値（水準の欄は割付の id）、今の値と、今の値でもその割付の条件に合うか（合えば割付の id、
      -- 合わなければ null。割付に使った版の条件で。前の段の群は見ない）
      SELECT a.seq, 0, a.subject_id, s.subject_no, a.allocation_no, a.target ->> 'item', a.target ->> 'value', a.rand_id,
             cur.value, CASE WHEN ok.hit THEN a.rand_id END, cur.version, NOT ok.hit, a.rand_id
        FROM allocations a
        JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
        JOIN study_versions sv ON sv.study_id = a.study_id AND sv.id = a.study_version_id
        CROSS JOIN LATERAL (SELECT d.target FROM edc_rand_designs(sv.spec_json) d WHERE d.rand_id = a.rand_id) dz
        CROSS JOIN LATERAL (SELECT CASE WHEN d.state = 'value' THEN d.value END AS value, d.version FROM item_data d
                             WHERE d.study_id = a.study_id AND d.id = (a.target ->> 'id')::bigint) cur
        CROSS JOIN LATERAL (SELECT coalesce(edc_rand_cond(a.target ->> 'item', dz.target ->> 'condition', cur.value), false) AS hit) ok
       WHERE a.study_id = p_study_id AND a.target IS NOT NULL
         AND cur.value IS DISTINCT FROM a.target ->> 'value') m
   ORDER BY m.seq, m.n
$$;

-- ---------------------------------------------------------------------
-- 12. リプレイ検証の結果の記録（DS-09 10 章）。非盲検の接続から。群は書かない。割付ごと（決定 22）
--     nightly = worker（経路 system）、manual = 非盲検統計担当者（画面、rand.unblinded_view）
-- ---------------------------------------------------------------------
CREATE FUNCTION rand_verification_record(p_study_id bigint, p_rand_id text, p_kind text, p_through_seq integer, p_allocations integer,
                                         p_result text, p_first_mismatch_seq integer, p_report_ref text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_id  bigint;
  v_max integer;
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL
     OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_verification_record: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT ((p_kind = 'nightly' AND edc_ctx('channel') = 'system')
          OR (p_kind = 'manual' AND edc_ctx('channel') = 'web' AND edc_has_study_permission(p_study_id, 'rand.unblinded_view'))) THEN
    RAISE EXCEPTION 'rand_verification_record: 毎晩の検証は worker、求めたときの検証は rand.unblinded_view を持つ人が画面から記録します'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM edc_rand_designs(edc_study_spec(p_study_id)) d WHERE d.rand_id = p_rand_id)
     AND NOT EXISTS (SELECT 1 FROM allocations a WHERE a.study_id = p_study_id AND a.rand_id = p_rand_id) THEN
    RAISE EXCEPTION 'rand_verification_record: 割付 % は spec にも割付の記録にもありません', p_rand_id USING ERRCODE = 'check_violation';
  END IF;
  SELECT coalesce(max(a.seq), 0) INTO v_max FROM allocations a WHERE a.study_id = p_study_id AND a.rand_id = p_rand_id;
  IF p_through_seq IS NULL OR p_through_seq > v_max THEN
    RAISE EXCEPTION 'rand_verification_record: 検証した割付順 % が割付 % の記録にありません（最大 %）', p_through_seq, p_rand_id, v_max
      USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO rand_verifications (study_id, rand_id, kind, run_by, through_seq, allocations, result, first_mismatch_seq, report_ref, request_id)
  VALUES (p_study_id, p_rand_id, p_kind, edc_current_user_id(), p_through_seq, p_allocations, p_result, p_first_mismatch_seq, p_report_ref,
          edc_ctx('request_id'))
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- ---------------------------------------------------------------------
-- 12b. シミュレーション（DS-09 11 章。2026-12-21）。依頼は rand.unblinded_view を持つ人が画面から、結果は worker（経路 system）
--      想定の形と範囲を確かめる（症例数 2〜2000・施設数 1〜200・回数 100〜20000・シード値 1〜2^31−1・症例数 × 回数 ≤ 1000 万、
--      因子は設計の因子の順で、施設ごとの施設の因子（SYS.SITE で levels なし）は割合なし、ほかは水準と割合（0〜100、小数第 1 位まで、
--      合計 100）。置換ブロック法は因子なし）。割付表方式は対象外（表そのものが割付）
-- ---------------------------------------------------------------------
CREATE FUNCTION rand_simulation_request(p_study_id bigint, p_rand_id text, p_version_id bigint, p_assumptions jsonb) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_spec    jsonb;
  v_design  jsonb;
  v_method  text;
  v_factors jsonb;
  v_af      jsonb;
  v_f       jsonb;
  v_x       jsonb;
  v_n       numeric;
  v_codes   text[];
  v_pct     numeric[];
  v_id      bigint;
  v_digest  text;
  num_ok CONSTANT text := '^[0-9]+$';
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL
     OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_simulation_request: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'web' OR NOT edc_has_study_permission(p_study_id, 'rand.unblinded_view') THEN
    RAISE EXCEPTION 'rand_simulation_request: シミュレーションは rand.unblinded_view を持つ人が画面から依頼します'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT sv.spec_json INTO v_spec FROM study_versions sv WHERE sv.study_id = p_study_id AND sv.id = p_version_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'rand_simulation_request: 版 % はこの試験にありません', p_version_id USING ERRCODE = 'check_violation';
  END IF;
  SELECT d.design INTO v_design FROM edc_rand_designs(v_spec) d WHERE d.rand_id = p_rand_id;
  IF v_design IS NULL THEN
    RAISE EXCEPTION 'RANDOMIZATION_NOT_FOUND: 割付 % はこの版の spec にありません', p_rand_id USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  v_method := v_design ->> 'method';
  IF v_method IS DISTINCT FROM 'permuted_block' AND v_method IS DISTINCT FROM 'stratified_block' AND v_method IS DISTINCT FROM 'minimization' THEN
    RAISE EXCEPTION 'rand_simulation_request: 方式 % はシミュレーションの対象外です（割付表方式は表そのものが割付）', v_method
      USING ERRCODE = 'check_violation';
  END IF;

  -- 想定の数
  IF jsonb_typeof(p_assumptions) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'rand_simulation_request: 想定がありません' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT (coalesce(p_assumptions ->> 'subjects', '') ~ num_ok AND (p_assumptions ->> 'subjects')::numeric BETWEEN 2 AND 2000
          AND coalesce(p_assumptions ->> 'sites', '') ~ num_ok AND (p_assumptions ->> 'sites')::numeric BETWEEN 1 AND 200
          AND coalesce(p_assumptions ->> 'reps', '') ~ num_ok AND (p_assumptions ->> 'reps')::numeric BETWEEN 100 AND 20000
          AND coalesce(p_assumptions ->> 'seed', '') ~ num_ok AND (p_assumptions ->> 'seed')::numeric BETWEEN 1 AND 2147483647
          AND jsonb_typeof(p_assumptions -> 'subjects') = 'number' AND jsonb_typeof(p_assumptions -> 'sites') = 'number'
          AND jsonb_typeof(p_assumptions -> 'reps') = 'number' AND jsonb_typeof(p_assumptions -> 'seed') = 'number') THEN
    RAISE EXCEPTION 'rand_simulation_request: 症例数（2〜2000）・施設数（1〜200）・回数（100〜20000）・シード値（1〜2147483647）は整数にしてください'
      USING ERRCODE = 'check_violation';
  END IF;
  IF (p_assumptions ->> 'subjects')::numeric * (p_assumptions ->> 'reps')::numeric > 10000000 THEN
    RAISE EXCEPTION 'rand_simulation_request: 症例数 × 回数は 1000 万以下にしてください' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_assumptions) k WHERE k NOT IN ('subjects', 'sites', 'reps', 'seed', 'factors')) THEN
    RAISE EXCEPTION 'rand_simulation_request: 想定に知らない項目があります' USING ERRCODE = 'check_violation';
  END IF;

  -- 因子の水準の割合（設計の因子の順）
  v_factors := CASE WHEN v_method = 'permuted_block' THEN '[]'::jsonb ELSE coalesce(v_design -> 'factors', '[]'::jsonb) END;
  v_af := p_assumptions -> 'factors';
  IF jsonb_typeof(v_af) IS DISTINCT FROM 'array' OR jsonb_array_length(v_af) <> jsonb_array_length(v_factors) THEN
    RAISE EXCEPTION 'rand_simulation_request: 想定の因子は設計の因子（% 個）と同じ順に並べてください', jsonb_array_length(v_factors)
      USING ERRCODE = 'check_violation';
  END IF;
  FOR i IN 0 .. jsonb_array_length(v_factors) - 1 LOOP
    v_f := v_factors -> i;
    v_x := v_af -> i;
    IF jsonb_typeof(v_x) IS DISTINCT FROM 'object' OR v_x ->> 'item' IS DISTINCT FROM v_f ->> 'item'
       OR EXISTS (SELECT 1 FROM jsonb_object_keys(v_x) k WHERE k NOT IN ('item', 'levels', 'percents')) THEN
      RAISE EXCEPTION 'rand_simulation_request: 想定の % 番目の因子が設計の因子（%）と違います', i + 1, v_f ->> 'item' USING ERRCODE = 'check_violation';
    END IF;
    IF v_f ->> 'item' = 'SYS.SITE' AND jsonb_typeof(v_f -> 'levels') IS DISTINCT FROM 'array' THEN
      IF jsonb_typeof(v_x -> 'levels') IS DISTINCT FROM 'null' OR jsonb_typeof(v_x -> 'percents') IS DISTINCT FROM 'null' THEN
        RAISE EXCEPTION 'rand_simulation_request: 施設ごとの施設の因子は割合を持ちません（施設数で均等）' USING ERRCODE = 'check_violation';
      END IF;
      CONTINUE;
    END IF;
    IF jsonb_typeof(v_x -> 'levels') IS DISTINCT FROM 'array' OR jsonb_typeof(v_x -> 'percents') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_x -> 'levels') NOT BETWEEN 1 AND 200
       OR jsonb_array_length(v_x -> 'levels') <> jsonb_array_length(v_x -> 'percents')
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_x -> 'levels') e WHERE jsonb_typeof(e) <> 'string' OR e #>> '{}' = '' OR strpos(e #>> '{}', '|') > 0)
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_x -> 'percents') e
                   WHERE jsonb_typeof(e) <> 'number' OR (e #>> '{}')::numeric NOT BETWEEN 0 AND 100
                      OR (e #>> '{}')::numeric <> round((e #>> '{}')::numeric, 1)) THEN
      RAISE EXCEPTION 'rand_simulation_request: 因子 % の水準と割合（0〜100、小数第 1 位まで）を同じ数だけ並べてください', v_f ->> 'item'
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT array_agg(e #>> '{}' ORDER BY n) INTO v_codes FROM jsonb_array_elements(v_x -> 'levels') WITH ORDINALITY t(e, n);
    SELECT array_agg((e #>> '{}')::numeric ORDER BY n) INTO v_pct FROM jsonb_array_elements(v_x -> 'percents') WITH ORDINALITY t(e, n);
    IF (SELECT count(DISTINCT c) FROM unnest(v_codes) c) <> cardinality(v_codes) THEN
      RAISE EXCEPTION 'rand_simulation_request: 因子 % の水準が重なっています', v_f ->> 'item' USING ERRCODE = 'check_violation';
    END IF;
    SELECT sum(x) INTO v_n FROM unnest(v_pct) x;
    IF v_n <> 100 THEN
      RAISE EXCEPTION 'rand_simulation_request: 因子 % の割合の合計が 100 ではありません（%）', v_f ->> 'item', v_n USING ERRCODE = 'check_violation';
    END IF;
    -- 設計に水準（levels）があれば、そのコードと同じ並び
    IF jsonb_typeof(v_f -> 'levels') = 'array'
       AND v_codes IS DISTINCT FROM ARRAY(SELECT l ->> 'code' FROM jsonb_array_elements(v_f -> 'levels') WITH ORDINALITY t(l, n) ORDER BY n) THEN
      RAISE EXCEPTION 'rand_simulation_request: 因子 % の水準が設計の水準と違います', v_f ->> 'item' USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;

  v_digest := rand_design_digest(v_design);
  INSERT INTO rand_simulations (study_id, rand_id, study_version_id, design_digest, assumptions, requested_by, request_id)
  VALUES (p_study_id, p_rand_id, p_version_id, v_digest, p_assumptions, edc_current_user_id(), edc_ctx('request_id'))
  RETURNING id INTO v_id;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'rand.simulation_request', 'target_type', 'rand_simulation', 'target_id', v_id,
    'new_value', jsonb_build_object('rand_id', p_rand_id, 'study_version_id', p_version_id, 'design_digest', v_digest,
                                    'assumptions', p_assumptions))));
  RETURN v_id;
END $$;

-- 結果（worker）。p_error があれば失敗、なければ完了（突き合わせの結果と報告の置き場所・SHA-256）
CREATE FUNCTION rand_simulation_finish(p_study_id bigint, p_id bigint, p_rule_check text, p_report_ref text, p_report_sha256 text,
                                       p_error text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_status text;
BEGIN
  IF edc_current_user_id() IS NULL OR edc_ctx('request_id') IS NULL OR p_study_id IS NULL
     OR NOT (p_study_id = ANY (edc_current_study_ids())) THEN
    RAISE EXCEPTION 'rand_simulation_finish: 試験 % は現在の試験スコープにありません', p_study_id USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF edc_ctx('channel') IS DISTINCT FROM 'system' THEN
    RAISE EXCEPTION 'rand_simulation_finish: 結果は worker が書きます' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT s.status INTO v_status FROM rand_simulations s WHERE s.study_id = p_study_id AND s.id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'rand_simulation_finish: シミュレーション % がありません', p_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_status <> 'queued' THEN
    RAISE EXCEPTION 'rand_simulation_finish: シミュレーション % は終わっています（%）', p_id, v_status USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF p_error IS NOT NULL THEN
    UPDATE rand_simulations s SET status = 'failed', finished_at = clock_timestamp(), error = left(p_error, 2000)
     WHERE s.study_id = p_study_id AND s.id = p_id;
  ELSE
    UPDATE rand_simulations s SET status = 'done', finished_at = clock_timestamp(), rule_check = p_rule_check,
                                  report_ref = p_report_ref, report_sha256 = p_report_sha256
     WHERE s.study_id = p_study_id AND s.id = p_id;
  END IF;
  PERFORM audit_append(p_study_id, jsonb_build_array(jsonb_build_object(
    'action', 'rand.simulation_finish', 'target_type', 'rand_simulation', 'target_id', p_id,
    'new_value', CASE WHEN p_error IS NOT NULL THEN jsonb_build_object('status', 'failed', 'error', left(p_error, 2000))
                      ELSE jsonb_build_object('status', 'done', 'rule_check', p_rule_check, 'report_sha256', p_report_sha256) END)));
END $$;

-- ---------------------------------------------------------------------
-- 13. 再計算用の記録（DS-09 10.1）。edc_unblinded だけが読む
-- ---------------------------------------------------------------------
-- 割付ごとに検証する（決定 22）: 記録には割付の id（rand_id）を付け、検証に渡すときは 1 つの割付の行だけを渡す
-- 層と水準は本当の値（群の記録の側。盲検の試験の前の段の群の因子は割付の記録では伏せてある。決定 23）
CREATE VIEW unblinded.rand_replay WITH (security_invoker = true) AS
SELECT a.study_id, a.rand_id, a.seq, a.allocation_no, a.design_digest, a.method, x.stratum, to_jsonb(x.levels) AS levels,
       x.u, x.v, x.block_no, x.block_size, x.block_pos, e.list_id, e.seq AS list_seq,
       x.arm, x.counts, x.imbalance, x.best
  FROM allocations a
  JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
  LEFT JOIN unblinded.allocation_list_entries e ON e.study_id = x.study_id AND e.id = x.list_entry_id;

-- 割付・設計ごとの spec の割付の設計。study_versions は edc_unblinded に与えないため、所有者の権限で読む（RLS は効く）
CREATE VIEW unblinded.rand_replay_designs AS
SELECT DISTINCT ON (a.study_id, a.rand_id, a.design_digest) a.study_id, a.rand_id, a.design_digest,
       (SELECT d.design FROM edc_rand_designs(sv.spec_json) d WHERE d.rand_id = a.rand_id) AS design
  FROM allocations a JOIN study_versions sv ON sv.study_id = a.study_id AND sv.id = a.study_version_id
 ORDER BY a.study_id, a.rand_id, a.design_digest, a.seq;

CREATE VIEW unblinded.rand_replay_lists WITH (security_invoker = true) AS
SELECT e.study_id, l.rand_id, e.list_id, l.retired_at IS NOT NULL AS retired, e.stratum, e.seq, e.arm, e.rand_no
  FROM unblinded.allocation_list_entries e
  JOIN unblinded.allocation_lists l ON l.study_id = e.study_id AND l.id = e.list_id;

-- 失った割付を入れ直すための記録（決定 25）。1 行 = 1 割付（割付順）。割付群の出力の zip（控え）と管理タスク edc:rand:lost が使う。
-- 残りは同じ計算で決まるので、ブロック・数・不均衡は入れない
CREATE FUNCTION unblinded.rand_restore_rows(p_study_id bigint) RETURNS TABLE (seq integer, line jsonb)
LANGUAGE sql STABLE AS $$
  SELECT a.seq, jsonb_build_object(
           'seq', a.seq, 'allocation_no', a.allocation_no, 'site_code', ss.site_code, 'subject_no', s.subject_no, 'stage', a.stage,
           'rand_id', a.rand_id, 'method', a.method, 'design_digest', a.design_digest, 'allocated_on', a.allocated_on,
           'allocated_at', a.allocated_at, 'allocated_by', u.login, 'cohort', a.cohort ->> 'value', 'target', a.target ->> 'value',
           'stratum', x.stratum, 'levels', x.levels, 'arm', x.arm, 'u', x.u, 'v', x.v, 'list_sha256', l.file_sha256, 'list_seq', e.seq)
    FROM allocations a
    JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
    JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
    JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
    JOIN users u ON u.id = a.allocated_by
    LEFT JOIN unblinded.allocation_list_entries e ON e.study_id = x.study_id AND e.id = x.list_entry_id
    LEFT JOIN unblinded.allocation_lists l ON l.study_id = e.study_id AND l.id = e.list_id
   WHERE a.study_id = p_study_id
   ORDER BY a.seq
$$;

-- ---------------------------------------------------------------------
-- 14. RLS（試験ごと。所有者にも適用）
-- ---------------------------------------------------------------------
ALTER TABLE allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE allocations FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON allocations
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE unblinded.allocation_arms ENABLE ROW LEVEL SECURITY;
ALTER TABLE unblinded.allocation_arms FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON unblinded.allocation_arms
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE unblinded.allocation_lists ENABLE ROW LEVEL SECURITY;
ALTER TABLE unblinded.allocation_lists FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON unblinded.allocation_lists
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE unblinded.allocation_list_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE unblinded.allocation_list_entries FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON unblinded.allocation_list_entries
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE unblinding_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE unblinding_events FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON unblinding_events
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE rand_verifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE rand_verifications FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON rand_verifications
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

ALTER TABLE rand_simulations ENABLE ROW LEVEL SECURITY;
ALTER TABLE rand_simulations FORCE ROW LEVEL SECURITY;
CREATE POLICY study_scope ON rand_simulations
  USING (study_id = ANY (edc_current_study_ids())) WITH CHECK (study_id = ANY (edc_current_study_ids()));

-- ---------------------------------------------------------------------
-- 15. 権限。書くのは関数だけ（INSERT・UPDATE・DELETE は与えない）。
--     edc_app: 群なしの記録の読み取り・割付・非盲検試験の群・不一致の一覧。unblinded スキーマは使えない
--     edc_unblinded: 群・割付表・再計算用の記録の読み取り、割付表の登録・使用中止、緊急キーオープン、検証の記録
--     シミュレーション（群なし）: edc_app が読み、依頼（画面）と結果（worker）を関数で書く
--     入れ直し（rand_restore_allocation）と割付の本体（edc_rand_allocate）は与えない（所有者の管理の接続だけ）
--     計算の部品（rand_u48・rand_pick・rand_imbalance・rand_check_design・rand_list_guard）は与えない
-- ---------------------------------------------------------------------
GRANT SELECT ON allocations, unblinding_events, rand_verifications TO edc_app, edc_unblinded;
GRANT SELECT ON rand_simulations TO edc_app;
GRANT EXECUTE ON FUNCTION rand_simulation_request(bigint, text, bigint, jsonb),
                          rand_simulation_finish(bigint, bigint, text, text, text, text) TO edc_app;
GRANT SELECT ON unblinded.allocation_arms, unblinded.allocation_lists, unblinded.allocation_list_entries,
                unblinded.rand_replay, unblinded.rand_replay_designs, unblinded.rand_replay_lists TO edc_unblinded;
GRANT EXECUTE ON FUNCTION rand_allocate(bigint, bigint), rand_open_arm(bigint, bigint), rand_factor_mismatches(bigint),
                          edc_rand_level(jsonb, text), edc_rand_cond(text, text, text), edc_rand_cmp(text, text, text) TO edc_app;
GRANT EXECUTE ON FUNCTION rand_design_digest(jsonb), edc_subject_rand_next(bigint, bigint), edc_unblind_more_nos(bigint, bigint[])
  TO edc_app, edc_unblinded;
GRANT EXECUTE ON FUNCTION unblinded.rand_restore_rows(bigint) TO edc_unblinded;
GRANT EXECUTE ON FUNCTION rand_list_upload(bigint, text, jsonb, text, text), rand_list_retire(bigint, bigint, text),
                          rand_emergency_unblind(bigint, bigint, text, timestamptz),
                          rand_verification_record(bigint, text, text, integer, integer, text, integer, text) TO edc_unblinded;

COMMIT;
RESET ROLE;
