#!/usr/bin/env bash
# 本番の設定の UAT と本番環境を、手で見て回る（up.sh が動いた後に、別の端末で）
#   bash devenv/opscheck/view.sh    … 試験・施設・症例・公開 v1.0 まで画面の操作で用意し（済んでいれば飛ばす）、定期の実行と案内のページを動かす
#   案内のページ: https://aws.localhost:3202（見る順番・ログイン・S3・メール）。Ctrl+C で止まる
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; ops="${EDC_OPS_DIR:-$HOME/edc-ops}"
[ -f "$ops/ready" ] || { echo "先に bash devenv/opscheck/up.sh を動かしてください" >&2; exit 1; }
if [ ! -f "$ops/prepared" ]; then
  ( cd "$here/../../web"; npx playwright test -c playwright.ops.config.ts opscheck -g '^.*(0[1-9]|10) (UAT|本番環境)' -x )
  touch "$ops/prepared"
fi
trap 'kill $(jobs -p) 2>/dev/null; wait 2>/dev/null' EXIT
for e in uat prod; do bash "$ops/app/devenv/opscheck/rails.sh" $e runner "$here/scheduler.rb" >> "$ops/log/scheduler_$e.log" 2>&1 & done
cd "$ops/app/web"; . "$here/env.sh" uat
bundle exec puma -e production -t 1:4 -b "ssl://127.0.0.1:3202?key=$ops/tls.key&cert=$ops/tls.crt" "$here/viewer.ru" > "$ops/log/viewer.log" 2>&1 &
for _ in $(seq 60); do curl -fsSk -H "Host: aws.localhost:3202" https://127.0.0.1:3202/ >/dev/null 2>&1 && break; sleep 0.5; done
echo "用意ができました: https://aws.localhost:3202"
wait
