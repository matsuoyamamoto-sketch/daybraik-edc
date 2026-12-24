#!/usr/bin/env bash
# RSpec の全件を手元（WSL）で流す。CI の自動の実行を休んでいる間だけの代わり（2026-12-23 のユーザーの許可。/mnt/c の上では流さない）
#   bash ci/rspec_full.sh
# コードを Linux 側（~/.cache/edc-rspec-full）に写し、6 つに分けて同時に流す。組ごとに写しと DB（edc_full_1〜6。毎回作り直す）が別。
# 終わったら、組ごとの結果と合計を出す。1 件でも落ちるか、全ファイルが流れていなければ終了コード 1
set -uo pipefail
n=6; root="$(cd "$(dirname "$0")/.." && pwd)"; base="${XDG_CACHE_HOME:-$HOME/.cache}/edc-rspec-full"
rm -rf "$base"; mkdir -p "$base/1"
( cd "$root" && git ls-files -co --exclude-standard -z | rsync -a --files-from=- --from0 --ignore-missing-args ./ "$base/1/" ) || exit 1
ln -s "$root/web/node_modules" "$base/1/web/node_modules"
( cd "$base/1/web" && node esbuild.config.mjs ) || exit 1
for i in $(seq 2 $n); do cp -a "$base/1" "$base/$i"; done
# 大きいファイルから順に、いちばん軽い組へ
( cd "$base/1/web" && find spec -name '*_spec.rb' -printf '%s %p\n' | sort -rn ) |
  awk -v n=$n -v b="$base" '{m=1; for(i=2;i<=n;i++) if(w[i]<w[m]) m=i; w[m]+=$1; print $2 > (b "/files_" m)}'
shard() {
  cd "$base/$1/web" && export RAILS_ENV=test EDC_DB_NAME="edc_full_$1" && bin/rails edc:db:rebuild &&
    xargs bundle exec rspec < "$base/files_$1"
}
for i in $(seq $n); do ( shard "$i" > "$base/log_$i" 2>&1; echo $? > "$base/exit_$i" ) & done
wait
bad=0
for i in $(seq $n); do
  echo "組 $i: $(grep -E '^[0-9]+ examples?, ' "$base/log_$i" || echo '結果なし')（$(grep '^Finished in' "$base/log_$i" | cut -d'(' -f1)）"
  [ "$(cat "$base/exit_$i")" = 0 ] || { bad=1; sed -n '/^Failures:/,$p' "$base/log_$i"; grep -q '^Failures:' "$base/log_$i" || tail -30 "$base/log_$i"; }
done
echo "ファイル $(cat "$base"/files_* | wc -l)・テスト $(grep -hoE '^[0-9]+ example' "$base"/log_* | awk '{s+=$1} END {print s}') 件"
[ $bad = 0 ] && echo "すべて合格しました。"; exit $bad
