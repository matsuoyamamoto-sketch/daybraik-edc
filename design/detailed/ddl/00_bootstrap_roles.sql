-- =====================================================================
-- 00_bootstrap_roles.sql  DB ロールとデータベースの作成（DS-01 4.1）
--
-- 実行者: RDS のマスターユーザー。環境（dev / uat / prod）ごとに初回だけ実行する。
-- パスワードはここでは設定しない。Secrets Manager のローテーション関数が設定する。
-- ローカル検証ではスーパーユーザーで実行してよい。
-- =====================================================================

-- 所有者（ログイン不可）。すべてのスキーマ・表・関数を所有する
CREATE ROLE edc_owner NOLOGIN NOBYPASSRLS;

-- マイグレーション専用。SET ROLE edc_owner で DDL を実行する
CREATE ROLE edc_migrator LOGIN NOBYPASSRLS;
GRANT edc_owner TO edc_migrator WITH INHERIT FALSE, SET TRUE;

-- アプリの通常処理（web・mcp・worker）
CREATE ROLE edc_app LOGIN NOBYPASSRLS;

-- 非盲検統計担当者の画面と緊急キーオープンだけが使う
CREATE ROLE edc_unblinded LOGIN NOBYPASSRLS;

-- ジョブのキュー（queue スキーマ）だけを読み書きする。業務の表は読めない（DS-01 10.6）
CREATE ROLE edc_queue LOGIN NOBYPASSRLS;

-- 接続ごとの既定値: UTC、文の時間上限、トランザクション内の放置
ALTER ROLE edc_app       SET timezone = 'UTC';
ALTER ROLE edc_app       SET statement_timeout = '30s';
-- 画面の問い合わせは短く、JIT の準備のほうが長くかかる（DS-14 11.1）
ALTER ROLE edc_app       SET jit = off;
ALTER ROLE edc_app       SET idle_in_transaction_session_timeout = '60s';
ALTER ROLE edc_unblinded SET timezone = 'UTC';
ALTER ROLE edc_unblinded SET statement_timeout = '30s';
ALTER ROLE edc_unblinded SET idle_in_transaction_session_timeout = '60s';
ALTER ROLE edc_queue     SET timezone = 'UTC';
ALTER ROLE edc_queue     SET statement_timeout = '30s';
ALTER ROLE edc_queue     SET idle_in_transaction_session_timeout = '60s';
ALTER ROLE edc_migrator  SET timezone = 'UTC';

-- データベース。照合順序は C（並び順を OS に依存させない。DS-01 9 章）
-- RDS では、マスターユーザーが edc_owner に SET できる必要がある（PostgreSQL 16 以降）
GRANT edc_owner TO CURRENT_USER WITH INHERIT FALSE, SET TRUE;
CREATE DATABASE edc OWNER edc_owner ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;
ALTER DATABASE edc SET timezone = 'UTC';
REVOKE ALL ON DATABASE edc FROM PUBLIC;
GRANT CONNECT ON DATABASE edc TO edc_migrator, edc_app, edc_unblinded, edc_queue;
