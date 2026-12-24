#!/usr/bin/env bash
# CI（.github/workflows/ci.yml）の検査を手元（WSL）で流す。push の前に。2026-12-23 から CI の自動の実行を休んでいる間の代わり
#   bash ci/local.sh [--oq] [--e2e] [web/ から見た spec のファイル …]
#     … いつも: tsc・vitest・RuboCop・Brakeman・Zeitwerk・トレーサビリティ・gem と npm の脆弱性
#     --oq   DDL のテストと Python・Ruby のテスト（ci/Dockerfile のイメージ。Docker）   --e2e  Playwright の通しのテスト
#     spec のファイルを渡すと RSpec も流す（変更に関わるものだけ。全件は流さない。CLAUDE.md）
# 互いに関わらないものは 3 本に分けて同時に流す（RSpec と Playwright は置き場所を共有するので、続けて流す）。1 つ落ちても最後まで流し、落ちたものの出力と一覧を出して終了コード 1 で終わる
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"; cd "$root/web"
oq=; e2e=; specs=()
for a in "$@"; do case "$a" in --oq) oq=1 ;; --e2e) e2e=1 ;; spec/*_spec.rb*) specs+=("$a") ;; *) echo "分からない引数です: $a" >&2; exit 2 ;; esac; done
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT; 
step() { # 名前、コマンド…
  local name="$1" log; shift; local t=$SECONDS; log="$(mktemp -p "$out")"
  if "$@" > "$log" 2>&1; then echo "合格   $name（$((SECONDS - t)) 秒）"; else echo "不合格 $name"; tail -60 "$log"; echo "$name" >> "$out/failed"; fi
}
trace() { cd "$root" && python3 -I -X utf8 design/detailed/oq/trace_urs.py --root . --out "$out/trace.md" --check && diff -q "$out/trace.md" design/detailed/oq/trace_matrix.md; }
# 画面の部品のテストは、Windows 側のファイル（/mnt/c）を読むのが遅いので、Linux 側に写して流す。部品は package-lock.json が変わったときだけ入れ直す
run_vitest() {
  local copy="${XDG_CACHE_HOME:-$HOME/.cache}/edc-local-ci"
  mkdir -p "$copy" && ( cd "$root" && git ls-files -co --exclude-standard -z | rsync -a --delete --files-from=- --from0 --ignore-missing-args ./ "$copy/new/" ) || return 1
  rm -rf "$copy/repo" && mv "$copy/new" "$copy/repo" && cd "$copy/repo/web" || return 1
  if ! cmp -s package-lock.json "$copy/lock"; then rm -rf "$copy/node_modules"; npm ci --no-audit --no-fund && mv node_modules "$copy/" && cp package-lock.json "$copy/lock" || return 1; fi
  ln -s "$copy/node_modules" node_modules && npm test
}
run_oq() { docker build -q -t edc-oq:local "$root/ci" && docker run --rm -v "$root:/work:ro" edc-oq:local pwsh -NoProfile -File /work/ci/run_oq.ps1; }
step vitest run_vitest &
{ [ -n "$oq" ] && step "OQ の自動のテスト" run_oq; } &
{
  step tsc npm run typecheck
  step RuboCop bundle exec rubocop
  step Brakeman bundle exec brakeman -q --no-pager
  step Zeitwerk env RAILS_ENV=test bin/rails zeitwerk:check
  step トレーサビリティ bash -c "$(declare -f trace); root='$root' out='$out'; trace"
  step bundler-audit bin/bundler-audit check --update
  step "npm audit" npm audit --package-lock-only --audit-level=info
  [ ${#specs[@]} -gt 0 ] && step "RSpec ${#specs[@]} ファイル" bundle exec rspec "${specs[@]}"
  [ -n "$e2e" ] && step "Playwright" npm run e2e
} &
wait
if [ -s "$out/failed" ]; then sed 's/^/不合格: /' "$out/failed"; exit 1; fi
echo "すべて合格しました。"
