# 運用の確認の環境変数（. env.sh uat|prod）。本番の設定（RAILS_ENV=production）で、2 つの環境を PC の上に作る
ops="${EDC_OPS_DIR:-$HOME/edc-ops}"
export EDC_OPS_ENV="$1" RAILS_ENV=production RAILS_LOG_LEVEL="${RAILS_LOG_LEVEL:-info}"
if [ "$1" = prod ]; then export EDC_ENVIRONMENT=production EDC_ENV_LABEL=PROD EDC_OPS_PORT=3201; else export EDC_ENVIRONMENT=uat EDC_ENV_LABEL=UAT EDC_OPS_PORT=3200; fi
export EDC_DB_NAME="edc_ops_$1" EDC_APP_HOST="$1.localhost:$EDC_OPS_PORT" EDC_BASE_URL="https://$1.localhost:$EDC_OPS_PORT"
export EDC_SMTP_HOST=localhost EDC_SMTP_PORT=3225 EDC_SMTP_USER=ops EDC_SMTP_PASSWORD=ops EDC_MAIL_FROM="edc-$1@example.org"
export SSL_CERT_FILE="$ops/ca-bundle.pem" EDC_VERSION=v0.0.0-ops EDC_SOURCE_URL='https://example.org/source/{revision}'
EDC_REVISION="$(cat "$ops/app/REVISION")"; export EDC_REVISION
EDC_CHROME_PATH="$(ls -d "$HOME"/.cache/ms-playwright/chromium-*/chrome-linux*/chrome | tail -1)"; export EDC_CHROME_PATH
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
emu="$HOME/.aws/emulator/9297"
export AWS_ENDPOINT_URL=https://127.0.0.1:9297 AWS_SHARED_CREDENTIALS_FILE="$emu/emulator_credentials" AWS_CONFIG_FILE="$emu/config" \
       AWS_CA_BUNDLE="$ops/aws-ca.pem" AWS_EC2_METADATA_DISABLED=true AWS_REGION=us-east-1
[ -f "$ops/secrets_$1.env" ] && . "$ops/secrets_$1.env"
[ -f "$ops/aws_$1.env" ] && . "$ops/aws_$1.env"
true
