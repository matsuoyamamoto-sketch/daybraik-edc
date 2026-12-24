#!/usr/bin/env bash
# 運用の確認の環境を作って動かす（DS-14 の運用の確認）。UAT https://uat.localhost:3200・本番環境 https://prod.localhost:3201
#   bash devenv/opscheck/up.sh          … 作り直して動かす（DB edc_ops_uat・edc_ops_prod の中身は消える）。Ctrl+C で全部止まる
# 本番の設定・HTTPS・S3 と KMS（AWS Emulator）・DB のキューのワーカー・SMTP（届いたメールは ~/edc-ops/mails）
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"
export EDC_OPS_DIR="${EDC_OPS_DIR:-$HOME/edc-ops}"; ops="$EDC_OPS_DIR"
mkdir -p "$ops/mails" "$ops/log" "$ops/pids" "$HOME/.aws/emulator"; chmod 700 "$ops"; rm -f "$ops"/mails/*.eml "$ops"/*.env "$ops"/ready "$ops"/prepared "$ops"/hold_* "$ops/state.json" "$ops"/sessions/*.json
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=localhost -addext "subjectAltName=DNS:localhost,DNS:uat.localhost,DNS:prod.localhost,DNS:aws.localhost,IP:127.0.0.1" \
  -keyout "$ops/tls.key" -out "$ops/tls.crt" 2>/dev/null
cat /etc/ssl/certs/ca-certificates.crt "$ops/tls.crt" > "$ops/ca-bundle.pem"
umask 077
for e in uat prod; do
  { echo "export SECRET_KEY_BASE=$(openssl rand -hex 64)"
    for k in RECOVERY_CODE_KEY ENCRYPTION_PRIMARY_KEY ENCRYPTION_DETERMINISTIC_KEY ENCRYPTION_KEY_DERIVATION_SALT; do
      echo "export EDC_$k=$(openssl rand -hex 32)"; done; } > "$ops/secrets_$e.env"
done
# 配備と同じように、別の場所に写してから画面を本番用に書き出す（web/public/assets に書くと開発のサーバーが古い画面を配るため）
rm -rf "$ops/app"; mkdir -p "$ops/app"
( cd "$repo"; git ls-files -co --exclude-standard -z | tar --null -T - --ignore-failed-read -cf - ) | tar -xf - -C "$ops/app"
git -C "$repo" rev-parse HEAD > "$ops/app/REVISION"
ln -s "$repo/web/node_modules" "$ops/app/web/node_modules"
here="$ops/app/devenv/opscheck"; cd "$ops/app/web"; mkdir -p tmp/pids log
RAILS_ENV=production node esbuild.config.mjs
( . "$here/env.sh" uat; bin/rails assets:precompile 2>&1 | tail -1 )
docker build -q -t edc-aws-emulator "$here/../aws_emulator"
docker run -d --rm --name edc-ops-aws --user "$(id -u):$(id -g)" --memory=2g --memory-swap=2g -p 127.0.0.1:9296:9297 \
  -e HOME="$HOME" -v "$HOME/.aws/emulator:$HOME/.aws/emulator" edc-aws-emulator -p 9297 --telemetry off
trap 'kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; docker stop edc-ops-aws >/dev/null' EXIT
for _ in $(seq 60); do curl -fsS --cacert "$HOME/.aws/emulator/9297/ca.pem" https://127.0.0.1:9296/__admin/health >/dev/null 2>&1 && break; sleep 0.5; done
cat "$HOME/.aws/emulator/9297/ca.pem" "$ops/tls.crt" > "$ops/aws-ca.pem"
node "$here/aws_proxy.mjs" 9297 9296 "$ops/tls.key" "$ops/tls.crt" "$HOME/.aws/emulator/9297/ca.pem" &
node "$here/smtp_sink.mjs" 3225 "$ops/tls.key" "$ops/tls.crt" "$ops/mails" &
( . "$here/env.sh" uat; bundle exec ruby "$here/aws_setup.rb" "$ops" )
# DB は開発用の道具で作る（本番の設定では作り直しを断る。DDL は同じ）
for e in uat prod; do
  ( [ $e = prod ] && export EDC_ENVIRONMENT=production || export EDC_ENVIRONMENT=uat
    ( cd "$repo/web"; RAILS_ENV=development EDC_DB_NAME="edc_ops_$e" bin/rails edc:db:rebuild | tail -1 )
    . "$here/env.sh" $e; bin/rails edc:access:global_roles; bin/rails edc:oauth:register_client ) &
  made="${made:-} $!"
done
for p in $made; do wait "$p"; done
for e in uat prod; do
  for s in web worker; do : > "$ops/log/${s}_$e.log"; bash "$here/serve.sh" $s $e & done
done
for port in 3200 3201; do for _ in $(seq 120); do curl -fsSk "https://127.0.0.1:$port/up" >/dev/null 2>&1 && break; sleep 0.5; done; done
touch "$ops/ready"; echo "動きました: UAT https://uat.localhost:3200・本番環境 https://prod.localhost:3201"
wait
