#!/usr/bin/env bash
# エミュレータを動かし、AWS の置き場所と署名のテスト（web/spec/lib/aws_stores_spec.rb）を流して止める（DS-01 10.7）。
#   bash devenv/aws_emulator/rspec.sh
# 開くのは自分の PC（127.0.0.1:9297）だけ。利用情報の送信は止める。本物の AWS の資格情報は使わない
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
name=edc-aws-emulator-rspec
docker build -q -t edc-aws-emulator "$here"
mkdir -p "$HOME/.aws/emulator"
docker run -d --rm --name "$name" --user "$(id -u):$(id -g)" --memory=2g --memory-swap=2g -p 127.0.0.1:9297:9297 \
  -e HOME="$HOME" -v "$HOME/.aws/emulator:$HOME/.aws/emulator" edc-aws-emulator -p 9297 --telemetry off
trap 'docker stop "$name" >/dev/null' EXIT
files="$HOME/.aws/emulator/9297"
for _ in $(seq 60); do
  curl -fsS --cacert "$files/ca.pem" https://127.0.0.1:9297/__admin/health >/dev/null 2>&1 && break
  sleep 0.5
done
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
export AWS_ENDPOINT_URL=https://127.0.0.1:9297 AWS_SHARED_CREDENTIALS_FILE="$files/emulator_credentials" AWS_CONFIG_FILE="$files/config" \
       AWS_CA_BUNDLE="$files/ca.pem" AWS_EC2_METADATA_DISABLED=true AWS_REGION=us-east-1 EDC_AWS_EMULATOR=1
cd "$here/../../web"
bundle exec rspec spec/lib/aws_stores_spec.rb "$@"
