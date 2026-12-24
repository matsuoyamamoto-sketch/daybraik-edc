# ロゴ（DaybrAIk）

DaybrAIk のロゴの元の画像と、画面用の画像を作るスクリプト。

| ファイル | 中身 |
|---|---|
| `DaybrAIk_icon.jpeg` | マークだけ（2048 × 2048、白の背景） |
| `DaybrAIk_logo.jpeg` | マークと文字（DaybrAIk、MCP-POWERED NEXT-GEN EDC）（2048 × 2048、白の背景） |
| `daybraik-readme-light.png`・`daybraik-readme-dark.png` | リポジトリの README.md の冒頭用（背景は透明。明るい背景用と、紺の部分を明るくした暗い背景用） |
| `make_web_assets.py` | 2 つの JPEG から、上の README.md 用の画像と、画面用の画像（`web/public` の `icon.png`・`icon-maskable.png`・`apple-touch-icon.png`・`favicon.ico`・`brand/`）を作る |

画面では、ブラウザのタブのアイコン、上の帯のアプリ名の左のマーク（白い丸に載せる）、ログイン前の画面のカードの上の文字入りのロゴに使う（`web/app/javascript/components/Brand.tsx`）。アプリ名（`app.name`）も DaybrAIk にした。ロゴを差し替えるときは、この 2 つの JPEG を置き換えて `python logo/make_web_assets.py logo/DaybrAIk_icon.jpeg logo/DaybrAIk_logo.jpeg web/public` を流す。
