# devenv — 開発環境の準備と、本番の設定での確認

どれも WSL2 の Ubuntu で、リポジトリの直下から流します。日々の開発のコマンドは [web/README.md](../web/README.md) にあります。

| ファイル | いつ使うか |
|---|---|
| `setup_ubuntu_root.sh`・`setup_ubuntu_user.sh` | 最初に 1 回。PostgreSQL・Docker・Ruby・Node.js などを入れる。手順は[直下の README](../README.md#準備wsl2--ubuntu-2604) |
| `dev_pages.rb` | 自分では流さない。開発のサーバが読み込み、架空の利用者のログインの情報（`/dev/login`）と送ったことにしたメール（`/dev/mails`）を出す |
| `aws_emulator/rspec.sh` | S3 と KMS を呼ぶコードを直したとき。AWS のエミュレータを動かし、そのテストを流して止める |
| `opscheck/up.sh` | 本番の設定で動かして確かめたいとき。UAT と本番環境の 2 つを、この PC の中で同時に動かす |
| `opscheck/view.sh` | 上の環境を、ブラウザで見て回りたいとき（`up.sh` を動かしたまま、別の端末で） |

`opscheck/` のほかのファイルは、`up.sh`・`view.sh` と通しの確認のテストが呼ぶ部品です。

## 本番の設定で動かす（opscheck）

先に、`web/` の準備（[web/README.md](../web/README.md) の 2 章）と、実ブラウザのテストの準備（同じ文書の 3.2）を済ませます。

```bash
bash devenv/opscheck/up.sh      # 1 つ目の端末。「動きました」と出るまで待つ。Ctrl+C で全部止まる
bash devenv/opscheck/view.sh    # 2 つ目の端末。「用意ができました」と出たら、案内のページを開く
```

| 開く場所 | 中身 |
|---|---|
| https://aws.localhost:3202 | **案内のページ。ここから始める。** 見る順番、ログインの情報、届いたメール、S3 と KMS の中身 |
| https://uat.localhost:3200 | UAT |
| https://prod.localhost:3201 | 本番環境 |

- **`aws.localhost` は、AWS のサイトではありません。** `.localhost` で終わる名前は自分の PC を指し、どのページもこの PC の中だけで動きます。AWS のアカウントは要りません（S3 と KMS は AWS のエミュレータが代わりをします）。
- 証明書は自作なので、最初に開いたときにブラウザの警告が出ます。案内のページに、進み方があります。
- **`up.sh` を流すたびに、DB の `edc_ops_uat` と `edc_ops_prod` を作り直します**（中身は消えます）。開発の DB には触りません。
- 秘密の値・ログ・届いたメールは `~/edc-ops` に置きます。メールは外へ送りません。
- `up.sh` と `aws_emulator/rspec.sh` は同じポート（9297）を使うので、同時には流せません。
