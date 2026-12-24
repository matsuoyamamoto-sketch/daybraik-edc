#!/usr/bin/env bash
# web か worker を動かし、止まったら起こし直す（ECS のサービスと同じ）。~/edc-ops/hold_<環境> がある間は起こさない（復元のとき）
#   serve.sh web|worker uat|prod
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../../web"; . "$here/env.sh" "$2"
trap 'kill -TERM $child 2>/dev/null; wait $child; exit' TERM INT
log="$ops/log/$1_$2.log"
while true; do
  while [ -e "$ops/hold_$2" ]; do sleep 1 & child=$!; wait $child; done
  if [ "$1" = web ]; then
    rm -f "$ops/pids/web_$2.pid"
    bin/rails server -b "ssl://127.0.0.1:$EDC_OPS_PORT?key=$ops/tls.key&cert=$ops/tls.crt" -P "$ops/pids/web_$2.pid" >> "$log" 2>&1 & child=$!
  else
    bin/jobs >> "$log" 2>&1 & child=$!; echo $child > "$ops/pids/worker_$2.pid"
  fi
  wait $child; echo "$1 $2 が止まったので起こし直します" >> "$log"; sleep 1 & child=$!; wait $child
done
