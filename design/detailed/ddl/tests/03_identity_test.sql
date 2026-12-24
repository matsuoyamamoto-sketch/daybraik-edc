-- =====================================================================
-- 03_identity_test.sql  Identity の DDL のテスト（DS-02 16 章 ①〜⑨、⑩ ログイン ID の変更と前の ID（DS-02 3.1。2026-12-19））
--
-- 実行: 00_bootstrap_roles.sql・01_foundation.sql・02_identity.sql を適用した空のデータベースに、
--       スーパーユーザーで psql -v ON_ERROR_STOP=1 -f で実行する。
--       （01_foundation_test.sql のデータはパスワードのない有効な利用者を作るため、別のデータベースで行う）
-- 合格: 最後に「結果: すべて合格」と出る。不合格の項目があれば、その時点でエラーで止まる。
-- 注意: テストデータを作るため、本番・UAT のデータベースでは実行しない。データはすべて架空。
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

CREATE FUNCTION pg_temp.ctx(p_user bigint) RETURNS void
LANGUAGE sql AS $$
  SELECT set_config('app.user_id', p_user::text, true),
         set_config('app.study_ids', '{}', true),
         set_config('app.channel', 'web', true),
         set_config('app.origin', 'human', true),
         set_config('app.request_id', 'req_' || lpad(p_user::text, 26, '0'), true),
         set_config('app.mcp_plan_id', '', true),
         set_config('app.tz', 'Asia/Tokyo', true),
         set_config('app.global_read', 'off', true);
$$;
-- テスト用のハッシュ（中身に意味はない）
CREATE FUNCTION pg_temp.h(p text) RETURNS bytea LANGUAGE sql AS $$ SELECT sha256(convert_to(p, 'UTF8')) $$;
GRANT EXECUTE ON FUNCTION pg_temp.ok(boolean, text), pg_temp.fails(text, text, text), pg_temp.ctx(bigint),
                          pg_temp.h(text) TO edc_app, edc_unblinded;

-- ---------------------------------------------------------------------
-- 準備: 管理者（ID 2）はマイグレーションで作った体（本人確認はシステム利用者の記録）。
--       利用者 3 は招待中。クライアント 1 つ
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(1);
INSERT INTO users (id, login, email, name_ja, status, password_digest, password_changed_at, activated_at,
                   identity_verified_at, identity_verified_by, identity_verification_method)
VALUES (2, 'admin.test', 'admin.test@example.invalid', '管理者 試験', 'active', '$2a$12$fictional', now(), now(),
        now(), 1, 'staff_directory');
INSERT INTO users (id, login, email, name_ja, status, invited_at, invited_by)
VALUES (3, 'crc.test', 'crc.test@example.invalid', 'CRC 試験', 'invited', now(), 2);
INSERT INTO oauth_applications (name, uid, redirect_uri, scopes)
VALUES ('Claude Code', 'claude-code', 'http://localhost:53682/callback', 'edc.read edc.write');
SELECT pg_temp.ok((SELECT id FROM oauth_applications WHERE uid = 'claude-code') = 1, '準備 クライアントの ID は 1');
COMMIT;
RESET ROLE;
-- ID を指定して作った利用者の分、連番を進める（アプリには連番の UPDATE 権限がないため、ここだけスーパーユーザーで）
SELECT setval(pg_get_serial_sequence('users', 'id'), 3);
SET ROLE edc_app;

-- ---------------------------------------------------------------------
-- ③ 有効にするには本人確認・パスワードが必要
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(2);
SELECT pg_temp.fails($$UPDATE users SET status = 'active', activated_at = now() WHERE id = 3$$, '23514',
                     '③ パスワード・本人確認がないと有効にできない');
SELECT pg_temp.fails($$UPDATE users SET status = 'active', activated_at = now(), password_digest = '$2a$12$x',
                              password_changed_at = now() WHERE id = 3$$, '23514',
                     '③ 本人確認がないと有効にできない');
SELECT pg_temp.fails($$UPDATE users SET identity_verified_at = now(), identity_verification_method = 'photo_id'
                       WHERE id = 3$$, '23514', '③ 本人確認は確認者と組で記録する');
SELECT pg_temp.fails($$UPDATE users SET identity_verified_at = now(), identity_verified_by = 3,
                              identity_verification_method = 'photo_id' WHERE id = 3$$, '23514',
                     '③ 自分で自分の本人確認はできない');
SELECT pg_temp.fails($$UPDATE users SET identity_verified_at = now(), identity_verified_by = 2,
                              identity_verification_method = 'other' WHERE id = 3$$, '23514',
                     '③ 方法が other なら備考が必要');
UPDATE users SET identity_verified_at = now(), identity_verified_by = 2, identity_verification_method = 'photo_id'
 WHERE id = 3;
UPDATE users SET status = 'active', activated_at = now(), password_digest = '$2a$12$fictional3',
                 password_changed_at = now() WHERE id = 3;
SELECT pg_temp.ok((SELECT status FROM users WHERE id = 3) = 'active', '③ 本人確認・パスワードがそろえば有効にできる');
INSERT INTO password_histories (user_id, password_digest) VALUES (3, '$2a$12$fictional3');
-- ロック・無効の組
SELECT pg_temp.fails($$UPDATE users SET locked_at = now() WHERE id = 3$$, '23514', '③ ロックには理由が必要');
SELECT pg_temp.fails($$UPDATE users SET locked_at = now(), lock_reason = 'admin' WHERE id = 3$$, '23514',
                     '③ ロックの理由は連続失敗だけ');
UPDATE users SET locked_at = now(), lock_reason = 'failed_attempts', failed_attempts = 5 WHERE id = 3;
UPDATE users SET locked_at = NULL, lock_reason = NULL, failed_attempts = 0 WHERE id = 3;
SELECT pg_temp.fails($$UPDATE users SET status = 'disabled' WHERE id = 3$$, '23514', '③ 無効には日時・理由が必要');
SELECT pg_temp.fails($$UPDATE users SET failed_attempts = -1 WHERE id = 3$$, '23514', '③ 失敗回数は負にならない');
COMMIT;

-- ---------------------------------------------------------------------
-- ④ メールの一意性（大文字・小文字を区別しない。人のアカウントはメール必須）
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(2);
SELECT pg_temp.fails($$INSERT INTO users (login, email, name_ja) VALUES ('crc.test2', 'CRC.Test@Example.invalid', 'CRC 2')$$,
                     '23505', '④ 同じメールは大文字・小文字が違っても登録できない');
SELECT pg_temp.fails($$INSERT INTO users (login, name_ja) VALUES ('crc.test3', 'CRC 3')$$, '23514',
                     '④ 人のアカウントはメールが必要');
COMMIT;

-- ---------------------------------------------------------------------
-- ① 有効なセッションは 1 人 1 つ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(3);
INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
VALUES (3, pg_temp.h('session-a'), now() + interval '12 hours', now());
SELECT pg_temp.fails($$INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
                       VALUES (3, pg_temp.h('session-b'), now() + interval '12 hours', now())$$, '23505',
                     '① 有効なセッションがあると 2 つ目は作れない');
SELECT pg_temp.fails($$UPDATE user_sessions SET ended_at = now() WHERE user_id = 3$$, '23514',
                     '① 終了には理由が必要');
UPDATE user_sessions SET ended_at = now(), end_reason = 'superseded' WHERE user_id = 3 AND ended_at IS NULL;
INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
VALUES (3, pg_temp.h('session-b'), now() + interval '12 hours', now());
SELECT pg_temp.ok((SELECT count(*) FROM user_sessions WHERE user_id = 3) = 2
                  AND (SELECT count(*) FROM user_sessions WHERE user_id = 3 AND ended_at IS NULL) = 1,
                  '① 前のセッションを終えれば新しく作れる');
SELECT pg_temp.fails($$INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
                       VALUES (2, '\x00'::bytea, now() + interval '1 hour', now())$$, '23514',
                     '① セッションの値はハッシュ（32 バイト）だけ');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑥ 有効な TOTP は 1 人 1 つ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(3);
INSERT INTO mfa_credentials (user_id, secret_ciphertext, confirmed_at) VALUES (3, 'fictional-ciphertext-1', now());
SELECT pg_temp.ok((SELECT id FROM mfa_credentials WHERE user_id = 3) = 1, '準備 TOTP の ID は 1');
INSERT INTO mfa_recovery_codes (user_id, credential_id, code_hmac)
SELECT 3, 1, encode(pg_temp.h('rc-' || g), 'hex') FROM generate_series(1, 10) g;
SELECT pg_temp.fails($$INSERT INTO mfa_credentials (user_id, secret_ciphertext) VALUES (3, 'fictional-ciphertext-2')$$,
                     '23505', '⑥ 有効な TOTP があると 2 つ目は登録できない');
SELECT pg_temp.fails($$UPDATE mfa_credentials SET disabled_at = now() WHERE id = 1$$, '23514',
                     '⑥ 無効化には理由が必要');
UPDATE mfa_credentials SET disabled_at = now(), disabled_by = 2, disable_reason = 'admin_reset' WHERE id = 1;
UPDATE mfa_recovery_codes SET invalidated_at = now() WHERE credential_id = 1;
INSERT INTO mfa_credentials (user_id, secret_ciphertext) VALUES (3, 'fictional-ciphertext-2');
SELECT pg_temp.ok((SELECT count(*) FROM mfa_credentials WHERE user_id = 3 AND disabled_at IS NULL) = 1,
                  '⑥ 前の TOTP を無効にすれば再登録できる');
SELECT pg_temp.fails($$UPDATE mfa_recovery_codes SET used_at = now() WHERE credential_id = 1$$, '23514',
                     '⑥ 無効にした復旧コードは使えない');
COMMIT;

-- ---------------------------------------------------------------------
-- ② 有効な認可は 1 人・クライアントごとに 1 つ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(3);
INSERT INTO oauth_grant_families (user_id, application_id, scopes, expires_at)
VALUES (3, 1, 'edc.read', now() + interval '7 days');
SELECT pg_temp.ok((SELECT id FROM oauth_grant_families WHERE user_id = 3) = 1, '準備 認可の ID は 1');
INSERT INTO oauth_access_tokens (resource_owner_id, application_id, family_id, token, refresh_token, expires_in, scopes, resource)
VALUES (3, 1, 1, 'at-hash-1', 'rt-hash-1', 900, 'edc.read', 'https://edc.example.invalid/mcp');
SELECT pg_temp.fails($$INSERT INTO oauth_grant_families (user_id, application_id, scopes, expires_at)
                       VALUES (3, 1, 'edc.read', now() + interval '7 days')$$, '23505',
                     '② 有効な認可があると 2 つ目は作れない');
SELECT pg_temp.fails($$UPDATE oauth_grant_families SET revoked_at = now(), revoke_reason = 'forgot' WHERE id = 1$$,
                     '23514', '② 失効の理由は決められたものだけ');
UPDATE oauth_grant_families SET revoked_at = now(), revoke_reason = 'superseded' WHERE id = 1;
UPDATE oauth_access_tokens SET revoked_at = now() WHERE family_id = 1;
INSERT INTO oauth_grant_families (user_id, application_id, scopes, expires_at)
VALUES (3, 1, 'edc.read', now() + interval '7 days');
SELECT pg_temp.ok((SELECT count(*) FROM oauth_grant_families WHERE user_id = 3 AND revoked_at IS NULL) = 1,
                  '② 前の認可を失効させれば新しく作れる');
SELECT pg_temp.fails($$INSERT INTO oauth_access_tokens (resource_owner_id, application_id, family_id, token, expires_in, resource)
                       VALUES (3, 1, 1, 'at-hash-x', 86400, 'https://edc.example.invalid/mcp')$$, '23514',
                     '② アクセストークンの有効期間は 1 時間まで');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑤ 公開クライアントだけ・PKCE は S256 だけ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(2);
SELECT pg_temp.fails($$INSERT INTO oauth_applications (name, uid, redirect_uri, confidential)
                       VALUES ('x', 'client-x', 'http://localhost:53682/callback', true)$$, '23514',
                     '⑤ 機密クライアントは登録できない');
SELECT pg_temp.fails($$INSERT INTO oauth_applications (name, uid, redirect_uri, secret)
                       VALUES ('x', 'client-x', 'http://localhost:53682/callback', 's')$$, '23514',
                     '⑤ クライアントシークレットは持たない');
SELECT pg_temp.fails($$INSERT INTO oauth_applications (name, uid, redirect_uri)
                       VALUES ('x', 'client-x', 'http://attacker.example/callback')$$, '23514',
                     '⑤ http のリダイレクト先はループバックだけ');
SELECT pg_temp.fails($$INSERT INTO oauth_applications (name, uid, redirect_uri)
                       VALUES ('x', 'client-x', 'http://localhost:53682/callback http://localhost:1/x')$$, '23514',
                     '⑤ リダイレクト先は 1 つだけ');
SELECT pg_temp.fails(format($$INSERT INTO oauth_access_grants (resource_owner_id, application_id, token, expires_in,
                         redirect_uri, code_challenge, code_challenge_method, resource)
                       VALUES (3, 1, 'code-hash-1', 60, 'http://localhost:53682/callback', %L, 'plain',
                               'https://edc.example.invalid/mcp')$$, repeat('a', 43)), '23514',
                     '⑤ PKCE の plain は受け付けない');
INSERT INTO oauth_access_grants (resource_owner_id, application_id, token, expires_in, redirect_uri,
                                 code_challenge, code_challenge_method, resource)
VALUES (3, 1, 'code-hash-1', 60, 'http://localhost:53682/callback', repeat('a', 43), 'S256',
        'https://edc.example.invalid/mcp');
SELECT pg_temp.ok(true, '⑤ S256 の認可コードは記録できる');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑦ 新しいアクセスログの出来事を書ける
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(3);
INSERT INTO access_logs (study_id, event, actor_id, channel, request_id) VALUES
  (0, 'session_superseded', 3, 'web', 'req_00000000000000000000000003'),
  (0, 'recovery_code_used', 3, 'web', 'req_00000000000000000000000003'),
  (0, 'oauth_authorized', 3, 'web', 'req_00000000000000000000000003'),
  (0, 'oauth_denied', 3, 'web', 'req_00000000000000000000000003'),
  (0, 'token_reuse_detected', 3, 'mcp', 'req_00000000000000000000000003'),
  (0, 'token_revoked', 3, 'system', 'req_00000000000000000000000003');
INSERT INTO access_logs (study_id, event, login_attempted, channel, request_id)
VALUES (0, 'password_reset_requested', 'no.such.user', 'web', 'req_00000000000000000000000003');
SELECT pg_temp.ok(true, '⑦ DS-02 の出来事 7 種を書ける（再設定の要求は操作者なしで書ける）');
SELECT pg_temp.fails($$INSERT INTO access_logs (study_id, event, channel, request_id)
                       VALUES (0, 'session_superseded', 'web', 'req_00000000000000000000000003')$$, '23514',
                     '⑦ 再設定の要求・ログイン失敗以外は操作者が必要');
SELECT pg_temp.fails($$INSERT INTO access_logs (study_id, event, actor_id, channel, request_id)
                       VALUES (0, 'password_guess', 3, 'web', 'req_00000000000000000000000003')$$, '23514',
                     '⑦ 決められていない出来事は書けない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑧ DELETE できない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(2);
SELECT pg_temp.fails('DELETE FROM user_sessions', '42501', '⑧ セッションを削除できない');
SELECT pg_temp.fails('DELETE FROM oauth_access_tokens', '42501', '⑧ トークンを削除できない');
SELECT pg_temp.fails('DELETE FROM password_histories', '42501', '⑧ パスワードの履歴を削除できない');
SELECT pg_temp.fails('DELETE FROM mfa_recovery_codes', '42501', '⑧ 復旧コードを削除できない');
SELECT pg_temp.fails('DELETE FROM users WHERE id = 3', '42501', '⑧ 利用者を削除できない');
COMMIT;

-- ---------------------------------------------------------------------
-- ⑨ システム利用者には付けられない
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(2);
SELECT pg_temp.fails($$UPDATE users SET password_digest = '$2a$12$x' WHERE id = 1$$, '23514',
                     '⑨ システム利用者はパスワードを持てない');
SELECT pg_temp.fails($$INSERT INTO user_sessions (user_id, token_digest, expires_at, mfa_verified_at)
                       VALUES (1, pg_temp.h('sys'), now() + interval '1 hour', now())$$, '23514',
                     '⑨ システム利用者はセッションを持てない');
SELECT pg_temp.fails($$INSERT INTO mfa_credentials (user_id, secret_ciphertext) VALUES (1, 'x')$$, '23514',
                     '⑨ システム利用者は TOTP を持てない');
SELECT pg_temp.fails($$INSERT INTO oauth_grant_families (user_id, application_id, scopes, expires_at)
                       VALUES (1, 1, 'edc.read', now() + interval '7 days')$$, '23514',
                     '⑨ システム利用者は OAuth の認可を持てない');
SELECT pg_temp.fails($$INSERT INTO one_time_tokens (user_id, purpose, token_digest, created_by, expires_at)
                       VALUES (1, 'password_reset', pg_temp.h('sys'), 2, now() + interval '1 hour')$$, '23514',
                     '⑨ システム利用者には再設定のリンクを作れない');
COMMIT;

-- ---------------------------------------------------------------------
-- 追加: 招待・再設定のリンクは 1 人・用途ごとに 1 つ
-- ---------------------------------------------------------------------
BEGIN;
SELECT pg_temp.ctx(2);
INSERT INTO one_time_tokens (user_id, purpose, token_digest, created_by, expires_at)
VALUES (3, 'password_reset', pg_temp.h('reset-1'), 3, now() + interval '1 hour');
SELECT pg_temp.fails($$INSERT INTO one_time_tokens (user_id, purpose, token_digest, created_by, expires_at)
                       VALUES (3, 'password_reset', pg_temp.h('reset-2'), 3, now() + interval '1 hour')$$, '23505',
                     '追加 未使用のリンクがあると 2 つ目は作れない');
UPDATE one_time_tokens SET superseded_at = now() WHERE user_id = 3 AND purpose = 'password_reset' AND used_at IS NULL;
INSERT INTO one_time_tokens (user_id, purpose, token_digest, created_by, expires_at)
VALUES (3, 'password_reset', pg_temp.h('reset-2'), 3, now() + interval '1 hour');
SELECT pg_temp.ok(true, '追加 前のリンクを無効にすれば再送できる');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑩ ログイン ID の変更と前の ID（DS-02 3.1。2026-12-19 のユーザーの決定）。利用者 4・5 を作って試す
-- ---------------------------------------------------------------------
SET ROLE edc_app;
BEGIN;
SELECT pg_temp.ctx(2);
INSERT INTO users (id, login, email, name_ja, status, invited_at, invited_by)
VALUES (4, 'old.mail@example.invalid', 'Old.Mail@example.invalid', '架空 変える人', 'invited', now(), 2),
       (5, 'other@example.invalid', 'other@example.invalid', '架空 ほかの人', 'invited', now(), 2);
SELECT pg_temp.fails($$UPDATE users SET login = 'new.mail@example.invalid' WHERE id = 4$$, '23514',
                     '⑩ ログイン ID はメール（小文字）に合わせて変えるときだけ変えられる');
SELECT pg_temp.fails($$UPDATE users SET login = 'system2', email = NULL WHERE id = 1$$, '42501', '⑩ システム利用者のログイン ID は変えられない');
UPDATE users SET email = 'New.Mail@example.invalid', login = 'new.mail@example.invalid' WHERE id = 4;
SELECT pg_temp.ok((SELECT user_id = 4 AND login = 'old.mail@example.invalid' AND replaced_by = 2 AND replaced_at IS NOT NULL
                     FROM user_login_history WHERE user_id = 4),
                  '⑩ メールに合わせて変えると前の ID を履歴に残す（変えた人・日時）');
UPDATE users SET email = 'NEW.mail@example.invalid', login = 'NEW.MAIL@example.invalid' WHERE id = 4;
SELECT pg_temp.ok((SELECT count(*) FROM user_login_history WHERE user_id = 4) = 1, '⑩ 大小文字だけの違いは変更として残さない');
UPDATE users SET email = 'new.mail@example.invalid', login = 'new.mail@example.invalid' WHERE id = 4;
SELECT pg_temp.fails($$INSERT INTO users (login, email, name_ja) VALUES ('OLD.mail@example.invalid', 'x1@example.invalid', '架空 x1')$$,
                     '23505', '⑩ ほかの人が前に使ったログイン ID では作れない（大小文字を問わない）');
SELECT pg_temp.fails($$UPDATE users SET email = 'old.mail@example.invalid', login = 'old.mail@example.invalid' WHERE id = 5$$,
                     '23505', '⑩ ほかの人が前に使ったログイン ID には変えられない');
UPDATE users SET email = 'old.mail@example.invalid', login = 'old.mail@example.invalid' WHERE id = 4;
SELECT pg_temp.ok((SELECT login FROM users WHERE id = 4) = 'old.mail@example.invalid'
                  AND (SELECT count(*) FROM user_login_history WHERE user_id = 4) = 2,
                  '⑩ 同じ人は前の ID に戻せる（戻す前の ID も履歴に残る）');
SELECT pg_temp.ok((SELECT array_agg(x ORDER BY x) FROM edc_login_user_ids('NEW.MAIL@example.invalid') x) = '{4}'
                  AND (SELECT array_agg(x ORDER BY x) FROM edc_login_user_ids('old.mail@example.invalid') x) = '{4}'
                  AND NOT EXISTS (SELECT 1 FROM edc_login_user_ids('nobody@example.invalid')),
                  '⑩ 今の ID でも前の ID でも同じ利用者を引ける（大小文字を問わない）');
SELECT pg_temp.fails($$INSERT INTO user_login_history (user_id, login) VALUES (5, 'x@example.invalid')$$, '42501',
                     '⑩ アプリは前の ID の履歴を書けない（トリガだけ）');
SELECT pg_temp.fails($$UPDATE user_login_history SET login = 'x' WHERE user_id = 4$$, '42501', '⑩ 履歴は変えられない');
SELECT pg_temp.fails($$DELETE FROM user_login_history WHERE user_id = 4$$, '42501', '⑩ 履歴は消せない');
COMMIT;
RESET ROLE;

-- ---------------------------------------------------------------------
-- ⑪ 回数の制限（DS-02 2 章。OI-B35）
-- ---------------------------------------------------------------------
SET ROLE edc_app;
SELECT pg_temp.ok((SELECT array_agg(rate_limit_hit(sha256('a'), 60)) FROM generate_series(1, 3)) = '{1,2,3}'
                  AND rate_limit_hit(sha256('b'), 60) = 1, '⑪ 鍵ごとに 1 から数える');
SELECT pg_temp.fails('SELECT * FROM rate_limit_counters', '42501', '⑪ アプリは表を直接読めない');
SELECT pg_temp.fails($$UPDATE rate_limit_counters SET hits = 0$$, '42501', '⑪ アプリは回数を直接戻せない');
SELECT pg_temp.fails($$SELECT rate_limit_hit(sha256('a'), 0)$$, '22023', '⑪ 枠の長さは 1〜3600 秒');
SELECT pg_temp.fails($$SELECT rate_limit_hit('\x01', 60)$$, '23514', '⑪ 鍵は SHA-256 だけ');
RESET ROLE;
CREATE TEMP TABLE rl AS SELECT expires_at FROM rate_limit_counters WHERE key_sha256 = sha256('a');
SELECT rate_limit_hit(sha256('a'), 60);
SELECT pg_temp.ok((SELECT c.expires_at = rl.expires_at AND c.hits = 4 FROM rate_limit_counters c, rl WHERE c.key_sha256 = sha256('a')),
                  '⑪ 足しても枠の終わりは延びない');
UPDATE rate_limit_counters SET expires_at = clock_timestamp() - interval '1 second';
SELECT pg_temp.ok(rate_limit_hit(sha256('a'), 60) = 1, '⑪ 枠が過ぎれば 1 から数え直す');
SELECT pg_temp.ok((SELECT array_agg(key_sha256) = ARRAY[sha256('a')] FROM rate_limit_counters),
                  '⑪ 新しい枠を始めるときに、期限の切れたほかの行を消す');
DROP TABLE rl;

-- ---------------------------------------------------------------------
-- 追加: 非盲検の接続はパスワードのハッシュを読めない
-- ---------------------------------------------------------------------
SET ROLE edc_unblinded;
BEGIN;
SELECT pg_temp.ok((SELECT login FROM users WHERE id = 3) = 'crc.test', '追加 非盲検の接続は表示用の列を読める');
SELECT pg_temp.fails('SELECT password_digest FROM users', '42501', '追加 非盲検の接続はパスワードのハッシュを読めない');
SELECT pg_temp.fails('SELECT * FROM user_sessions', '42501', '追加 非盲検の接続はセッションの表を読めない');
SELECT pg_temp.fails($$SELECT rate_limit_hit(sha256('a'), 60)$$, '42501', '追加 非盲検の接続は回数の制限の関数を使えない');
COMMIT;
RESET ROLE;

\warn '結果: すべて合格'
