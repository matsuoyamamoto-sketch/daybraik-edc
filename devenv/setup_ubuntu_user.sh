#!/bin/bash
# =====================================================================
# 開発環境の準備（WSL2 + Ubuntu。利用者の部分）。setup_ubuntu_root.sh の後に流す
#
#   Windows から:  wsl -d Ubuntu -u <Linux の利用者名> -- bash <リポジトリの場所>/devenv/setup_ubuntu_user.sh
#
#   入れるもの（すべて無料）:
#   - rbenv と ruby-build（GitHub）、Ruby 4.0 系の最新（ci/Dockerfile の ruby:4.0 と同じ系列）
#   - Python の venv ~/.venvs/edc（jsonschema・PyYAML・openpyxl。ci/Dockerfile と同じ版）
#   - Node.js 24 LTS（nodejs.org の公式版を SHASUMS256.txt で照合して ~/.local/node に置く。画面のビルドとテストだけに使う）
#   ~/.bashrc に rbenv と venv の PATH を、~/.profile に Node.js の PATH を足す。何度流してもよい。
#   実ブラウザのテスト（Playwright）の Chromium が使う Linux の部品は root で入れる（web/README.md の「画面のビルドとテスト」）
# =====================================================================
set -euo pipefail

RUBY_SERIES=4.0
JSONSCHEMA_VERSION=4.26.0
PYYAML_VERSION=6.0.3
OPENPYXL_VERSION=3.1.5
NODE_SERIES=24

echo "=== 1) rbenv と ruby-build"
[ -d "$HOME/.rbenv" ] || git clone -q --depth 1 https://github.com/rbenv/rbenv.git "$HOME/.rbenv"
[ -d "$HOME/.rbenv/plugins/ruby-build" ] || git clone -q --depth 1 https://github.com/rbenv/ruby-build.git "$HOME/.rbenv/plugins/ruby-build"
git -C "$HOME/.rbenv/plugins/ruby-build" pull -q --ff-only || true
export PATH="$HOME/.rbenv/bin:$PATH"
eval "$(rbenv init - bash)"
if ! grep -q 'rbenv init' "$HOME/.bashrc"; then
  cat >> "$HOME/.bashrc" <<'EOF'

# rbenv（daybraik の devenv/setup_ubuntu_user.sh で追加）
export PATH="$HOME/.rbenv/bin:$PATH"
eval "$(rbenv init - bash)"
EOF
fi

echo "=== 2) Ruby ${RUBY_SERIES} 系の最新"
VER=$(rbenv install -L | grep -E "^${RUBY_SERIES}\.[0-9]+$" | sort -V | tail -1)
echo "Ruby ${VER} を入れます（数分かかります）"
rbenv install -s "$VER"
rbenv global "$VER"

echo "=== 3) Python の venv"
[ -x "$HOME/.venvs/edc/bin/python" ] || python3 -m venv "$HOME/.venvs/edc"
"$HOME/.venvs/edc/bin/pip" install -q "jsonschema==${JSONSCHEMA_VERSION}" "pyyaml==${PYYAML_VERSION}" "openpyxl==${OPENPYXL_VERSION}"
if ! grep -q '.venvs/edc' "$HOME/.bashrc"; then
  cat >> "$HOME/.bashrc" <<'EOF'

# Python の venv（daybraik の devenv/setup_ubuntu_user.sh で追加）
export PATH="$HOME/.venvs/edc/bin:$PATH"
EOF
fi

echo "=== 4) Node.js ${NODE_SERIES} LTS"
if [ ! -x "$HOME/.local/node/bin/node" ]; then
  BASE="https://nodejs.org/dist/latest-v${NODE_SERIES}.x"
  WORK=$(mktemp -d)
  curl -fsSL "$BASE/SHASUMS256.txt" -o "$WORK/SHASUMS256.txt"
  FILE=$(grep -oE "node-v${NODE_SERIES}\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz" "$WORK/SHASUMS256.txt" | head -1)
  curl -fsSL "$BASE/$FILE" -o "$WORK/$FILE"
  (cd "$WORK" && grep " $FILE\$" SHASUMS256.txt | sha256sum -c -)
  mkdir -p "$HOME/.local"
  tar -xJf "$WORK/$FILE" -C "$HOME/.local"
  ln -sfn "$HOME/.local/${FILE%.tar.xz}" "$HOME/.local/node"
  rm -rf "$WORK"
fi
if ! grep -q '.local/node/bin' "$HOME/.profile"; then
  printf '\n# Node.js（EDC の画面のビルド。daybraik の devenv/setup_ubuntu_user.sh で追加）\nexport PATH="$HOME/.local/node/bin:$PATH"\n' >> "$HOME/.profile"
fi

echo "=== 版"
ruby -v
"$HOME/.local/node/bin/node" --version
bundle -v
"$HOME/.venvs/edc/bin/python" -c "import sys, importlib.metadata as m; print(sys.version.split()[0], 'jsonschema', m.version('jsonschema'), 'pyyaml', m.version('pyyaml'), 'openpyxl', m.version('openpyxl'))"
psql -d postgres -tAc "SELECT current_user, version()" | cut -c1-80
if docker info > /dev/null 2>&1; then
  docker run --rm hello-world > /dev/null && echo "docker: hello-world が動いた"
else
  echo "docker: まだ使えません（docker グループは次のログインから効く。Windows で wsl --shutdown の後にもう一度確かめる）"
fi
echo "利用者の部分は完了"
