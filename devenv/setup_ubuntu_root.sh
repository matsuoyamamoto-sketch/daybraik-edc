#!/bin/bash
# =====================================================================
# 開発環境の準備（WSL2 + Ubuntu。root の部分）。design/open_items.md OI-B16
#
#   Windows から:  wsl -d Ubuntu -u root -- bash <リポジトリの場所>/devenv/setup_ubuntu_root.sh <Linux の利用者名>
#   続けて利用者の部分（setup_ubuntu_user.sh）を流す。
#
#   入れるもの（すべて無料。公式の配布元から）:
#   - PostgreSQL 17（PGDG の apt）。開発用のクラスタ main（localhost:5432）と、利用者と同じ名前の superuser のロール
#   - Docker Engine（Docker の apt。Docker Desktop は使わない）。利用者を docker グループに入れる
#   - PowerShell 7（GitHub の公開の tar。ci/Dockerfile と同じ版）
#   - Ruby を作るための道具とライブラリ、Python 3 と venv、R と jsonlite
#   - LibreOffice Calc（画面のない版。CRF 仕様書の Excel を PDF にする。DS-03 23 章。MPL 2.0。別のプログラムとして呼ぶ）と、
#     その字体の Noto Sans CJK（OFL 1.1。太さの固定された字体。LibreOffice は可変フォントの太さを選べないため）
#   何度流してもよい（入っているものは飛ばす）。
# =====================================================================
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

USER_NAME=${1:?Linux の利用者名を指定してください}
PG_MAJOR=17
PWSH_VERSION=7.7.0
CODENAME=$(. /etc/os-release; echo "$VERSION_CODENAME")
ARCH=$(dpkg --print-architecture)

echo "=== 0) WSL の DNS"
# WSL の DNS（DNS トンネリング）は、A と AAAA を同時に問い合わせると時々失敗する（git・curl の Could not resolve host）。
# 順に問い合わせるようにし、WSL が resolv.conf を作り直さないようにする（2026-12-04 にこの PC で確認）
#   問い合わせ先は WSL の DNS トンネリングの 10.255.255.254（generateResolvConf = false にすると、Ubuntu の既定の
#   127.0.0.53（systemd-resolved。上流がない）に戻るため、WSL の作ったファイルから写さずに固定する）
if grep -qi microsoft /proc/version; then
  if ! grep -q '^\[network\]' /etc/wsl.conf 2>/dev/null; then
    printf '\n[network]\ngenerateResolvConf = false\n' >> /etc/wsl.conf
  fi
  WANT=$(printf '%s\n' "# daybraik devenv/setup_ubuntu_root.sh: A と AAAA を順に問い合わせる（WSL の DNS が同時の問い合わせで時々失敗するため）" \
    "nameserver 10.255.255.254" "options single-request-reopen")
  if [ "$(cat /etc/resolv.conf 2>/dev/null)" != "$WANT" ]; then
    rm -f /etc/resolv.conf
    printf '%s\n' "$WANT" > /etc/resolv.conf
  fi
fi

echo "=== 1) 基本の道具"
apt-get update -q
apt-get install -y -q --no-install-recommends ca-certificates curl gnupg git unzip

echo "=== 2) 公式の apt リポジトリ（PostgreSQL・Docker）"
install -d -m 0755 /usr/share/keyrings /etc/apt/keyrings
curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor --yes -o /usr/share/keyrings/pgdg.gpg
echo "deb [signed-by=/usr/share/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt ${CODENAME}-pgdg main" \
  > /etc/apt/sources.list.d/pgdg.list
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${CODENAME} stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update -q

echo "=== 3) パッケージ"
ICU=$(apt-cache search --names-only '^libicu[0-9]+$' | awk '{print $1}' | sort -V | tail -1)
apt-get install -y -q --no-install-recommends \
  build-essential autoconf pkg-config libssl-dev libyaml-dev zlib1g-dev libffi-dev libgmp-dev \
  "postgresql-${PG_MAJOR}" "postgresql-client-${PG_MAJOR}" libpq-dev \
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
  python3 python3-venv r-base-core r-cran-jsonlite \
  libreoffice-calc-nogui fonts-noto-cjk \
  "${ICU}"

echo "=== 4) PowerShell ${PWSH_VERSION}"
if [ ! -x /opt/microsoft/powershell/7/pwsh ]; then
  curl -fsSL -o /tmp/pwsh.tar.gz \
    "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz"
  mkdir -p /opt/microsoft/powershell/7
  tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell/7
  chmod +x /opt/microsoft/powershell/7/pwsh
  ln -sf /opt/microsoft/powershell/7/pwsh /usr/local/bin/pwsh
  rm -f /tmp/pwsh.tar.gz
fi

echo "=== 5) サービスと権限"
systemctl enable --now docker
systemctl enable --now postgresql
usermod -aG docker "${USER_NAME}"
# 開発用のクラスタに、利用者と同じ名前の superuser のロール（DDL が DB のロールを作るため。この PC の中だけ）
if ! runuser -u postgres -- psql -tAc "SELECT 1 FROM pg_roles WHERE rolname = '${USER_NAME}'" | grep -q 1; then
  runuser -u postgres -- createuser --superuser "${USER_NAME}"
fi

echo "=== 版"
psql --version
pg_lsclusters
docker --version
pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
python3 --version
Rscript -e 'cat(R.version.string, "/ jsonlite", as.character(packageVersion("jsonlite")), "\n")'
echo "root の部分は完了"
