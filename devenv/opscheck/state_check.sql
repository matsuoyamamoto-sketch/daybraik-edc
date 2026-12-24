-- OP-02。読み取りだけ。psql -X -h 〈エンドポイント〉 -U edc_migrator -d edc -f OP-02.sql
\set ON_ERROR_STOP on
BEGIN READ ONLY;
SET LOCAL ROLE edc_owner;
SET LOCAL app.global_read = 'on';
SELECT set_config('app.study_ids', '{' || coalesce(string_agg(g::text, ','), '') || '}', true) IS NOT NULL AS context
  FROM generate_series(1, coalesce(pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass), 0)) AS g;

-- (1) 監査証跡の末尾と、外部保管の記録の末尾（study_id 0 は全体の区画）
SELECT h.study_id, s.oid, h.last_seq, encode(h.last_hash, 'hex') AS last_hash, h.updated_at,
       (SELECT max(x.to_seq) FROM audit_exports x WHERE x.study_id = h.study_id) AS exported_to
  FROM audit_heads h LEFT JOIN studies s ON s.id = h.study_id ORDER BY h.study_id;

-- (2) 試験ごとの割付の数と最後の割付
SELECT s.oid, count(*) AS allocations, max(a.seq) AS last_seq, max(a.allocated_at) AS last_at
  FROM allocations a JOIN studies s ON s.id = a.study_id GROUP BY s.oid ORDER BY s.oid;

-- (3) アーカイブ
SELECT s.oid, a.number, a.status, a.built_at, a.finalized_at, a.object_lock_until, a.purged_at
  FROM study_archives a JOIN studies s ON s.id = a.study_id ORDER BY a.id;

-- (4) 公開版
SELECT s.oid, v.version_label, v.created_at
  FROM study_versions v JOIN studies s ON s.id = v.study_id WHERE v.kind = 'published' ORDER BY s.oid, v.id;

-- (5) 人のアカウント（状態・ロック・有効な付与と OAuth の認可の数）
SELECT u.login, u.status, u.locked_at IS NOT NULL AS locked, u.email,
       (SELECT count(*) FROM role_assignments r WHERE r.user_id = u.id AND r.revoked_at IS NULL) AS grants,
       (SELECT count(*) FROM oauth_grant_families f WHERE f.user_id = u.id AND f.revoked_at IS NULL) AS oauth_open
  FROM users u WHERE u.kind = 'human' ORDER BY u.login;
ROLLBACK;
