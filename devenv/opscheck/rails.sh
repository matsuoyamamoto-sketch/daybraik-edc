#!/usr/bin/env bash
# 運用の確認の環境で管理タスクを流す: bash devenv/opscheck/rails.sh uat edc:jobs:queue_check
here="${EDC_OPS_DIR:-$HOME/edc-ops}/app/devenv/opscheck"; cd "$here/../../web"; . "$here/env.sh" "$1"; shift
exec bin/rails "$@"
