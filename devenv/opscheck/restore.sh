#!/usr/bin/env bash
# 本番環境の DB の控えと復元（手順書 OP-02 の 2・3 章を PC の PostgreSQL で行う。AWS の PITR の代わりに pg_dump）
#   restore.sh backup   … 今の時点（T）の控えを ~/edc-ops/backup.dump に
#   restore.sh restore  … web・worker を止め、壊れた DB を別の名前で残し、控えから同じ名前の DB を作り、待っていたジョブを空にする
#   restore.sh start    … web・worker を戻す
set -euo pipefail
ops="${EDC_OPS_DIR:-$HOME/edc-ops}"; db=edc_ops_prod; here="$ops/app/devenv/opscheck"
sql() { psql -X -h 127.0.0.1 -U edc_migrator -d $db -f "$here/state_check.sql"; } # 手順書 OP-02 の SQL と同じ（公開版を作るときに確かめる）
case "$1" in
  backup) pg_dump -Fc -f "$ops/backup.dump" $db; ls -l "$ops/backup.dump" | awk '{print "控え " $5 " バイト"}' ;;
  restore)
    touch "$ops/hold_prod"
    for s in web worker; do kill -TERM "$(cat "$ops/pids/${s}_prod.pid")"; done
    for _ in $(seq 60); do [ "$(psql -XAt -d postgres -c "SELECT count(*) FROM pg_stat_activity WHERE datname = '$db'")" = 0 ] && break; sleep 0.5; done
    sql > "$ops/before.txt"
    psql -Xq -d postgres -c "DROP DATABASE IF EXISTS ${db}_broken" -c "ALTER DATABASE $db RENAME TO ${db}_broken"
    pg_restore -C --exit-on-error -d postgres "$ops/backup.dump"
    psql -Xq -h 127.0.0.1 -U edc_migrator -d $db -c "SET ROLE edc_owner" -c "TRUNCATE queue.solid_queue_jobs CASCADE"
    sql > "$ops/after.txt"
    diff "$ops/before.txt" "$ops/after.txt" || true ;;
  start) rm -f "$ops/hold_prod"; for _ in $(seq 240); do curl -fsSk https://127.0.0.1:3201/up >/dev/null 2>&1 && exit 0; sleep 0.5; done; exit 1 ;;
esac
