# ci — 検査をまとめて流すスクリプト

リポジトリの直下から、WSL2 の Ubuntu で流します。1 つずつのコマンドは [web/README.md](../web/README.md) の 3.2 にあります。

| ファイル | いつ使うか |
|---|---|
| `local.sh` | **push の前に、いつも。** 型・画面の部品のテスト・書き方・静的検査・要件との対応・部品の脆弱性をまとめて確かめる |
| `rspec_full.sh` | RSpec を全件流したいとき。コードを Linux 側（`~/.cache`）に写し、6 つに分けて同時に流す |
| `run_oq.ps1` | DB の定義（DDL）・spec・MCP のテストをまとめて流す（PowerShell 7）。`local.sh --oq` もこれを呼ぶ |
| `Dockerfile` | `run_oq.ps1` に要るもの（PostgreSQL・Python・R・Ruby など）をそろえたイメージ |

```bash
bash ci/local.sh                                # いつもの検査
bash ci/local.sh spec/requests/sites_spec.rb    # 変えた所の RSpec も流す（web/ から見たファイル名）
bash ci/local.sh --oq                           # DDL・spec・MCP のテストも流す（Docker を使う）
bash ci/local.sh --e2e                          # 実ブラウザの通しのテストも流す（先に web/ で npm run build）
```

- 途中で 1 つ落ちても最後まで流し、落ちたものの出力と一覧を出します。全部通ると「すべて合格しました。」と出ます。
- `rspec_full.sh` は、専用の DB `edc_full_1`〜`edc_full_6` を毎回作り直します。開発の DB には触りません。
- GitHub Actions の定義は [.github/workflows/ci.yml](../.github/workflows/ci.yml) です。リリース候補のタグを送ったときと、手で流したときに動きます。
