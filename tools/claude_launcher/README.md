# EDC の「Claude Code を開く」の起動用プログラム（Windows）

EDC の画面の「Claude Code を開く」から、選んだ作業フォルダで Claude Code を開き、**押した環境の MCP だけ**（UAT なら `edc-uat`）をつなぐ。
Claude Code の登録（`claude mcp add`）は要らない。ほかの MCP（Box など）は、ふだんのとおり使える。

## 準備（PC ごと・環境ごとに 1 回。管理者の権限は要らない）

1. このフォルダ（`tools/claude_launcher`）を PC に置く。
2. PowerShell でこのフォルダを開き、EDC の「Claude Code を開く」の窓に出るコマンドを流す。例:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Name edc-uat -Url https://<UAT のホスト名>/mcp
   ```

3. EDC で「Claude Code を開く」を押し、作業フォルダを選んで「開く」。ブラウザが開いてよいか聞いたら許可する。
4. 初めてのときは、Claude Code の `/mcp` で環境の名前を選び、EDC にログインして許可する。

準備の後は、このフォルダを消してよい（必要なものは `%LOCALAPPDATA%\edc-claude` に写る）。
前に `claude mcp add` で登録した EDC の MCP が残っていると、それも候補に出る。`claude mcp remove <名前>` で外す。

## 外す

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Name edc-uat -Remove
```

## 安全のための決まり

- リンク（`edc-claude://`）は、どのサイトからも作れる。受け取るのは環境の名前（`edc-dev`・`edc-uat`・`edc-prod`）と作業フォルダだけで、
  つなぐ先の URL は準備のときに PC に置いたファイルから読む。知らない接続先や、依頼文・ほかのオプションは渡せない。
- 初めてのフォルダでは、Claude Code がフォルダを信頼するかを聞く。
- 組織の設定で PowerShell のスクリプトを止めている PC では使えない。そのときは、窓の「起動用プログラムを使わずに開く」を使う。
- 確かめ: `powershell -ExecutionPolicy Bypass -File .\test.ps1`（偽の Claude Code で動かす。登録は変えない）。
