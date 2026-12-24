# =====================================================================
# OQ 用の CI のイメージ（DS-14 15 章 No.7、design/open_items.md OI-B08）
#
#   中身: PowerShell 7・PostgreSQL 17（サーバとクライアント）・Python 3（jsonschema・PyYAML・openpyxl）・R（jsonlite）・Ruby
#   用途: design/detailed/ddl/tests/run_tests.ps1（DDL・並行性・割付の再計算）と、spec・MCP の Python と Ruby のテスト
#
#   ビルド（文脈はこのフォルダだけ。リポジトリは実行のときにつなぐ）:
#     docker build -t edc-oq ci
#
#   OQ の自動のテスト（DDL・spec・MCP・Ruby・差分テスト。DDL の記録を -RecordDir に残す）:
#     docker run --rm -v "$PWD:/work" edc-oq pwsh -NoProfile -File /work/ci/run_oq.ps1 -RecordDir /work/design/detailed/oq/trial
#
#   注意:
#   - **確認済み（2026-12-04）。** WSL2（Ubuntu 26.04）の Docker Engine 29.10 でビルドし、コンテナで run_oq.ps1 の 13 件がすべて合格
#     （DDL の記録 design/detailed/oq/trial/oqrun_20261204T115740Z。DS-14 13 章）。そのとき openpyxl の不足を見つけて足した。
#   - initdb は root を拒むため、一般の利用者 oq（UID 1000）で動かす。テストはつないだリポジトリに書かない（一時フォルダを使う）が、
#     -RecordDir のフォルダには書く。UID 1000 が書けないフォルダなら、書けるフォルダを指定する（root では動かさない）。
#   - 本番の OQ では、ベースイメージを digest（ruby:...@sha256:...）で固定し、PowerShell の tar の SHA-256 を
#     PWSH_SHA256 に入れる。apt の各パッケージの版は、実行の記録（versions）と、このイメージの dpkg -l で残す。
#   - R のパッケージは今は jsonlite だけ（r_verify.R）。renv の lock で版を固定するのは、R のコードが増えたとき。
#   - PowerShell の tar は x64 用。arm64 の CI では PWSH_ARCH=arm64 にする。
# =====================================================================

# Ruby の版は Rails の本番と合わせる（試作の確認は Ruby 4.0.9）。Debian 13（trixie）。PowerShell・Python の版も試作の確認に合わせた
ARG RUBY_IMAGE=ruby:4.0-slim-trixie
FROM ${RUBY_IMAGE}

ARG PG_MAJOR=17
ARG PWSH_VERSION=7.7.0
ARG PWSH_ARCH=x64
ARG PWSH_SHA256=
# Python のパッケージは、試作の確認に使った版（2026-12-04）
ARG JSONSCHEMA_VERSION=4.26.0
ARG PYYAML_VERSION=6.0.3
# openpyxl は spec/tests/test_retired.py が CRF 仕様書（Excel）の出力を確かめるため（2026-12-04、Linux で初めて流して不足が判明）
ARG OPENPYXL_VERSION=3.1.5

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=UTC \
    PGBIN=/usr/lib/postgresql/${PG_MAJOR}/bin \
    PATH=/opt/venv/bin:/opt/microsoft/powershell/7:${PATH} \
    POWERSHELL_TELEMETRY_OPTOUT=1

# 1) 基本の道具と、PostgreSQL の公式 apt リポジトリ（PGDG）の鍵
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl gnupg \
 && install -d /usr/share/keyrings \
 && curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor -o /usr/share/keyrings/pgdg.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt trixie-pgdg main" \
      > /etc/apt/sources.list.d/pgdg.list \
 && rm -rf /var/lib/apt/lists/*

# 2) PostgreSQL・Python・R と、PowerShell が使うライブラリ（ICU など）。
#    PostgreSQL のパッケージが既定のクラスタを作らないようにする（テストは自分で initdb する）
RUN apt-get update \
 && apt-get install -y --no-install-recommends postgresql-common \
 && sed -ri 's/^#?\s*create_main_cluster\s*=.*/create_main_cluster = false/' /etc/postgresql-common/createcluster.conf \
 && apt-get install -y --no-install-recommends \
      postgresql-${PG_MAJOR} postgresql-client-${PG_MAJOR} \
      python3 python3-venv \
      r-base-core r-cran-jsonlite \
      libicu76 libssl3t64 libgssapi-krb5-2 zlib1g \
 && rm -rf /var/lib/apt/lists/*

# 3) PowerShell（GitHub の公開の tar。apt のリポジトリが Debian の版に追いつかないことがあるため）
RUN curl -fsSL -o /tmp/pwsh.tar.gz \
      "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-${PWSH_ARCH}.tar.gz" \
 && if [ -n "${PWSH_SHA256}" ]; then echo "${PWSH_SHA256}  /tmp/pwsh.tar.gz" | sha256sum -c -; fi \
 && mkdir -p /opt/microsoft/powershell/7 \
 && tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell/7 \
 && chmod +x /opt/microsoft/powershell/7/pwsh \
 && ln -s /opt/microsoft/powershell/7/pwsh /usr/local/bin/pwsh \
 && rm /tmp/pwsh.tar.gz

# 4) Python のパッケージ（venv。PATH の先頭なので python3・python はこれを指す）
RUN python3 -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir "jsonschema==${JSONSCHEMA_VERSION}" "pyyaml==${PYYAML_VERSION}" "openpyxl==${OPENPYXL_VERSION}"

# 5) 一般の利用者（initdb は root を拒む）
RUN useradd --create-home --uid 1000 oq
USER oq
WORKDIR /work

# 版の確かめ（ビルドの記録に残る）
RUN pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' \
 && "${PGBIN}/postgres" --version \
 && python3 -c "import sys, importlib.metadata as m; print(sys.version.split()[0], 'jsonschema', m.version('jsonschema'), 'pyyaml', m.version('pyyaml'), 'openpyxl', m.version('openpyxl'))" \
 && Rscript -e 'cat(R.version.string, "/ jsonlite", as.character(packageVersion("jsonlite")), "\n")' \
 && ruby -v
